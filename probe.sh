#!/usr/bin/env bash
# Epson Connect API 契约探针 —— 在写任何 Swift 之前先用它把账号和接口跑通。
# 用法（Git Bash / WSL / macOS 都行）：
#   export EPSON_CLIENT_ID=xxx
#   export EPSON_CLIENT_SECRET=yyy
#   export EPSON_EMAIL=you@example.com
#   export EPSON_PASSWORD=zzz
#   ./probe.sh                    # 只验令牌 + 列打印机
#   ./probe.sh ./a.pdf            # 顺带真打一份
set -uo pipefail

BASE="${EPSON_BASE:-https://api.epsonconnect.com}"
CID="${EPSON_CLIENT_ID:?需要 EPSON_CLIENT_ID}"
SEC="${EPSON_CLIENT_SECRET:?需要 EPSON_CLIENT_SECRET}"
EMAIL="${EPSON_EMAIL:?需要 EPSON_EMAIL}"
PASS="${EPSON_PASSWORD:?需要 EPSON_PASSWORD}"
FILE="${1:-}"

TOKEN_CACHE=".epson-token.json"

hr() { printf '\n──────── %s ────────\n' "$*"; }
jget() { python -c "import sys,json;d=json.load(sys.stdin);print(d.get('$1',''))" 2>/dev/null; }

# ── 1. 令牌 ────────────────────────────────────────────────
hr "1/5 换取 OAuth2 令牌"
RAW=$(curl -sS -w '\n%{http_code}' -X POST \
  "$BASE/api/1/printing/oauth2/auth/token?subject=printer" \
  -u "$CID:$SEC" \
  -H 'Content-Type: application/x-www-form-urlencoded' \
  --data-urlencode 'grant_type=password' \
  --data-urlencode "username=$EMAIL" \
  --data-urlencode "password=$PASS")

CODE="${RAW##*$'\n'}"
BODY="${RAW%$'\n'*}"

echo "HTTP $CODE"
echo "$BODY" | python -m json.tool 2>/dev/null || echo "$BODY"

if [ "$CODE" != "200" ]; then
  echo
  echo "令牌没拿到，先修这一步。常见原因："
  echo "  · client_id / client_secret 不对 → 401"
  echo "  · 账号密码不对 → 400 invalid_grant"
  echo "  · 该账号没在 Epson Connect 后台开通过 API 访问 → 403"
  exit 1
fi

TOKEN=$(printf '%s' "$BODY" | jget access_token)
REFRESH=$(printf '%s' "$BODY" | jget refresh_token)
echo "$BODY" > "$TOKEN_CACHE"
echo "access_token 长度 ${#TOKEN}，已缓存到 $TOKEN_CACHE"

AUTH="Authorization: bearer $TOKEN"

# ── 2. 打印机列表 ──────────────────────────────────────────
hr "2/5 列出账号下的打印机"
RAW=$(curl -sS -w '\n%{http_code}' "$BASE/api/1/printing/printers" -H "$AUTH")
CODE="${RAW##*$'\n'}"; BODY="${RAW%$'\n'*}"
echo "HTTP $CODE"
echo "$BODY" | python -m json.tool 2>/dev/null || echo "$BODY"

if [ "$CODE" != "200" ]; then
  echo "列设备失败。若返回 403，说明令牌的 subject 作用域不对，或应用没被授权。"
  exit 1
fi

DEVICE=$(printf '%s' "$BODY" | python -c "
import sys,json
d=json.load(sys.stdin)
lst = d if isinstance(d,list) else next((v for k,v in d.items() if isinstance(v,list)), [])
if not lst: print(''); raise SystemExit
p=lst[0]
print(p.get('id') or p.get('printer_id') or p.get('device_id') or '')
" 2>/dev/null)

if [ -z "$DEVICE" ]; then
  echo
  echo "账号下没有已注册设备。先去 epsonconnect.com 或 Epson Smart Panel"
  echo "把打印机注册到同一个账号，再重跑本脚本。"
  exit 2
fi
echo "选用设备：$DEVICE"

# ── 3. 建单 ────────────────────────────────────────────────
hr "3/5 建打印任务"
JOB_BODY=$(cat <<JSON
{
  "job_name": "probe",
  "print_mode": "document",
  "print_settings": {
    "document": {
      "paper_size": "ms_a4",
      "paper_type": "pt_plain",
      "orientation": "portrait",
      "print_quality": "standard",
      "reverse_order": false,
      "fit_page": true,
      "fit_width": false,
      "copies": 1,
      "collate": false,
      "print_range": "all",
      "color_mode": "color",
      "2_sided": "none"
    }
  }
}
JSON
)

RAW=$(curl -sS -w '\n%{http_code}' -X POST \
  "$BASE/api/1/printing/printers/$DEVICE/jobs" \
  -H "$AUTH" -H 'Content-Type: application/json' \
  --data-binary "$JOB_BODY")
CODE="${RAW##*$'\n'}"; BODY="${RAW%$'\n'*}"
echo "HTTP $CODE"
echo "$BODY" | python -m json.tool 2>/dev/null || echo "$BODY"

if [ "$CODE" != "200" ] && [ "$CODE" != "201" ]; then
  echo "建单失败。若返回 400 且 message 提到 print_settings，"
  echo "说明这份参数结构和你的账号固件不匹配 —— 把上面回显贴出来，按它调。"
  exit 3
fi

JOB=$(printf '%s' "$BODY" | jget job_id)
UPLOAD=$(printf '%s' "$BODY" | jget upload_uri)
echo "job_id=$JOB"
echo "upload_uri=${UPLOAD:0:80}…"

# ── 4. 上传 ────────────────────────────────────────────────
hr "4/5 上传文件"
if [ -z "$FILE" ]; then
  echo "没传文件参数，跳过上传与下发。"
  echo "要真打： ./probe.sh ./a.pdf"
  exit 0
fi
if [ ! -f "$FILE" ]; then
  echo "文件不存在：$FILE"; exit 4
fi

SIZE=$(wc -c < "$FILE" | tr -d ' ')
echo "本地文件 $FILE  ($SIZE 字节)"

RAW=$(curl -sS -w '\n%{http_code}' -X POST "$UPLOAD" \
  -H 'Content-Type: multipart/form-data' \
  -F "file=@$FILE" \
  --max-time 600)
CODE="${RAW##*$'\n'}"; BODY="${RAW%$'\n'*}"
echo "HTTP $CODE"
[ -n "$BODY" ] && { echo "$BODY" | python -m json.tool 2>/dev/null || echo "$BODY"; }

if [ "$CODE" != "200" ]; then
  echo "上传失败。若 413 是文件太大（上限 100MB），若 401 是 upload_uri 过期，重建单重来。"
  exit 5
fi

# ── 5. 下发 + 轮询 ─────────────────────────────────────────
hr "5/5 下发并轮询状态"
RAW=$(curl -sS -w '\n%{http_code}' -X POST \
  "$BASE/api/1/printing/printers/$DEVICE/jobs/$JOB/print" \
  -H "$AUTH" -H 'Content-Type: application/json' --data-binary '{}')
CODE="${RAW##*$'\n'}"; BODY="${RAW%$'\n'*}"
echo "下发 HTTP $CODE"
[ -n "$BODY" ] && echo "$BODY" | python -m json.tool 2>/dev/null

for i in $(seq 1 30); do
  ST=$(curl -sS "$BASE/api/1/printing/printers/$DEVICE/jobs/$JOB/status" -H "$AUTH" | jget status)
  echo "  [$i] status=$ST"
  case "$ST" in
    completed|cancelled|failed) break ;;
  esac
  sleep 2
done

echo
echo "全链路跑完。上面这条命令序列，就是 Swift 客户端要复刻的东西。"
