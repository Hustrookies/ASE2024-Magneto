#!/usr/bin/env bash
# B2 验收测试：llm_balance.sh —— 烧钱闸门的余额查询。
#
# 对应 SPEC2 §3.6「烧钱闸门」与 §6 R4：余额 <¥3.5 自动暂停。
# batch_runner 的 check_budget 是 **fail-closed** 的（B0 评审 I2 的修复）：
# 输出无法解析成十进制就暂停批次。所以本脚本的失败语义必须是"什么都不输出"，
# 绝不能是"输出 0"——那会把"查询失败"伪装成"余额真的是 0"，
# 而两者对闸门的意义完全不同（前者可能是网络抖动，后者是真的烧完了）。
#
# 手法：用桩 curl 拦住网络调用，既不需要真凭证也不会真的打到 DeepSeek。
#
# 用法：scripts/tests/test_llm_balance.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LB="$REPO_ROOT/scripts/llm_balance.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }

# 桩 curl：把收到的 URL 记下来（T-LB-5 要断言余额接口的路径拼对了），再吐固定 JSON
mkdir -p "$WORK/bin"
cat > "$WORK/bin/curl" <<'STUB'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in http*) echo "$a" > "$CURL_URL_FILE" ;; esac; done
if [ -n "${CURL_BODY_FILE:-}" ] && [ -f "$CURL_BODY_FILE" ]; then cat "$CURL_BODY_FILE"; fi
exit "${CURL_RC:-0}"
STUB
chmod +x "$WORK/bin/curl"
export PATH="$WORK/bin:$PATH"
export CURL_URL_FILE="$WORK/url.txt"

REAL_BODY='{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"9.44","granted_balance":"0.00","topped_up_balance":"9.44"}]}'

probe() {   # probe <body> [curl 退出码]
  printf '%s' "$1" > "$WORK/body.json"
  export CURL_BODY_FILE="$WORK/body.json" CURL_RC="${2:-0}"
  : > "$WORK/url.txt"
  env MAGNETO_GPT_TOKEN=test-token-not-a-secret \
      MAGNETO_GPT_ENDPOINT='https://api.example.invalid/v1/chat/completions' \
      bash "$LB" >"$WORK/out.txt" 2>"$WORK/err.txt"
  echo $?
}

echo "== 前置 =="
if [ -f "$LB" ]; then ok "llm_balance.sh 存在"; else bad "llm_balance.sh 存在"; fi

echo "== T-LB-1: 正常响应 -> 输出一行纯十进制余额 =="
RC=$(probe "$REAL_BODY")
check "退出码 0" "$RC" "0"
check "输出 = 9.44" "$(cat "$WORK/out.txt")" "9.44"
check "只有一行" "$(grep -c . "$WORK/out.txt")" "1"
# 这条正则就是 batch_runner 的 check_budget 用来判定"能否放行"的那条，两边必须对齐
if grep -Eq '^[0-9]+(\.[0-9]+)?$' "$WORK/out.txt"; then
  ok "输出匹配 check_budget 的十进制正则"
else
  bad "输出匹配 check_budget 的十进制正则（实得 '$(cat "$WORK/out.txt")'）"
fi

echo "== T-LB-2: 余额接口必须挂在站点根，不是 chat/completions 的路径下 =="
probe "$REAL_BODY" >/dev/null
check "请求 URL = <host>/user/balance" "$(cat "$WORK/url.txt")" "https://api.example.invalid/user/balance"

echo "== T-LB-3: 缺凭证 -> 非零退出且 stdout 为空（不得输出 0）=="
: > "$WORK/body.json"; printf '%s' "$REAL_BODY" > "$WORK/body.json"
export CURL_BODY_FILE="$WORK/body.json" CURL_RC=0
env -u MAGNETO_GPT_TOKEN MAGNETO_GPT_ENDPOINT='https://api.example.invalid/v1/chat/completions' \
  bash "$LB" >"$WORK/out3.txt" 2>"$WORK/err3.txt"
RC=$?
if [ "$RC" -ne 0 ]; then ok "缺 token -> 非零退出 (rc=$RC)"; else bad "缺 token -> 非零退出（rc=0）"; fi
check "stdout 为空（不是 0）" "$(cat "$WORK/out3.txt")" ""
if grep -q 'MAGNETO_GPT_TOKEN' "$WORK/err3.txt"; then ok "报错点名缺的是哪个环境变量"
else bad "报错点名缺的是哪个环境变量"; fi

echo "== T-LB-4: 响应不是 JSON / 缺字段 / 空响应 -> 一律非零退出且 stdout 为空 =="
for body in 'not json at all' '{}' '{"balance_infos":[]}' '' \
            '{"balance_infos":[{"currency":"CNY","total_balance":"余额: 9.44 元"}]}'; do
  RC=$(probe "$body")
  OUT="$(cat "$WORK/out.txt")"
  if [ "$RC" -ne 0 ] && [ -z "$OUT" ]; then
    ok "无法解析的响应被拒（'$(printf '%s' "$body" | head -c 40)' -> rc=$RC, stdout 空）"
  else
    bad "无法解析的响应被拒（'$(printf '%s' "$body" | head -c 40)' -> rc=$RC, stdout='$OUT'）"
  fi
done
# B0 评审 I2 的原始事故就是这一类：余额命令输出「余额: 1.23 元」，
# awk 退化成字符串比较，闸门从此永不触发。这里钉住"带单位/带文字的一律不认"。

echo "== T-LB-5: curl 失败（网络断/超时）-> 非零退出且 stdout 为空 =="
RC=$(probe "$REAL_BODY" 7)
check "curl 非零 -> 脚本非零" "$([ "$RC" -ne 0 ] && echo yes || echo no)" "yes"
check "stdout 为空" "$(cat "$WORK/out.txt")" ""

echo "== T-LB-6: 非 CNY 币种存在时仍取 CNY 那一档 =="
RC=$(probe '{"balance_infos":[{"currency":"USD","total_balance":"1.00"},{"currency":"CNY","total_balance":"7.25"}]}')
check "退出码 0" "$RC" "0"
check "取到 CNY 的 7.25" "$(cat "$WORK/out.txt")" "7.25"

echo "== T-LB-7: 脚本自身不含任何凭证（要入库，密钥只能在 /root/.magneto/gpt.env）=="
# 先确认文件在场：grep 一个不存在的文件同样返回非零，这三条断言会全部假绿
if [ -f "$LB" ]; then
  for pat in 'sk-' 'Bearer [A-Za-z0-9]\{20\}' 'api.deepseek.com'; do
    if grep -q -e "$pat" "$LB" 2>/dev/null; then bad "脚本不含 '$pat'"
    else ok "脚本不含 '$pat'"; fi
  done
else
  bad "脚本不含凭证（llm_balance.sh 不在场，无法检查）"
fi

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
