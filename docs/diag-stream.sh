#!/usr/bin/env bash
# 抓一次流式工具调用的原始 SSE，判断截断发生在网关侧还是客户端侧。
# 用法：先启动网关（npm run tauri dev），再跑本脚本。
set -uo pipefail

# 默认测官方版（8778）。测你自己的高远：TARGET=gateway ./diag-stream.sh
TARGET="${TARGET:-official}"
if [ "$TARGET" = "gateway" ]; then
  DB="$HOME/Library/Application Support/gaoyuan.cydmacro.cn/waliapi.db"; PORT=8777
else
  DB="$HOME/Library/Application Support/waliapi-official.xiaofuge.cn/waliapi.db"; PORT=8778
fi
KEY=$(sqlite3 "$DB" "SELECT key FROM api_keys WHERE status=1 ORDER BY rowid LIMIT 1;")
[ -z "$KEY" ] && KEY=$(sqlite3 "$DB" "SELECT key FROM api_keys ORDER BY rowid LIMIT 1;")
[ -z "$KEY" ] && { echo "没找到密钥（库: $DB）"; exit 1; }

MODEL="${1:-gpt-5.5}"
echo "目标: $TARGET (:$PORT)   模型: $MODEL   （密钥已从本地库读取，不显示）"
echo "─────────── 原始 SSE ───────────"

curl -N -s "http://127.0.0.1:$PORT/v1/chat/completions" \
  -H "Authorization: Bearer $KEY" \
  -H "Content-Type: application/json" \
  -d @- <<JSON | tee /tmp/raw-sse.txt
{
  "model": "$MODEL",
  "stream": true,
  "messages": [{"role":"user","content":"请调用 get_weather 查询北京天气"}],
  "tools": [{
    "type": "function",
    "function": {
      "name": "get_weather",
      "description": "查询指定城市的天气",
      "parameters": {
        "type": "object",
        "properties": {"city": {"type":"string","description":"城市名"}},
        "required": ["city"]
      }
    }
  }]
}
JSON

echo
echo "─────────── 分析 ───────────"
python3 - <<'PY'
import json, re
raw = open('/tmp/raw-sse.txt', encoding='utf-8', errors='replace').read()
args, content = '', ''
n_chunks = 0
for line in raw.split('\n'):
    line = line.strip()
    if not line.startswith('data:') or line.endswith('[DONE]'): continue
    try: d = json.loads(line[5:].strip())
    except Exception: continue
    n_chunks += 1
    for ch in d.get('choices', []):
        delta = ch.get('delta') or {}
        content += delta.get('content') or ''
        for tc in (delta.get('tool_calls') or []):
            args += (tc.get('function') or {}).get('arguments') or ''
print(f"  chunk 数: {n_chunks}")
print(f"  正文({len(content)}字): {content[:80]!r}")
print(f"  工具参数({len(args)}字): {args!r}")
try:
    json.loads(args); print("  ✅ 参数是合法 JSON —— 网关侧正常，问题在 WaLiCode")
except Exception as e:
    print(f"  ❌ 参数不是合法 JSON（{e}）—— 网关侧就已截断")
PY
