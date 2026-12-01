#!/usr/bin/env bash
# ==============================================================================
# Mini THSR 期末專題自動化評分腳本
#
# 用法：
#   bash tests/test.sh [BASE_URL] [--suite public] [--only 題號,題號] [--wait 秒數]
#   預設 BASE_URL = http://host.docker.internal:8000，預設 suite = public
#
# 規範：不使用 set -e（一題失敗不會中斷）；結果寫在 tests/tmp/<suite>/
# 注意：每次執行前，受測系統必須是剛匯入 CSV 的乾淨狀態（docker compose down -v 後重啟）
# ==============================================================================

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$TESTS_DIR/.." && pwd)"

BASE_URL="http://host.docker.internal:8000"
SUITE="public"; ONLY=""; WAIT_SECS="${WAIT_SECS:-120}"; CASE_TIMEOUT="${CASE_TIMEOUT:-300}"
while [ $# -gt 0 ]; do
  case "$1" in
    --suite) SUITE="$2"; shift 2 ;;
    --only)  ONLY="$2"; shift 2 ;;
    --wait)  WAIT_SECS="$2"; shift 2 ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) BASE_URL="${1%/}"; shift ;;
  esac
done

for bin in curl jq; do command -v $bin >/dev/null || { echo "缺少 $bin，請先安裝"; exit 2; }; done

source "$TESTS_DIR/lib.sh"
case "$SUITE" in
  public) source "$TESTS_DIR/cases_public.sh" ;;
  *) echo "未知的 suite：$SUITE"; exit 2 ;;
esac
FIXTURE_DIR="${FIXTURE_DIR:-$ROOT_DIR/fixtures/$SUITE}"
load_fixture "$FIXTURE_DIR"

RUN_DIR="tests/tmp/$SUITE"          # 相對路徑（相對於執行時的目錄）
rm -rf "$RUN_DIR"; mkdir -p "$RUN_DIR"

echo "=================================================="
echo "Mini THSR 自動評測  suite=$SUITE  target=$BASE_URL"
echo "=================================================="

# ---------- 等待服務就緒 ----------
printf '等待服務啟動（最多 %s 秒）' "$WAIT_SECS"
READY=0; START=$(date +%s)
while [ $(( $(date +%s) - START )) -lt "$WAIT_SECS" ]; do
  if [ "$(curl -s -m 3 -o /dev/null -w '%{http_code}' "$BASE_URL/stations" 2>/dev/null)" = 200 ]; then READY=1; break; fi
  printf '.'; sleep 2
done
echo
if [ $READY -ne 1 ]; then
  echo "無法啟動：$WAIT_SECS 秒內 $BASE_URL/stations 沒有回應 200"
  echo "總分 0/${#CASES[@]}"
  echo "無法啟動" > "$RUN_DIR/summary.txt"
  exit 1
fi

# ---------- 執行 ----------
declare -A SCORE TOTAL
TOTAL_SCORE=0; MAX_SCORE=0
: > "$RUN_DIR/results.tsv"

run_case() { # cat id desc fn
  local cat=$1 id=$2 desc=$3 fn=$4 rc
  CASE_DIR="$RUN_DIR/$id"; LEDGER="$CASE_DIR/ledger.json"
  mkdir -p "$CASE_DIR/bg"; echo '[]' > "$LEDGER"; : > "$CASE_DIR/http.log"
  : > "$CASE_DIR/reason"   # 就算上次的紀錄沒刪掉，也不會把舊的失敗原因算進來
  ( "$fn" ) > "$CASE_DIR/stdout.log" 2>&1 &
  local pid=$!
  ( for (( t=0; t<CASE_TIMEOUT; t++ )); do sleep 1; kill -0 $pid 2>/dev/null || exit 0; done
    kill -TERM $pid 2>/dev/null && echo "逾時（超過 ${CASE_TIMEOUT} 秒）" >> "$CASE_DIR/reason" ) 2>/dev/null &
  local wd=$!
  wait $pid; rc=$?
  kill $wd 2>/dev/null; wait $wd 2>/dev/null
  # 只以 reason 檔判定：fail() 或逾時都會寫入；函式最後一行的回傳值不影響結果
  if [ -s "$CASE_DIR/reason" ]; then rc=1; else rc=0; fi
  TOTAL[$cat]=$(( ${TOTAL[$cat]:-0} + 1 )); MAX_SCORE=$((MAX_SCORE + 1))
  if [ $rc -eq 0 ]; then
    SCORE[$cat]=$(( ${SCORE[$cat]:-0} + 1 )); TOTAL_SCORE=$((TOTAL_SCORE + 1))
    printf '  [PASS] %-6s %s\n' "$id" "$desc"
    printf '%s\t%s\tPASS\t\n' "$cat" "$id" >> "$RUN_DIR/results.tsv"
  else
    local r; r=$(head -c 400 "$CASE_DIR/reason" 2>/dev/null | head -n 3 | tr '\n' ' ')
    printf '  [FAIL] %-6s %s\n         └ %s\n' "$id" "$desc" "${r:-（無訊息，見 $CASE_DIR/http.log）}"
    printf '%s\t%s\tFAIL\t%s\n' "$cat" "$id" "$r" >> "$RUN_DIR/results.tsv"
  fi
}

for entry in "${CASES[@]}"; do
  IFS='|' read -r cat id desc fn <<<"$entry"
  if [ -n "$ONLY" ] && [[ ",$ONLY," != *",$id,"* ]]; then continue; fi
  run_case "$cat" "$id" "$desc" "$fn"
done

# ---------- 成績 ----------
label() { case "$1" in BT) echo "B總和";; AT) echo "A總和";; *) echo "$1";; esac; }
line() { local out="" c; for c in "$@"; do [ -n "${TOTAL[$c]}" ] && out+="$(label "$c") ${SCORE[$c]:-0}/${TOTAL[$c]}   "; done; echo "$out"; }
{
  echo "=================================================="
  echo "評分結果（suite=$SUITE）"
  echo "=================================================="
  [ ${#CAT_ORDER_B[@]} -gt 0 ] && line "${CAT_ORDER_B[@]}"
  [ ${#CAT_ORDER_A[@]} -gt 0 ] && line "${CAT_ORDER_A[@]}"
  echo "--------------------------------------------------"
  echo "總分 $TOTAL_SCORE/$MAX_SCORE"
  echo "詳細紀錄：$RUN_DIR/<題號>/http.log"
} | tee "$RUN_DIR/summary.txt"
exit 0
