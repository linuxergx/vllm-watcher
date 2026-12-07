# 多机 / 多集群接入

多台 vLLM 写入同一个 TDengine 时，靠 **`instance_id`** 区分「这是哪一个模型实例」。  
定错或撞车，轻则曲线混在一起，重则 Agent 直接拒绝启动。

## 先建立画面

```mermaid
flowchart TB
  subgraph agents [采集侧可以是一台，也可以每台推理机各一个]
    A1["Agent<br/>拉多台 targets"]
    A2["Agent on node1"]
    A3["Agent on node2"]
  end

  TD[("同一套 TDengine<br/>vllm_monitor")]
  TUI["TUI：按 instance_id 列出实例"]

  A1 --> TD
  A2 --> TD
  A3 --> TD
  TD --> TUI
```

原则：每个「模型服务端点」对应一个稳定、唯一的 `instance_id`。  
推荐跟 **IP + 端口**（必要时再加模型名）绑定，不要用随口起的主机别名互相撞车。

## `instance_id` 怎么定

| 方式 | 配置 | 结果示例 |
|------|------|----------|
| 默认（推荐） | 不写，或写 `instance_id: auto` | `192.168.1.8_8000`（从 URL 解析） |
| 同机多模型 | `identity: host_port_model` 且填写 `model_name` | `192.168.1.8_8000_MinerU-1.2B-Pro` |
| 仅模型名 | `identity: model`（前提是模型名全局唯一） | `Qwen2.5-7B` |
| 手工指定 | `instance_id: my-stable-name` | 按你写的用（非法字符会被清洗） |

两个 target 若解析出相同 `instance_id`，Agent **会拒绝启动**，避免往同一张子表双写把数据搅乱。

## 方式 A：一个 Agent 拉多台（小规模最省事）

```yaml
targets:
  - name: mineru
    url: http://192.168.1.8:8000/metrics
    cluster_id: xinchuang-lab
    model_name: MinerU-1.2B-Pro
    # 自动 → 192.168.1.8_8000

  - name: qwen
    url: http://192.168.1.9:8000/metrics
    cluster_id: xinchuang-lab
    model_name: Qwen2.5-7B
    # → 192.168.1.9_8000

  - name: qwen-2
    url: http://192.168.1.8:8001/metrics
    cluster_id: xinchuang-lab
    model_name: Qwen2.5-7B
    # 同 IP 不同端口 → 192.168.1.8_8001
```

## 方式 B：每台推理机本地 Agent（规模大更稳）

- 每台机器只采本机，例如 `http://127.0.0.1:8000/metrics`  
- `tdengine.host` 都指向 **同一台中央库**  
- 注意：若都用 `127.0.0.1`，默认 `instance_id` 会变成 `127.0.0.1_8000`，**多机必然撞车**  

请显式区分，例如：

```yaml
url: http://10.0.0.11:8000/metrics   # 用对外可达 IP，自动得到 10.0.0.11_8000
# 或者：
instance_id: gpu01-8000
model_name: Qwen2.5-7B
```

## 看结果

```bash
./bin/vllm-cli --config configs/agent.yaml status
./bin/vllm-cli --config configs/agent.yaml dash   # j/k 切实例，Tab 切集群
```

## 主机卡（可选）

NVIDIA / 昇腾走配置顶层的 `hosts:`，与 `targets` 分开写。说明见 [DEPLOY.md](DEPLOY.md)。  
不配 `hosts` 时，多机 TUI 依然只展示各实例的 vLLM 指标。
