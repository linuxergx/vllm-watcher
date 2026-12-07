# 部署手册

这份文档写给 **大约一年经验的运维 / SRE**：你不用先啃源码，按顺序做就能在机器上看到监控。

建议阅读方式：

1. 先看 **架构图**，知道东西怎么串起来  
2. 照 **§0 开箱** 跑通一遍  
3. 日常只记 `vllmctl`；出问题翻 **§4 排障**  
4. 表结构、指标算法放在附录，用到再查  

所有运维动作尽量走同一个入口：

```bash
bash scripts/vllmctl.sh help
```

---

## 整体架构（先建立画面）

系统可以想成三步：**采 → 存 → 看**（报表可选）。

```mermaid
flowchart LR
  subgraph sources [数据从哪来]
    VLLM["vLLM<br/>/metrics"]
    GPU["GPU exporter<br/>可选 L1"]
  end

  Agent["vllm-monitor-agent<br/>定时拉取并解析"]
  TD[("TDengine<br/>库 vllm_monitor")]
  TUI["vllm-cli TUI<br/>终端看数"]
  BI["报表 / FineBI<br/>可选"]

  VLLM --> Agent
  GPU -.-> Agent
  Agent -->|"写入 REST :6041"| TD
  TD --> TUI
  TD -.-> BI
```

虚线表示 **可选**：不装 GPU exporter 不影响主路径。你照样能用 TUI 看排队、KV Cache、吞吐和延迟。

### 交付分层

```mermaid
flowchart TB
  L0["L0 默认<br/>agent + cli + TDengine<br/>能采 vLLM、能 TUI"]
  L1["L1 按需<br/>+ gpu-exporter<br/>才有整卡 util、显存、温度"]
  L0 --> L1
```

| 层级 | 你得到什么 | 你要带什么 |
|------|------------|------------|
| **L0** | 模型侧监控（队列 / KV / 吞吐 / 延迟） | 两个主程序 + 配置 + 本手册 |
| **L1** | 主机显卡硬件视角 | 再带 `vllm-gpu-exporter` |

配置上记得拆开写：

- **`targets`**：采哪些 vLLM（L0 必填）  
- **`hosts`**：采哪些主机卡（L1 可选；不写就没有显卡面板，完全正常）

多机、多模型怎么避免 ID 撞车，见 [MULTI_NODE.md](MULTI_NODE.md)。

---

## 0. 开箱：从零到 TUI 有数

目标：在一台装了 Docker 的机器上，**五步之内**打开终端监控界面，并且能看到至少一个实例的数字。

**开始前确认两件事：**

1. 本机有 Docker  
2. 你能访问某台 vLLM 的指标页，例如：  
   `curl -sf http://192.168.1.8:8000/metrics | head`  
   能刷出一堆文本再往下做。

| 步骤 | 你在做什么 | 具体操作 |
|------|------------|----------|
| 1 | 起时序数据库 | `bash scripts/vllmctl.sh tdengine` |
| 2 | 准备程序 | 源码机：`bash scripts/vllmctl.sh build`；或解压别人打好的 `dist/*.tar.gz` |
| 3 | 告诉 Agent 采谁 | 编辑 `configs/agent.yaml`，把 `targets[].url` 改成你的 `/metrics` 地址 |
| 4 | 启动采集 | `bash scripts/vllmctl.sh start` |
| 5 | 打开终端界面 | `bash scripts/vllmctl.sh dash` |

**怎样叫成功：**

- 右侧实例列表里出现你的实例  
- KV Cache、Running、Waiting 有数值（可以是 0，但不能整页空白）  
- 顶栏 Health 不要长时间停在 `ERR`

日常启停：

```bash
bash scripts/vllmctl.sh start
bash scripts/vllmctl.sh status
bash scripts/vllmctl.sh dash
bash scripts/vllmctl.sh stop
```

### 以后发新版本，怎么升级才不丢配置？

配置始终在仓库目录 `configs/agent.yaml`，升级只换二进制：

```bash
bash scripts/vllmctl.sh build
bash scripts/vllmctl.sh stop
bash scripts/vllmctl.sh start
```

现场真正生效的配置就是仓库目录里的 **`configs/agent.yaml`**（targets、instance_id、库地址都在这里）。  
改完配置后需要 `stop` 再 `start` 才会生效。

---

## 1. 数据怎么流动（方便你排障时顺着摸）

出问题时，按箭头从左查到右：源通不通 → Agent 跑没跑 → 库有没有 → TUI 能否读到。

```mermaid
sequenceDiagram
  participant V as vLLM /metrics
  participant A as Agent
  participant B as 本地缓冲<br/>库挂了才用
  participant T as TDengine
  participant U as TUI

  loop 每隔 scrape_interval（默认约 10s）
    A->>V: HTTP GET
    V-->>A: Prometheus 文本
    A->>A: 解析白名单 vllm:* / host:*
    alt TDengine 正常
      A->>T: INSERT 写入
    else TDengine 暂时不可用
      A->>B: 先落本地 jsonl
      Note over A,B: 恢复后再刷回库
    end
  end
  U->>T: 只读查询
  T-->>U: 最新值 / 曲线 / 报表
```

要点只有三个：

1. **TUI 不直连 vLLM**，它只查库；库是空的，界面一定是空的。  
2. Agent 挂了或写库失败，界面会变 `STALE` / `ERR`。  
3. 库短暂挂掉时，Agent 会先写本地缓冲，恢复后自动补——不一定丢光。

---

## 2. 日常命令：一个 `vllmctl` 就够

仓库里和运维相关的脚本只保留三个：

| 文件 | 什么时候用 |
|------|------------|
| **`scripts/vllmctl.sh`** | 现场几乎所有操作 |
| `scripts/build.sh` | 开发机编译（也可 `vllmctl build`） |
| `scripts/package.sh` | 打迁移包（也可 `vllmctl package`） |

常用子命令：

```bash
bash scripts/vllmctl.sh help                  # 看全部说明
bash scripts/vllmctl.sh tdengine              # 起 TDengine 并建库建表
bash scripts/vllmctl.sh build [amd64|arm64]   # 编译
bash scripts/vllmctl.sh package [amd64|arm64] # 打 tar.gz，不要整仓打包
bash scripts/vllmctl.sh start|stop|status     # 启停与状态
bash scripts/vllmctl.sh dash                  # 打开 TUI
bash scripts/vllmctl.sh materialize           # 手动补「日报」表（见下）
```

### `materialize`：给报表系统准备「按天一行」的数

很多同事会把这个和 TUI 里按 `r` 看成一回事，其实不是。

| | TUI 按 `r`（7 天 / 30 天 / 90 天） | `materialize` |
|--|-----------------------------------|---------------|
| 做什么 | 临时把原始数据现算一遍给你看 | 把近约 24 小时汇总 **写进数据库** |
| 写不写库 | **不写** | 写入 `vllm_report_daily` |
| 给谁用 | 现场运维盯盘 | FineBI / 月报 / 长期统计 |

```bash
bash scripts/vllmctl.sh materialize
# 等价于：
# ./bin/vllm-cli --config configs/agent.yaml report --materialize
```

需要日报入库时手动跑；同一天同一实例已有数据会跳过，可以放心重跑。

---

## 3. 配置改哪里、离线镜像怎么备

### 只认这一份文件

```text
configs/agent.yaml
```

改完后必须 `stop` + `start` 才会生效。

最小可用配置示意：

```yaml
targets:
  - name: my-vllm
    url: http://192.168.1.8:8000/metrics   # 改成你的地址
    cluster_id: lab
    model_name: MyModel
    # instance_id 可省略（默认用 IP_端口）
    # 一旦线上跑过，不要随便改 instance_id，否则历史曲线对不上

tdengine:
  host: 127.0.0.1
  port: 6041
  user: root
  password: taosdata
  database: vllm_monitor
```

需要主机显卡时，再加 `hosts`（与 `targets` 分开）：

```yaml
# hosts:
#   - name: node-gpu
#     kind: nvidia                 # 昇腾写 ascend
#     url: http://192.168.1.8:9400/metrics
#     instance_id: 填成和上面 vLLM 相同 → 同一张 TUI 卡片叠在一起
```

在「有显卡的那台机器」上启动 exporter：

```bash
./bin/vllm-gpu-exporter -listen :9400
```

改完 `configs/agent.yaml` 后：

```bash
bash scripts/vllmctl.sh stop
bash scripts/vllmctl.sh start
```

### 内网离线：镜像要自己带

`vllmctl tdengine`：**起容器 + 建库建表**。  

- 本机 **已有** 镜像 → 直接用  
- 本机 **没有** 镜像且能上网 → `docker run` 会顺带拉取  
- **完全离线** → 事先 `docker save` / `docker load`

有网机器上打包：

```bash
docker pull docker.m.daocloud.io/tdengine/tdengine:3.3.2.0
docker save docker.m.daocloud.io/tdengine/tdengine:3.3.2.0 -o tdengine-3.3.2.0.tar
```

离线机导入后再启动：

```bash
docker load -i tdengine-3.3.2.0.tar
TDENGINE_IMAGE=docker.m.daocloud.io/tdengine/tdengine:3.3.2.0 \
  bash scripts/vllmctl.sh tdengine
```

（若 `docker load` 后镜像名不同，把环境变量改成 `docker images` 里看到的名字即可。）

---

## 4. 排障：对照症状处理

可以按数据流从左到右想：**metrics 通不通 → Agent 在不在 → 库有没有 → 界面能不能读**。

| 你看到的现象 | 优先怀疑 | 建议动作 |
|--------------|----------|----------|
| TUI 空白、没有实例 | Agent 没起来，或库是空的 | `bash scripts/vllmctl.sh status`；`docker ps \| grep tdengine`；看 `logs/agent.log` |
| Health 一直 `STALE` | 采集中断，或写库失败 | `tail -n 50 logs/agent.log`；对 `targets.url` 再 `curl` 一次 |
| Health `ERR` | 连不上 TDengine | 核对 `configs/agent.yaml` 里 `tdengine` 段；本机 `6041` 是否在听 |
| `curl /metrics` 有数据，TUI 仍空 | Agent 没刮到，或配置指错 | 看 Agent 日志是否 scrape 成功；确认改的是 `configs/agent.yaml` 且已重启 |
| 升级后曲线「断档」 | `instance_id` 变了 | 把 `configs/agent.yaml` 里的 `instance_id` 改回旧值 |
| `tdengine` 起不来 | 没镜像，或端口被占 | 见上一节离线步骤；`ss -lntp \| grep 6041` |
| 只要模型指标、不要显卡 | — | **不要配置 `hosts`**，这是预期行为 |

快速自检抄这段：

```bash
curl -sf http://<vllm主机>:8000/metrics | head
bash scripts/vllmctl.sh status
docker ps | grep tdengine
tail -n 50 logs/agent.log
```

---

## 5. TUI 怎么用

```bash
bash scripts/vllmctl.sh dash
# 或：
./bin/vllm-cli --config configs/agent.yaml dash
```

### 键盘（记最常用的几个即可）

| 按键 | 作用 |
|------|------|
| `j` / `k` | 下一个 / 上一个实例（和 Vim 一样，等于 ↓ / ↑） |
| `Tab` | 按集群过滤 |
| `1`～`6` | 切换时间窗（5 秒～24 小时）；在报表模式则是 7 天 / 30 天 / 90 天 |
| `r` | 进入周期报表；再按一次回到实时 |
| `q` | 退出 |

### 读数时请记住

- 界面上的数来自 **数据库**，不是「此刻临时打了一次 vLLM」。  
- 按 `r` 看到的周/月汇总是 **现算**，不会写入 `vllm_report_daily`。  
- **KV Cache** 是 vLLM 内部的 KV 占用，**不是** `nvidia-smi` 那种整卡利用率。要看整卡，需要 L1。  
- 报表里的 `samples=` 是 **采集到了多少个点**，不是用户请求数。

想了解每个面板数字怎么算出来的，见 [附录 C](#附录-c-tui-指标怎么来的选读)。

---

## 从 GitHub 下载预编译包

打了版本标签（如 `v1.0.0`）后，GitHub Actions 会自动编译并挂到 **Releases**。  
内网机器一般：**下载对应架构的 `.tar.gz` → 解压 → 按 §0 安装**，不必在现场装 Go。

## 从 GitHub 获取预编译包

打了版本标签（如 `v1.0.0`）后，GitHub Actions 会自动编译 amd64/arm64 包并挂到仓库 **Releases**。  
内网机器一般流程：**下载对应架构的 `.tar.gz` → 解压 → 按 §0 安装**，现场不必装 Go。

也可以在有 Go 的机器上自己打：

```bash
bash scripts/vllmctl.sh package amd64   # x86
bash scripts/vllmctl.sh package arm64   # 鲲鹏等 aarch64
```

`uname -m`：`x86_64` → amd64；`aarch64` → arm64。  
**不要**把整个 git 目录（含 `data/`、`logs/`）打包拷走。发版：换二进制后 `stop && start`。

---

## 7. 仓库目录（知道改哪、别误删就行）

| 路径 | 说明 |
|------|------|
| `bin/` | 编译或解压出来的可执行文件 |
| `configs/` | 现场配置（改这里再 `stop && start`） |
| `scripts/vllmctl.sh` | 运维总入口 |
| `sql/` | 建表语句（起库时脚本会自动执行） |
| `docs/` | 文档（本文是主手册） |
| `cmd/`、`internal/` | Go 源码；日常运维一般不用动 |
| `data/`、`logs/` | 本地缓冲与日志；**不要打进迁移包** |

---

## 附录 A：库里有哪些表

库名固定为 **`vllm_monitor`**。Agent 负责写；TUI / BI 只读。

```mermaid
flowchart TB
  Agent[Agent 采集] --> M["vllm_metrics<br/>每次 scrape 的 gauge/counter"]
  Agent --> H["vllm_histograms<br/>延迟 bucket"]
  Agent --> R["vllm_report_daily<br/>按天汇总，给 BI"]
  M --> Readers[TUI / FineBI]
  H --> Readers
  R --> Readers
```

| 表 | 谁写 | 里面是什么 |
|----|------|------------|
| `vllm_metrics` | Agent 每次采集 | 常用指标（vLLM；若开了 L1 还有 `host:*`） |
| `vllm_histograms` | Agent | 延迟直方图桶，用来算分位 |
| `vllm_report_daily` | 定时任务或 `materialize` | 每个实例每天一行，方便月报 |

程序会按实例自动建子表，名字类似 `m_实例名`、`h_实例名`、`rd_实例名`。  
字段细节见仓库 `sql/ddl.sql`、`sql/report.sql`。连接默认走 REST **6041** 端口。

快速确认库里有没有数：

```sql
SELECT LAST(ts), metric_name, LAST(metric_value), instance_id
FROM vllm_monitor.vllm_metrics
GROUP BY metric_name, instance_id
LIMIT 50;
```

---

## 附录 B：常见指标名

| 指标名 | 含义 | 单位 |
|--------|------|------|
| `vllm:num_requests_running` / `waiting` | 正在跑 / 正在排队的请求 | 个 |
| `vllm:gpu_cache_usage_perc` | KV Cache 占用 | % |
| `vllm:prompt_tokens_total` / `generation_tokens_total` | 输入 / 输出 token 累计值 | tok |
| `vllm:ttft_seconds` / `tpot_seconds` / `e2e_latency_seconds` | 首字 / 每 token / 端到端延迟 | 秒 |
| `vllm:request_success_total` | 成功结束次数（带 finished_reason） | 次 |
| `host:gpu_*` | 主机显卡（需 gpu-exporter） | 视具体指标 |

---

## 附录 C：TUI 指标怎么来的（选读）

整体仍是：**采集写入库 → 界面查库展示**。

| 你在界面上看到的 | 实际怎么得到 |
|------------------|--------------|
| Running / Waiting / KV | 取库里该指标的最新值 |
| Prompt / Gen 的 Tok/s 曲线 | 优先用 token **累计值的差分 ÷ 时间间隔**；没有累计值再用现成的 avg 吞吐指标 |
| P95 / P99 | 对 histogram 桶做窗口首尾差分，再在本地算分位；窗口太短也会抬到至少约 5 分钟 |
| 7 天 / 30 天 / 90 天报表 | 对原始表现场聚合；**不会**去读 `vllm_report_daily` |
| 饱和度 | 「waiting > 0」的采集次数占比 |
| 在线覆盖 | 实际采集点数 ÷ 按 10 秒一拍期望该有的点数 |

**差分**可以记成一句话：后一次采样减去前一次。  
若还要速率，再除以两次采样之间的秒数。服务重启导致累计值突然变小，会按 0 处理，避免界面蹦出离谱负数。
