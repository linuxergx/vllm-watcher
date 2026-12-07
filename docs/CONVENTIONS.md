# 产品口径（约定）

面向内网 / 信创现场：**Agent + TDengine + dash（TUI）+ 周期报表**。

## 采集

- 默认 **`scrape_interval: 10s`**（允许 5s～60s）。
- 要看「此刻」原始值：直接 `curl <vllm>/metrics | grep …`，不必把 Agent 打到更短间隔。
- 入库时间戳 = **Agent 采集时刻**（不是模型节点自带时间）。

## 多机多模型

- 在 `configs/agent.yaml` 的 **`targets`** 里为每个模型写一条 URL。
- 历史是否连续，只看 **`instance_id`**：
  - 要复用旧曲线 / 月报：`instance_id` 必须与以前一致（若用自动 `IP_端口` 命名，则 IP+端口也不能变）。
  - `instance_id` 不一致 → **视为新模型/新序列**，分开统计。
- 换模型、复用端口：换新 `instance_id`（或 `identity: host_port_model`），不要指望事后自动拆历史。

## 指标名（多版本 vLLM）

- 采集：入库所有 `vllm:*`（可选 `host:gpu_*`）。
- 展示：`configs/metric_aliases.yaml` 把 TTFT/TPOT/E2E 等映射到多名候选；**改 YAML 即可，一般不用重编**。

## 配置变更

- 改 `targets` / 采集参数 / TDengine：需 **重启 Agent**（`stop` + `start`）。
- 改 `metric_aliases.yaml`：重新打开 `dash` 即可。
- 现场配置文件：仓库内 **`configs/agent.yaml`**。

## 时区与日报

- 配置 **`timezone: Asia/Shanghai`**（默认）。
- 「昨天」物化 / 日报日界按此时区的自然日。
- Docker 是否开机自启：服从现场运维规范，本工具不强绑。

## TUI

- 对外主推 **`dash`**；`status` / `top` 可保留。
- 列表总览多实例 + 选中看详情；注意区分 STALE / 无数据 / 忙碌。
