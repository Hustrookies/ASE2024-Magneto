#!/usr/bin/env bash
# 打印当前 LLM 账户余额（元，纯十进制一行），供 batch_runner.sh 的 --balance-cmd 使用。
#
# 为什么单独一个脚本：--balance-cmd 的字符串会原样出现在 batch_runner 的命令行与
# MANIFEST 里，直接内联 curl 就得把 endpoint 一起写进去；而闸门要在 B2/B3/B4 三个批次
# 上各跑一次，把"怎么取余额"收敛到一处，才不会三处各写一版、各自漂移。
#
# **失败语义是"什么都不输出"，不是"输出 0"。** batch_runner 的 check_budget 是 fail-closed
# 的（B0 评审 I2 的修复）：拿不到能解析成十进制的输出就暂停批次。若这里在查询失败时
# 退化成打印 0，就把"网络抖动"伪装成了"余额真的烧完了"——两者对闸门的处置完全不同，
# 而读数上无法区分。同理，带单位或带文字的响应（"余额: 9.44 元"）一律拒绝：
# B0 之前 awk 会把它当字符串比较，闸门从此永不触发。
#
# 凭证只从环境变量读（MAGNETO_GPT_TOKEN / MAGNETO_GPT_ENDPOINT，由 /root/.magneto/gpt.env
# 注入），本脚本不含任何密钥与厂商域名，可安全入库。
#
# 用法：
#   set -a; . /root/.magneto/gpt.env; set +a
#   scripts/llm_balance.sh                       # -> 9.44
#   scripts/batch_runner.sh ... --cost-gate 3.5 --balance-cmd '<repo>/scripts/llm_balance.sh'
set -uo pipefail

: "${MAGNETO_GPT_TOKEN:?MAGNETO_GPT_TOKEN 未设置——无法查询余额；闸门会 fail-closed 暂停批次}"
: "${MAGNETO_GPT_ENDPOINT:?MAGNETO_GPT_ENDPOINT 未设置——无法推导余额接口的站点根}"

# MAGNETO_GPT_ENDPOINT 指的是聊天补全接口（形如 https://<host>/v1/chat/completions），
# 而余额接口挂在站点根的 /user/balance 上，故只取 scheme+host。
BASE="$(printf '%s' "$MAGNETO_GPT_ENDPOINT" | sed -E 's#^(https?://[^/]+).*#\1#')"
case "$BASE" in
  http://*|https://*) ;;
  *) echo "ERROR: MAGNETO_GPT_ENDPOINT 不是 http(s) URL，无法推导余额接口: $MAGNETO_GPT_ENDPOINT" >&2
     exit 1 ;;
esac

BODY="$(curl -sS --max-time "${MAGNETO_BALANCE_TIMEOUT:-20}" \
  -H "Authorization: Bearer $MAGNETO_GPT_TOKEN" "$BASE/user/balance" 2>/dev/null)" || exit 1
[ -n "$BODY" ] || exit 1

printf '%s' "$BODY" | python3 -c '
import json, re, sys

try:
    infos = json.load(sys.stdin).get("balance_infos") or []
except Exception:
    sys.exit(1)
cny = [i for i in infos if i.get("currency") == "CNY"] or infos
if not cny:
    sys.exit(1)
value = str(cny[0].get("total_balance", "")).strip()
# 与 batch_runner 的 check_budget 用同一条正则：两边口径不一致就会出现
# "这里认为可用、那里认为不可解析"的缝隙，而缝隙的表现是闸门静默失效。
if not re.fullmatch(r"[0-9]+(\.[0-9]+)?", value):
    sys.exit(1)
print(value)
' || exit 1
