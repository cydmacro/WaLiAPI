# [Bug] Codex 渠道流式工具调用会被部分客户端截断（每片 delta 重复携带 id/name）

## 现象

通过网关调用 Codex 账号（`provider: codex`）时，客户端如果不按 `index`
累积 `tool_calls` 分片、而是用 `id` 定位后整体覆盖 `arguments`（例如
WaLiCode），流式工具调用会**几乎全部失败**：

```
"_rawArgs": "]}"
"_error": "tool call arguments are not valid JSON.
           This usually indicates stream truncation."
```

实测：16 次工具调用，16 次全部只收到参数的最后两个字符。

## 复现

```bash
curl -N http://127.0.0.1:8777/v1/chat/completions \
  -H "Authorization: Bearer sk-xxx" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "gpt-5.5",
    "stream": true,
    "messages": [{"role":"user","content":"调用 get_weather 查询北京天气"}],
    "tools": [{"type":"function","function":{"name":"get_weather",
      "parameters":{"type":"object","properties":{"city":{"type":"string"}}}}}]
  }'
```

观察原始 SSE，`response.function_call_arguments.delta` 转换出的每个
`tool_calls` chunk 都携带完整的 `id` / `type` / `function.name`：

```json
data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_xxx","type":"function","function":{"name":"get_weather","arguments":"{\""}}]}}]}
data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_xxx","type":"function","function":{"name":"get_weather","arguments":"city"}}]}}]}
data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_xxx","type":"function","function":{"name":"get_weather","arguments":"\":\""}}]}}]}
...
```

## 根因

**位置**：`src-tauri/src/protocol/codec/responses_codec/state.rs`
第 209-221 行（v0.2.5 / commit `0708393`），
`response.function_call_arguments.delta` 分支：

```rust
Some("response.function_call_arguments.delta") => {
    self.role(&mut output);
    let index = self.tool_index(&event).unwrap_or(0);
    self.merge_tool_event_fields(index, &event);
    if let Some(delta) = event.get("delta").and_then(Value::as_str) {
        let (call_id, name) = {
            let entry = self.tool_calls.entry(index).or_default();
            entry.arguments.push_str(delta);
            (entry.call_id.clone(), entry.name.clone())
        };
        output.push(self.chunk(serde_json::json!({"tool_calls":[{"index":index,"id":call_id,"type":"function","function":{"name":name,"arguments":delta}}]}), None));
    }
}
```

每个分片都重新构造了完整的 `id` / `type` / `function.name`，而 OpenAI 的
流式约定是**只有首个 delta 携带这些身份字段**，后续 delta 仅带
`index` + `function.arguments`。

一部分客户端用"带 id 即新工具调用"判断分片边界，每条都带身份字段会
让它们每收到一片就重置一次参数，最终只保留最后一片。

## 已尝试的修复方案

**方案一**：只让首个 delta 携带身份字段，符合 OpenAI 协议。

结果：**问题依然存在**，只是从"只剩最后一片"变成"只剩第一片"
（`_rawArgs` 从 `"]}"` 变成 `"{\""`）。说明该客户端**根本不按 index
累积分片**，而是每收到一条 delta 就直接整体覆盖 `arguments`，不看
有没有 `id`。分片越多、覆盖次数越多，这类客户端都会出错。

**方案二（采用）**：`function_call_arguments.delta` 不再下发任何
`tool_calls` chunk（仍调用 `merge_tool_event_fields` 更新内部的
`call_id`/`name` 状态），完整参数改到 `function_call_arguments.done`
时一次性发出。

### 补丁

同一位置（`state.rs` 第 209 行起），删除下发逻辑：

```diff
 Some("response.function_call_arguments.delta") => {
     self.role(&mut output);
     let index = self.tool_index(&event).unwrap_or(0);
     self.merge_tool_event_fields(index, &event);
-    if let Some(delta) = event.get("delta").and_then(Value::as_str) {
-        let (call_id, name) = {
-            let entry = self.tool_calls.entry(index).or_default();
-            entry.arguments.push_str(delta);
-            (entry.call_id.clone(), entry.name.clone())
-        };
-        output.push(self.chunk(serde_json::json!({"tool_calls":[{"index":index,"id":call_id,"type":"function","function":{"name":name,"arguments":delta}}]}), None));
-    }
 }
```

**`function_call_arguments.done` 分支无需任何改动。** 关键在于同文件
`complete_tool_call()` 里 `remaining` 的算法（第 137 行起）：

```rust
let remaining = if call.arguments.is_empty() {
    arguments.to_string()          // ← 未下发过任何分片，remaining 即完整参数
} else if arguments == call.arguments {
    String::new()
} else if let Some(remaining) = arguments.strip_prefix(&call.arguments) {
    remaining.to_string()
} else { /* ... */ };
```

`call.arguments` 语义是"已下发给下游的部分"。删掉 delta 分支里的
`entry.arguments.push_str(delta)` 后它始终为空，`done` 时
`remaining` 自然等于完整参数字符串，由既有代码一次性发出：

```rust
output.push(self.chunk(serde_json::json!({"tool_calls":[{
    "index":index,"id":call_id,"type":"function",
    "function":{"name":name,"arguments":remaining}}]}), None));
```

### 为什么这样安全

同样符合 OpenAI 协议——协议未强制要求分片；按 `index` 正确累积的
客户端收到一整块参数同样能正常工作。代价是工具调用参数失去逐字流式
显示效果，正文（`response.output_text`）不受影响。

### 修复前后的 SSE 对比

修复前（8 个 chunk，参数分 5 片）：

```json
{"delta":{"tool_calls":[{"index":0,"id":"call_x","type":"function","function":{"name":"get_weather","arguments":"{\""}}]}}
{"delta":{"tool_calls":[{"index":0,"id":"call_x","type":"function","function":{"name":"get_weather","arguments":"city"}}]}}
{"delta":{"tool_calls":[{"index":0,"id":"call_x","type":"function","function":{"name":"get_weather","arguments":"\":\""}}]}}
{"delta":{"tool_calls":[{"index":0,"id":"call_x","type":"function","function":{"name":"get_weather","arguments":"北京"}}]}}
{"delta":{"tool_calls":[{"index":0,"id":"call_x","type":"function","function":{"name":"get_weather","arguments":"\"}"}}]}}
```

修复后（4 个 chunk，参数 1 片完整）：

```json
{"delta":{"tool_calls":[{"index":0,"id":"call_x","type":"function","function":{"name":"get_weather","arguments":"{\"city\":\"北京\"}"}}]}}
```

### 验证

同一个任务（"把某分支代码复制到另一分支并编译"）在**新开的对话**中重跑
（避免历史里已损坏的消息干扰判断）：

| | 工具调用次数 | 参数截断次数 |
|---|---|---|
| 修复前 | 16 | 16 |
| 修复后 | 4 | 0 |

单元测试：`cargo test --lib` 653 passed（1 个既有失败
`security_gate_block_zero_upstream` 与本改动无关，改动前即为红色）。

## 补丁

参见本仓库 fork（cydmacro/gateway）的以下提交：

- `7a31d45` — 第一版方案（不充分，仅记录排查过程）
- `58dcf26` — 第二版方案（生效）

如需要，我可以提交 PR。

## 环境

- WaLiAPI 版本：v0.2.5（同步至该版本时发现）
- 渠道类型：Codex 账号（Responses API）
- 客户端：WaLiCode Version 0.5.8 (0.6.9)
