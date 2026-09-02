## 问题

下游客户端走 `/v1/responses` 协议、上游为 Codex 账号时，只要请求体带 `prompt_cache_options`，就会在**发起网络请求之前**被网关拒绝：

```
HTTP 400  {"error":{"code":400,"message":"unsupported provider request field at /prompt_cache_options","type":"route_plan_error"}}
```

实测 WaLiCode 在 Responses 协议下**每个请求都带这个字段**，因此整条 Responses 路径不可用，只能退回 Chat 协议。

从 `request_logs` 取出的真实请求体（v0.2.6 实测，v0.2.5 / v0.2.7 行为相同）：

```json
{
  "model": "gpt-5.4",
  "input": [...],
  "instructions": "...",
  "max_output_tokens": 32768,
  "prompt_cache_key": "walicode-responses-v2:1dgr77u:91n97n",
  "prompt_cache_options": {"mode": "implicit"},
  "reasoning": {"effort": "medium"},
  "stream": true,
  "tools": []
}
```

顶层字段中只有 `prompt_cache_options` 越界，其余全部命中 `ALLOWED` 或 `STRIPPED`。

## 根因：同一字段在三处有三种待遇

| 位置 | 对 `prompt_cache_options` 的处理 |
|---|---|
| `protocol/codec/registry.rs:129` | 列为已知字段，记入 `normalized` |
| `protocol/codec/responses_codec/encode_messages.rs:60` | 列入 `DROPPED`，转换时丢弃并上报 |
| `auth_provider/codex_backend.rs:344` | 既不在 `ALLOWED` 也不在 `STRIPPED`，直接 400 |

`validate_backend_request` 的 `ALLOWED` 收了 `prompt_cache_key`，却没有与之配套的 `prompt_cache_options`。

因此同一个字段，走 Chat 协议进来时被静默丢弃、请求正常完成；走 Responses 协议进来时却阻断整个请求。**差异来自请求体是否被 codec 重建**：Chat 路径经 `responses_codec` 重新构造请求体，顺带滤掉了它；Responses 路径近似透传，于是撞上白名单。

## 为什么归入 STRIPPED 而不是 ALLOWED

`prompt_cache_options` 是 `prompt_cache_key` 的配套缓存提示（实测取值 `{"mode": "implicit"}`），不携带后端所需的请求语义，丢弃不改变模型输出。

加进 `ALLOWED` 意味着原样转发给 Codex 后端，若后端不接受则只是把 400 推到上游，风险更高。归入 `STRIPPED` 则与 Chat 路径的既有行为对齐，也与同列的 `metadata` 同性质，符合该函数注释所述「不携带请求语义的字段应当丢弃而非转发」的原则。

`prompt_cache_key` 仍照常转发，缓存能力不受影响。

## 改动

`src-tauri/src/auth_provider/codex_backend.rs`：

```rust
const STRIPPED: &[&str] = &["max_output_tokens", "metadata", "prompt_cache_options"];
```

## 验证

同一网关、同一请求体、同一条上游路径（`codex` / `auth_account` / `responses`），唯一变量是上述一行：

```
无修复  HTTP 400  unsupported provider request field at /prompt_cache_options
有修复  HTTP 200  event: response.created ...
```

新增回归测试 `backend_request_strips_prompt_cache_options`，用例字段集直接取自 `request_logs` 中的真实请求体，同时断言 `prompt_cache_key` / `reasoning` / `stream` / `store` 行为不变。已确认撤掉该行修复后此测试失败。

`cargo test --lib` 在本分支为 696 passed / 1 failed，唯一失败 `rollout_integration_tests::security_gate_block_zero_upstream` 在未打本补丁的 v0.2.7 上同样为红，与本改动无关。
