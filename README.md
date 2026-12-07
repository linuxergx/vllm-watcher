# vLLM Watcher

面向**无Web权限、纯SSH终端、离线内网/信创受限环境**的轻量级vLLM长周期观测与运维TUI工具。

相比仅靠内存看一眼、关掉终端历史即丢失的同类Python小工具，**vLLM Watcher**采用纯Go零CGO单二进制交付（原生支持`linux/amd64`与`linux/arm64`），后端接入TDengine时序库并自带断网本地环形缓冲——无需Prometheus+Grafana Web栈、也不依赖DCGM驱动，解压即可在SSH终端里以类`btop`界面实时观测KV Cache、请求队列、盲文点阵吞吐波形、TTFT/TPOT/E2E分位数与可选整卡GPU状态，并支持7/30/90天周期报表与按日物化入库。

---

## 界面实拍

### 1.L0纯vLLM模式（无需部署GPU采集端）

仅抓取vLLM原生`/metrics`接口即可完整观测推理侧核心指标。下图为单卡RTX 2080 Ti（22GB）上32并发长上下文压测实拍（Prefill吞吐8863.9 Tok/s、Decode吞吐1584.2 Tok/s、KV Cache占用11.3%、32个请求并行在途）：

![L0纯vLLM模式32并发压测界面](docs/images/tui-32conc-stress.png)

### 2.L1整卡GPU同屏联动模式（接入`vllm-gpu-exporter`）

在GPU节点额外启动4.7MB纯Go轻量采集器`vllm-gpu-exporter`后，TUI会自动将同节点显卡状态合并到vLLM主屏左侧，同屏展示**KV Cache+Host GPU（利用率、显存、温度、功耗）+队列状态**，右侧展示盲文点阵双折线图与P95/P99延迟分位数：

![L1接入gpu-exporter后同屏联动界面](docs/images/tui-with-gpu-exporter.png)

---

## 系统架构与数据流转

### 架构图

![vLLM Watcher系统架构与数据流转](docs/images/architecture.png)

### 核心技术原理

1. **零侵入指标采集**：直接复用vLLM原生暴露的Prometheus `/metrics`文本接口，通过轻量HTTP客户端按固定周期并发拉取，不对推理框架做任何代码入侵或Hook注入，不占用GPU显存与推理算力。
2. **滑动实时延迟（周期差分`Δsum / Δcount`）**：vLLM原生的Histogram `_sum`和`_count`是进程启动以来的历史累计值，直接相除会随运行时间变长而严重钝化。Agent在内存中按`instance_id + metric + labels`缓存上一周期的累计值，通过相邻两次采集的差值`Δsum / Δcount`算出当前周期的真实平均延迟（TTFT/TPOT/E2E）；当检测到Counter变小（vLLM重启）时自动重置基准，当`Δcount == 0`（无新请求完成）时跳过输出避免画假直线。
3. **分位数估算（Histogram桶单调插值）**：TDengine存储各延迟指标的Histogram分桶累计值。查询周期报表或实时P95/P99时，先按`le`分桶计算时间窗内的增量`LAST(bucket_count) - FIRST(bucket_count)`，再按Prometheus标准执行桶间单调非递减修正（消除窗口边界微差引起的P95>P99倒挂），最后在目标分位命中的桶区间内做线性插值估算P50/P95/P99。
4. **纯Go无CGO时序写入与单二进制交付**：基于TDengine REST接口（`:6041`）通信，不依赖C语言动态库`libtaos.so`，因此可静态交叉编译为纯单二进制，在x86_64与ARM64/鲲鹏等离线信创Linux上开箱即用。库内按“超级表+实例自动子表”组织数据，通过Tag（`cluster_id`/`instance_id`/`model_name`）实现多机多模型隔离与快速窗口聚合。
5. **断网本地环形缓冲与自动重连**：TDengine短暂不可用或容器重启时，采集样本自动写入本地JSONL文件（严格按`local_buffer_max_rows`截断保留最新记录，防止打爆磁盘）；每个采集周期自动检测并重连TDengine，恢复后分批回放缓冲数据并自动清理空文件。
6. **SSH终端高密度盲文点阵绘图**：TUI利用Unicode Braille盲文字符块（每个字符单元包含`2×4`共8个独立像素点），在纯字符终端里实现横向2倍、纵向4倍的等效分辨率，直接绘制带Y轴刻度的折线趋势图，无需浏览器和图形桌面。

### 数据流转方式

1. **并发拉取与非阻塞退避**：`vllm-monitor-agent`按`scrape_interval`（默认`10s`）并发抓取所有vLLM目标与可选GPU节点。单节点异常时仅对该节点触发独立非阻塞退避（最长60s），不拖慢其他健康节点的采集周期。
2. **指标规范化与同节点关联**：抓取到的原始指标经周期差分派生与别名映射后批量写入TDengine；TUI查询时自动将`<instance>-host`的显卡指标合并到对应vLLM实例视图中，实现同屏联动。
3. **时序存储与按日物化**：数据写入TDengine `vllm_monitor`库下的4张超级表：
   - `vllm_metrics`：Gauge/Counter及周期差分派生指标（默认保留180天）；
   - `vllm_histograms`：Histogram分桶累计值，供P50/P95/P99计算；
   - `vllm_report_daily`：按日物化汇总表（由Agent每日定时或`vllm-cli report --materialize`写入）；
   - `vllm_metrics_1d`：按日预聚合辅助表（适配BI对接）。
4. **终端实时渲染**：`vllm-cli dash`按选定时间窗（`5s`/`10s`/`15m`/`1h`/`8h`/`24h`）动态聚合查询，实时刷新面板。

---

## 基础环境与依赖要求

### 硬件与系统支持

| 项目 | 要求 |
|------|------|
| 操作系统 | Linux（推荐Ubuntu 20.04+/22.04+、麒麟/欧拉等主流信创Linux） |
| CPU架构 | `linux/amd64`（x86_64）、`linux/arm64`（鲲鹏/飞腾等ARM64） |
| 编译依赖 | **无**（发布包为静态无CGO单二进制，无需安装Go或GCC） |
| 时序库依赖 | Docker（用于运行TDengine 3.3.2容器；也可直连已有TDengine 3.x集群） |
| GPU侧依赖 | 仅L1模式需要GPU节点具备`nvidia-smi`（不依赖DCGM/NVML开发库） |
| 终端要求 | 支持UTF-8与256色的SSH客户端（Windows Terminal、Xshell、iTerm2、Tabby等） |

### Docker镜像依赖

- **唯一必需镜像**：`docker.m.daocloud.io/tdengine/tdengine:3.3.2.0`（或官方源`tdengine/tdengine:3.3.2.0`，镜像约397MB）
- **离线环境准备**：在有网机器拉取并导出镜像，拷入内网导入：

```bash
# 有网环境导出
docker pull docker.m.daocloud.io/tdengine/tdengine:3.3.2.0
docker save -o tdengine-3.3.2.0.tar docker.m.daocloud.io/tdengine/tdengine:3.3.2.0

# 离线内网导入
docker load -i tdengine-3.3.2.0.tar
```

### 端口与网络规划

| 端口 | 所属组件 | 方向 | 说明 |
|------|----------|------|------|
| `8000`（按实际修改） | vLLM服务 | 管理节点 → GPU节点 | 拉取vLLM `/metrics`（TCP HTTP） |
| `9400`（可选） | `vllm-gpu-exporter` | 管理节点 → GPU节点 | 拉取宿主机GPU指标（仅L1模式需要） |
| `6041` | TDengine REST | 本机/管理节点内部 | Agent写入与TUI查询默认端口 |
| `6030` | TDengine原生协议 | 本机/管理节点内部 | `taos`命令行与运维排查使用 |

### 基础环境准备要点

1. **确认vLLM已暴露`/metrics`**：vLLM默认在OpenAI API服务同端口暴露`/metrics`，启动管理节点前可先测连通性：
   ```bash
   curl -sS http://<GPU节点IP>:8000/metrics | head -n 20
   ```
2. **时间同步与时区**：建议管理节点与GPU节点保持NTP时间同步（偏差<1s），默认报表统计按`Asia/Shanghai`时区切分自然日。
3. **文件权限规范**：建议按Linux标准权限部署——目录`755`、配置文件与SQL`644`、二进制与脚本`755`。

---

## 发布包结构与不同架构部署方法

从GitHub Releases下载对应架构的无源码离线包：
- **x86_64服务器**：`vllm-monitor-nosrc-<版本>-linux-amd64.tar.gz`
- **ARM64/鲲鹏服务器**：`vllm-monitor-nosrc-<版本>-linux-arm64.tar.gz`

解压后目录结构如下：

```text
vllm-monitor-nosrc-<版本>-linux-<arch>/
├── bin/
│   ├── vllm-monitor-agent   # 后台采集Agent
│   ├── vllm-cli             # 终端TUI与报表CLI
│   └── vllm-gpu-exporter    # 可选轻量GPU采集器
├── configs/
│   ├── agent.yaml           # 主配置文件
│   ├── agent.multi.yaml     # 多机/多模型配置模板
│   └── metric_aliases.yaml  # 多版本vLLM指标别名映射
├── scripts/
│   └── vllmctl.sh           # 一键启停与初始化脚本
├── sql/
│   ├── ddl.sql              # TDengine建库与超级表DDL
│   ├── report.sql           # 日报物化表DDL
│   ├── bi_views.sql         # BI查询示例
│   └── retention.sql        # 数据保留策略说明
└── docs/                    # 部署指南、指标说明与截图
```

### 部署方式一：L0纯vLLM零侵入部署（管理节点单机快速上手）

适用于不方便改动GPU宿主机、仅需监控vLLM推理指标的场景（`amd64`与`arm64`命令完全一致，替换包名即可）：

```bash
# 1.解压并进入目录（以amd64为例，arm64替换为linux-arm64包）
tar -xzf vllm-monitor-nosrc-20261208-linux-amd64.tar.gz
cd vllm-monitor-nosrc-20261208-linux-amd64

# 2.启动TDengine并自动建库建表（如需自定义离线镜像名，前置TDENGINE_IMAGE=...）
bash scripts/vllmctl.sh tdengine

# 3.修改configs/agent.yaml，将targets[].url指向真实vLLM的/metrics地址
vi configs/agent.yaml
```

`configs/agent.yaml`最小可用配置示例：

```yaml
scrape_interval: 10s
http_timeout: 3s
max_consecutive_failures: 5
backoff_base: 2s
local_buffer_path: /var/lib/vllm-monitor/buffer.jsonl
local_buffer_max_rows: 10000

targets:
  - name: vllm-node01
    url: http://192.168.1.8:8000/metrics
    cluster_id: prod-cluster
    instance_id: gpu-node01       # 历史连续性主键，建议固定不变
    model_name: Qwen3-14B

tdengine:
  host: 127.0.0.1
  port: 6041
  user: root
  password: taosdata
  database: vllm_monitor
```

```bash
# 4.后台启动采集并检查状态
bash scripts/vllmctl.sh start
bash scripts/vllmctl.sh status

# 5.打开终端实时TUI面板
bash scripts/vllmctl.sh dash
```

### 部署方式二：L1多机+整卡GPU同屏联动部署（推荐生产/长期驻留）

如需在TUI主屏同屏查看GPU利用率、显存占用、温度与功耗，按以下两步部署：

#### 步骤A：在GPU节点安装`vllm-gpu-exporter`（systemd托管）

将对应架构的`bin/vllm-gpu-exporter`拷贝至GPU节点：

```bash
sudo install -m 755 vllm-gpu-exporter /usr/local/bin/vllm-gpu-exporter

sudo tee /etc/systemd/system/vllm-gpu-exporter.service >/dev/null <<'EOF'
[Unit]
Description=vLLM GPU Exporter
After=network-online.target

[Service]
Type=simple
ExecStart=/usr/local/bin/vllm-gpu-exporter -listen :9400
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

sudo chmod 644 /etc/systemd/system/vllm-gpu-exporter.service
sudo systemctl daemon-reload
sudo systemctl enable --now vllm-gpu-exporter

# 验证指标输出
curl -sS http://127.0.0.1:9400/metrics
```

#### 步骤B：在管理节点配置`hosts`并托管`vllm-monitor-agent`

1. 将二进制与配置放到标准目录（目录`755`、配置`644`、二进制`755`）：

```bash
sudo mkdir -p /etc/vllm-monitor /var/lib/vllm-monitor
sudo chmod 755 /etc/vllm-monitor /var/lib/vllm-monitor
sudo install -m 755 bin/vllm-monitor-agent /usr/local/bin/vllm-monitor-agent
sudo install -m 755 bin/vllm-cli /usr/local/bin/vllm-cli
sudo install -m 644 configs/agent.yaml /etc/vllm-monitor/agent.yaml
```

2. 在`/etc/vllm-monitor/agent.yaml`中增加`hosts`段。**同屏联动规则**：当`hosts[].instance_id`命名为`<对应vLLM的instance_id>-host`（例如`k8s-node02`对应`k8s-node02-host`）时，TUI会自动把该卡的GPU指标合并展示到vLLM主屏左侧：

```yaml
targets:
  - name: mineru-node02
    url: http://192.168.1.8:8000/metrics
    cluster_id: xinchuang-lab
    instance_id: k8s-node02
    model_name: MinerU-1.2B-Pro

hosts:
  - name: node02-gpu
    url: http://192.168.1.8:9400/metrics
    kind: nvidia
    cluster_id: xinchuang-lab
    instance_id: k8s-node02-host
    model_name: host-nvidia
```

3. 注册`vllm-monitor-agent.service`常驻运行：

```bash
sudo tee /etc/systemd/system/vllm-monitor-agent.service >/dev/null <<'EOF'
[Unit]
Description=vLLM Monitor Agent
After=network-online.target docker.service

[Service]
Type=simple
ExecStart=/usr/local/bin/vllm-monitor-agent -config /etc/vllm-monitor/agent.yaml
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

sudo chmod 644 /etc/systemd/system/vllm-monitor-agent.service
sudo systemctl daemon-reload
sudo systemctl enable --now vllm-monitor-agent
```

4. 随时打开TUI看板或导出报表：

```bash
vllm-cli --config /etc/vllm-monitor/agent.yaml dash
vllm-cli --config /etc/vllm-monitor/agent.yaml report --period 7d
```

---

## 压测硬件侧佐证

在单卡RTX 2080 Ti（22GB）+ Kubernetes三节点Homelab环境中，使用`MinerU-1.2B-Pro`进行32并发×约2600 tokens长上下文持续压测（40s内96/96成功、0报错）：
- TUI观测到Prefill吞吐峰值达`8863.9 Tok/s`、Decode峰值`1584.2 Tok/s`、`Requests Running: 32`、`KV Cache Used: 11.3%`；
- 同步UPS功率监控记录到整机实时功耗由待机约150W飙升至近480W（UPS负载峰值70%），与TUI吞吐及延迟曲线时间轴完全吻合：

![32并发长上下文压测期间UPS实时功率与70%负载曲线](docs/images/ups-power-70pct-load.png)

---

## 日常操作与TUI快捷键

### TUI交互快捷键

| 按键 | 功能 |
|------|------|
| `j` / `k` | 切换监控实例 |
| `1` ~ `6` | 切换时间窗口（`5s` / `10s` / `15m` / `1h` / `8h` / `24h`） |
| `Tab` | 切换集群视角（多集群场景） |
| `r` | 切换实时模式 / 周期报表模式 |
| `q` | 退出TUI |

### 常用CLI命令

```bash
# 查看所有实例最新健康快照
vllm-cli --config /etc/vllm-monitor/agent.yaml status

# 查看资源消耗排行
vllm-cli --config /etc/vllm-monitor/agent.yaml top

# 输出7天/30天/90天周期汇总报表
vllm-cli --config /etc/vllm-monitor/agent.yaml report --period 30d

# 手动将过去24小时汇总物化写入vllm_report_daily日表
vllm-cli --config /etc/vllm-monitor/agent.yaml report --materialize
```

---

## 多版本vLLM指标适配

不同版本vLLM（如v0.6.x / v0.8.x / v0.10+）的Prometheus指标名可能存在差异（如`gpu_cache_usage_perc`与`kv_cache_usage_perc`）。无需重新编译二进制，直接编辑`configs/metric_aliases.yaml`按优先级追加候选指标名即可生效。

---

## 常见问题与报表口径说明

1. **报表里的`采集点数 samples=349（不是请求数）`是什么意思？**
   - `samples`指**统计时间窗内Agent成功采集并入库的有效采样次数（即时间点个数）**，不是业务发给vLLM的请求数；
   - 例如默认每`10s`采集1次，1小时满载理论为`360`个采样点。若显示`samples=349`，说明该小时内实际成功入库`349`个有效点（在线覆盖率约`97%`），用来评估这段报表统计的完整度与可信度；
   - 真正的**业务完成请求数**请看报表中的`SUCC`（`vllm:request_success_total`的周期增量`Δ`）。
2. **为什么TUI里`KV Cache`显示`Used: 0.0% / Free: 100.0%`，而`Host GPU`显示`mem 74%`？**
   - `Host GPU mem`是vLLM启动时通过`--gpu-memory-utilization`向CUDA预占的物理显存池；
   - `KV Cache (vLLM)`是该显存池中**当前正在推理的活跃请求**占用的比例，没有在途请求时归零属正常现象。
3. **为什么`Throughput Trends`在刚启动时是一条直线？**
   - 吞吐速率基于相邻采集点的Token计数差分计算，至少需要经过2个采集周期（默认20s）并产生实际推理请求后才会绘制出完整波动波形。
4. **TDengine容器重启后需要手动重启Agent吗？**
   - 不需要。断连期间数据会落盘至`local_buffer_path`，TDengine恢复后Agent会自动重连并回放缓冲数据。
