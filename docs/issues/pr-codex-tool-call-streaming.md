Fixes #52

## 问题

`Responses → Chat` 流式转换时，`function_call_arguments.delta` 的**每个分片**都重复携带完整的 `id` / `type` / `function.name`。OpenAI 的流式约定是只有首个 delta 带这些身份字段，后续仅带 `index` + `arguments`。

部分客户端（实测 WaLiCode）不按 `index` 累积分片，而是每收到一条 delta 就用其 `arguments` 整体覆盖，导致只保留某一片而非拼接结果。实测 16 次工具调用全部失败，客户端只收到参数末尾的 `"]}"`。

## 为什么不是「只让首个 delta 带身份字段」

先按 OpenAI 约定改成仅首个 delta 携带 `id`/`name`，格式合规了，但**问题依旧**——只是从「只剩最后一片」变成「只剩第一片」（`_rawArgs` 从 `"]}"` 变成 `"{\""`）。

这说明这类客户端根本不做分片累积，不管每片带不带身份字段都会出错。**只要分片，就会坏。**

## 改动

`function_call_arguments.delta` 不再下发 `tool_calls` chunk（仍调用 `merge_tool_event_fields` 维护 `call_id`/`name` 状态），完整参数在 `function_call_arguments.done` 时一次性发出。

`done` 分支**无需改动**——`complete_tool_call()` 中 `call.arguments` 的语义是「已下发给下游的部分」，删除 delta 分支的 `push_str` 后它恒为空，`remaining` 自然等于完整参数字符串：

```rust
let remaining = if call.arguments.is_empty() {
    arguments.to_string()          // ← 未下发过分片，remaining 即完整参数
} else if arguments == call.arguments {
    String::new()
} // ...
```

这同样符合 OpenAI 协议（协议未强制要求分片），按 `index` 正确累积的客户端收到一整块参数也能正常工作，因此对两类客户端都安全。

**代价**：工具调用参数失去逐字流式显示效果。正文 `response.output_text` 不受影响。

## 效果对比

修复前，8 个 chunk，参数分 5 片：

```json
{"delta":{"tool_calls":[{"index":0,"id":"call_x","type":"function","function":{"name":"get_weather","arguments":"{\""}}]}}
{"delta":{"tool_calls":[{"index":0,"id":"call_x","type":"function","function":{"name":"get_weather","arguments":"city"}}]}}
{"delta":{"tool_calls":[{"index":0,"id":"call_x","type":"function","function":{"name":"get_weather","arguments":"\":\""}}]}}
{"delta":{"tool_calls":[{"index":0,"id":"call_x","type":"function","function":{"name":"get_weather","arguments":"北京"}}]}}
{"delta":{"tool_calls":[{"index":0,"id":"call_x","type":"function","function":{"name":"get_weather","arguments":"\"}"}}]}}
```

修复后，4 个 chunk，参数 1 片完整：

```json
{"delta":{"tool_calls":[{"index":0,"id":"call_x","type":"function","function":{"name":"get_weather","arguments":"{\"city\":\"北京\"}"}}]}}
```

## 验证

同一任务在新开的 WaLiCode 对话中重跑（新对话是为避免历史中已损坏的消息干扰判断）：

| | 工具调用次数 | 参数截断次数 |
|---|---|---|
| 修复前 | 16 | 16 |
| 修复后 | 4 | 0 |

单元测试：本分支 `cargo test --lib` 为 **675 passed / 1 failed**。

唯一失败的 `rollout_integration_tests::security_gate_block_zero_upstream` 与本改动无关——在**未打本补丁的 v0.2.5 上同样为红**（已用 `git stash` 交叉验证），属于既有失败。

新增回归测试 `stream_tool_call_arguments_delivered_whole_not_piecemeal`：断言 delta 阶段不产生任何 `tool_calls` 输出，`done` 时 `id` 与完整参数各恰好出现一次。

## 复现方式

```bash
curl -N http://127.0.0.1:8777/v1/chat/completions \
  -H "Authorization: Bearer sk-xxx" -H "Content-Type: application/json" \
  -d '{"model":"gpt-5.5","stream":true,
       "messages":[{"role":"user","content":"调用 get_weather 查询北京天气"}],
       "tools":[{"type":"function","function":{"name":"get_weather",
         "parameters":{"type":"object","properties":{"city":{"type":"string"}}}}}]}'
```

渠道类型为 Codex 账号（`provider: codex`，走 Responses API）。
