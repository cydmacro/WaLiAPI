## 我的环境

- 系统：macOS
- WaLiCode 版本：0.5.8 (0.6.9)
- 上游网关：自建 OpenAI 兼容网关（WaLiAPI v0.2.5 分支），渠道为 Codex 账号
- 模型：gpt-5.5，`stream: true`

## 问题描述

WaLiCode 对接 OpenAI 兼容接口时，**流式增量的第一个 chunk 被丢弃**，导致两个症状：

### 症状一：工具调用参数不完整，工具几乎全部失败

一次新开对话里 16 次工具调用全部失败：

```
"_rawArgs": "]}"
"_error": "tool 'TodoWriteTool' arguments are not valid JSON.
           This usually indicates stream truncation or malformed tool output."
```

收到的 `_rawArgs` 是完整参数的**最后两个字符**。

### 症状二：正文开头丢字符

系统提示要求把思考过程包在 `<think>...</think>` 里，但实际显示：

```
ink>          丢了 "<th"        3 字
>             丢了 "<think"     6 字
. 分析：       丢了 "<think>\n1"  9 字
```

**丢失长度不固定**，取决于上游把第一个 chunk 切在哪里。

## 定位过程

用 curl 直接抓网关返回的原始 SSE，让模型逐字输出一段以 `<think>` 开头的文本：

```
网关发出的前 6 个 chunk:  ['<th', 'ink', '>\n', '1', '.', ' 分']
拼接结果:                 '<think>\n1. 分析：测试\n</think>\n完成'   ← 完整无误
WaLiCode 显示:            'ink>\n1. 分析：测试...'                  ← 丢了第一片 '<th'
```

**第一个 chunk 恰好就是 `<th`**，与 WaLiCode 丢掉的部分完全吻合。

工具调用那边是同一个根因的另一种表现。原始 SSE 中工具参数分 5 片下发：

```json
{"index":0,"id":"call_x","type":"function","function":{"name":"get_weather","arguments":"{\""}}
{"index":0,"id":"call_x","type":"function","function":{"name":"get_weather","arguments":"city"}}
{"index":0,"id":"call_x","type":"function","function":{"name":"get_weather","arguments":"\":\""}}
{"index":0,"id":"call_x","type":"function","function":{"name":"get_weather","arguments":"北京"}}
{"index":0,"id":"call_x","type":"function","function":{"name":"get_weather","arguments":"\"}"}}
```

拼接后是合法 JSON `{"city":"北京"}`，但 WaLiCode 只保留了最后一片 `"}`（加上闭合括号即 `]}`）。

## 一个可以佐证的交叉实验

我在自建网关侧做过两次改动：

1. **改成「只有首个 delta 携带 id/name」**（这是 OpenAI 的标准约定）
   → WaLiCode 收到的 `_rawArgs` 从 `"]}"`（最后一片）变成 `"{\""`（第一片）

2. **改成「参数不分片，`done` 时一次性下发完整 JSON」**
   → 工具调用恢复正常，同一任务从 16/16 失败变为 4/4 成功

第 1 次实验说明：WaLiCode 不是按 `index` 累积分片，而是每收到一条 delta 就用其 `arguments` **整体覆盖**。
第 2 次说明：只要不分片就能绕开，但这只是权宜之计——**正文没法这么绕**，那样会失去打字机效果（实测攒齐再发会导致 24~55 秒连接静默，触发流式超时断开）。

## 补充：换模型无效，且症状会恶化为完全丢失

作者建议切到 gpt-5.4 试试，实测**无效**。

### 两个模型的原始 SSE 完全相同

同一网关、同一渠道（Codex 账号），让模型逐字输出以 `<think>` 开头的文本：

```
gpt-5.4:  9 片，前 5 片 ['<th', 'ink', '>\n', '测试', '\n']
gpt-5.5:  9 片，前 5 片 ['<th', 'ink', '>\n', '测试', '\n']
```

分片方式、首片内容完全一致，拼接结果都是完整的 `<think>\n测试\n</think>\n完成`。
**与模型无关。**

### 切到 5.4 后症状反而更严重

网关侧的请求日志显示（网关只记请求元数据，`completion_tokens` 是上游实际产出）：

| 时间 | 模型 | 状态 | 输出 tokens | 耗时 |
|---|---|---|---|---|
| 11:45:42 | gpt-5.4 | 200 | 999 | 18.3 s |
| 11:45:20 | gpt-5.4 | 200 | 1633 | 29.9 s |

网关确实返回了 999 / 1633 个 token 的内容。但 WaLiCode 在**下一轮请求**中带上的
对话历史里，这些助手消息全部记成了：

```json
{"role": "assistant", "content": "(empty response)"}
```

一次请求 24 条消息中，6 条 assistant **全部为 `(empty response)`**。

对比之前 gpt-5.5 的情况：那时至少还能收到残缺的 `ink>1. 分析：...`，
现在是**一个字都没接住**。

### 这条证据的取证方式

WaLiCode 每轮请求都会带完整对话历史，所以**它上一轮实际收到了什么，
会体现在下一轮的 `messages` 里**。把网关记录的请求体解析出来即可对照：

- 网关 `completion_tokens` 有值 → 上游确实产出了内容
- 下一轮请求体里对应的 assistant 消息为空或残缺 → 内容在客户端侧丢失

两边一对照，可以确定内容不是在网络或网关丢的。

## 补充二：工具调用修复后仍复现，且定位到具体触发条件（2026-09-01）

WaLiAPI 作者已合并修复（PR #53），工具调用参数截断的问题**已解决**。
但**正文丢首片的问题依然存在**，并且这次定位到了明确规律。

### 已排除的可能

| 排除项 | 依据 |
|---|---|
| 网关差异 | 官方 release 与自建网关**逐片输出完全一致**：`['<th', 'ink', '>\n']` |
| 版本差异 | 官方最新版全新安装，同样复现 |
| 对话历史干扰 | **全新对话**首轮即复现 |
| 网关侧截断 | 网关日志中 content 完整：`'<think>\n1. 分析：用户再次打招呼...'` |

### 触发条件：只有纯文本回复才出问题

同一个 WaLiCode 版本（0.6.9）、同一个模型（gpt-5.4）、同为流式：

| 场景 | 界面渲染 |
|---|---|
| **回复中带工具调用** | 「思考过程」被正确识别并折叠为可展开组件 ✅ |
| **纯文本回复（无工具调用）** | 直接显示原始文本 `ink>`，`<th` 消失 ❌ |

推测客户端有两条渲染路径：

- 带工具调用时，回合结束后从**完整消息**解析 `<think>`，此时内容已拼装完毕 → 成功
- 纯文本回复走**边流边解析**，`<think>` 被切成 `<th` + `ink>` 两片，
  解析器在第一片中匹配不到完整标签，**把 `<th` 缓冲后未再吐出** → 丢失

即：**问题不在「累积」而在「跨 chunk 边界的标签匹配」**——
解析器遇到疑似标签开头时缓冲了内容，匹配失败后没有把缓冲内容还原输出。

### 建议的修复方向

流式解析标签时，若当前缓冲内容无法构成完整标签且后续字符已证明不匹配，
应当把缓冲的原始文本**原样输出**，而不是丢弃。或者对 `<think>` 采用
「先完整累积再解析」的策略，与带工具调用时的路径保持一致。

## 建议

按 OpenAI 流式规范，`tool_calls` 应按 `index` 累积 `function.arguments` 分片；
`content` 也应从第一个 chunk 开始完整累积。

目前的实现对接任何**逐片下发**的 OpenAI 兼容网关都会出问题，不限于我这个自建网关。

## 附：复现方式

```bash
curl -N http://<你的网关>/v1/chat/completions \
  -H "Authorization: Bearer sk-xxx" -H "Content-Type: application/json" \
  -d '{"model":"gpt-5.5","stream":true,
       "messages":[{"role":"user","content":"请严格逐字输出：<think>\n1. 分析：测试\n</think>\n完成"}]}'
```

对比 curl 抓到的原始 SSE 与 WaLiCode 界面显示的内容，即可看到首片丢失。
