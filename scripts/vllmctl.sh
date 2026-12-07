#!/usr/bin/env bash
# 运维入口（一个脚本管现场常用操作）
# 用法: bash scripts/vllmctl.sh <子命令>
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CFG_DEV="$ROOT/configs/agent.yaml"
PIDFILE="$ROOT/logs/agent.pid"

need_bins() {
  if [[ ! -x "$ROOT/bin/vllm-monitor-agent" || ! -x "$ROOT/bin/vllm-cli" ]]; then
    echo "缺少 bin/ 下二进制，先编译: bash $ROOT/scripts/vllmctl.sh build"
    exit 1
  fi
}

cmd_help() {
  cat <<EOF
vllmctl — vLLM 监控运维入口

  完整手册（开箱/排障/离线镜像）: docs/DEPLOY.md  §0～§4
  bash scripts/vllmctl.sh <命令>

开发 / 打包
  build [GOARCH]     编译二进制到 bin/（默认 amd64；可传 arm64）
  package [GOARCH]   打迁移包 dist/*.tar.gz

依赖服务
  tdengine           Docker 起 TDengine 并建库建表（离线需先 docker load，见 DEPLOY §3）

Agent（读 configs/agent.yaml）
  start              后台启动采集
  stop               停止采集
  status             看采集进程是否在跑
  dash               打开 TUI
  materialize [cfg]  手动补「日报」到 vllm_report_daily
  help               本说明

开箱：tdengine → 改 configs/agent.yaml → start → dash
EOF
}

cmd_build() {
  if [[ $# -ge 1 ]]; then
    export GOARCH="$1"
  fi
  bash "$ROOT/scripts/build.sh"
}

cmd_package() {
  if [[ $# -ge 1 ]]; then
    export GOARCH="$1"
  fi
  bash "$ROOT/scripts/package.sh"
}

cmd_start() {
  need_bins
  mkdir -p "$ROOT/logs" "$ROOT/data"
  if [[ -f "$PIDFILE" ]] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
    echo "agent 已在跑 pid=$(cat "$PIDFILE")"
    exit 0
  fi
  nohup "$ROOT/bin/vllm-monitor-agent" -config "$CFG_DEV" >>"$ROOT/logs/agent.log" 2>&1 &
  echo $! >"$PIDFILE"
  echo "started agent pid=$(cat "$PIDFILE")  config=$CFG_DEV"
}

cmd_stop() {
  if [[ -f "$PIDFILE" ]]; then
    pid=$(cat "$PIDFILE")
    kill "$pid" 2>/dev/null || true
    rm -f "$PIDFILE"
    echo "stopped $pid"
  else
    pkill -f "$ROOT/bin/vllm-monitor-agent" 2>/dev/null || true
    echo "stopped by pattern"
  fi
}

cmd_tdengine() {
  NAME=tdengine-vllm
  IMAGE="${TDENGINE_IMAGE:-docker.m.daocloud.io/tdengine/tdengine:3.3.2.0}"

  docker rm -f "$NAME" 2>/dev/null || true
  docker run -d --name "$NAME" \
    -p 6030:6030 -p 6041:6041 \
    -v tdengine-vllm-data:/var/lib/taos \
    "$IMAGE"

  echo "waiting for TDengine..."
  for i in $(seq 1 40); do
    if docker exec "$NAME" taos -s "show databases;" >/dev/null 2>&1; then
      echo "ready after ${i} tries"
      break
    fi
    sleep 2
  done

  docker exec "$NAME" taos -s "CREATE DATABASE IF NOT EXISTS vllm_monitor KEEP 180 DURATION 10d BUFFER 64 PRECISION 'ms';"
  docker exec "$NAME" taos -s "USE vllm_monitor; CREATE STABLE IF NOT EXISTS vllm_metrics (ts TIMESTAMP, metric_name NCHAR(128), metric_value DOUBLE, metric_type NCHAR(16), labels NCHAR(512)) TAGS (cluster_id NCHAR(64), instance_id NCHAR(128), model_name NCHAR(128));"
  docker exec "$NAME" taos -s "USE vllm_monitor; CREATE STABLE IF NOT EXISTS vllm_histograms (ts TIMESTAMP, metric_name NCHAR(128), le NCHAR(32), bucket_count DOUBLE, labels NCHAR(512)) TAGS (cluster_id NCHAR(64), instance_id NCHAR(128), model_name NCHAR(128));"
  docker exec "$NAME" taos -s "USE vllm_monitor; CREATE STABLE IF NOT EXISTS vllm_metrics_1d (ts TIMESTAMP, metric_name NCHAR(128), avg_value DOUBLE, max_value DOUBLE, min_value DOUBLE, sample_count BIGINT) TAGS (cluster_id NCHAR(64), instance_id NCHAR(128), model_name NCHAR(128));"
  docker exec "$NAME" taos -s "USE vllm_monitor; CREATE STABLE IF NOT EXISTS vllm_report_daily (ts TIMESTAMP, prompt_tokens DOUBLE, gen_tokens DOUBLE, success_total DOUBLE, avg_waiting DOUBLE, max_waiting DOUBLE, avg_running DOUBLE, max_running DOUBLE, avg_cache_perc DOUBLE, max_cache_perc DOUBLE, avg_ttft_s DOUBLE, max_ttft_s DOUBLE, avg_tpot_s DOUBLE, max_tpot_s DOUBLE, avg_e2e_s DOUBLE, max_e2e_s DOUBLE, sat_scrape_pct DOUBLE, sample_count BIGINT) TAGS (cluster_id NCHAR(64), instance_id NCHAR(128), model_name NCHAR(128));"
  docker exec "$NAME" taos -s "USE vllm_monitor; SHOW STABLES;"
  echo "TDengine ready on :6030 (native) / :6041 (REST)"
}

cmd_materialize() {
  CFG="${1:-$CFG_DEV}"
  BIN="$ROOT/bin/vllm-cli"
  [[ -x "$BIN" ]] || BIN="$(command -v vllm-cli || true)"
  if [[ -z "${BIN}" || ! -x "$BIN" ]]; then
    echo "找不到 vllm-cli，先: bash $ROOT/scripts/vllmctl.sh build" >&2
    exit 1
  fi
  exec "$BIN" --config "$CFG" report --materialize
}

cmd_status() {
  if [[ -f "$PIDFILE" ]] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
    pid=$(cat "$PIDFILE")
    echo "agent running  pid=$pid  config=$CFG_DEV"
    echo "log: $ROOT/logs/agent.log"
    return 0
  fi
  if pgrep -f "$ROOT/bin/vllm-monitor-agent" >/dev/null 2>&1; then
    echo "agent running (no pidfile); processes:"
    pgrep -af "$ROOT/bin/vllm-monitor-agent" || true
    return 0
  fi
  echo "agent not running  (start: bash scripts/vllmctl.sh start)"
  return 1
}

cmd_dash() {
  need_bins
  exec "$ROOT/bin/vllm-cli" --config "$CFG_DEV" dash
}

main() {
  local cmd="${1:-help}"
  shift || true
  case "$cmd" in
    help|-h|--help) cmd_help ;;
    build)          cmd_build "$@" ;;
    package)        cmd_package "$@" ;;
    start)          cmd_start ;;
    stop)           cmd_stop ;;
    tdengine)       cmd_tdengine ;;
    materialize)    cmd_materialize "$@" ;;
    status)         cmd_status ;;
    dash)           cmd_dash ;;
    *)
      echo "未知命令: $cmd"
      echo
      cmd_help
      exit 1
      ;;
  esac
}

main "$@"
