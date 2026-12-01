#!/usr/bin/env bash
# ==============================================================================
# lib.sh — 測試框架共用函式
#   1. 載入測試用 CSV（知道每班車有幾節車廂、停哪些站、哪幾天行駛）
#   2. HTTP 呼叫（含併發用的背景呼叫與同步起跑）
#   3. 帳本（已賣座位紀錄）：每次訂票成功就記下座位，取消就標記 cancelled
#   4. 呼叫 checker.jq 檢查每一個回應
#
# 每一題在獨立的子 shell 內執行；呼叫 fail 會讓該題立即判定失敗，
# 不會影響其他題（也因此整支腳本不使用 set -e）。
# ==============================================================================

CHECKER="$TESTS_DIR/checker.jq"
CURL_TIMEOUT="${CURL_TIMEOUT:-15}"

declare -A SEQ SNAME CARS TDIR TDAYS STIME
STATIONS=(); TRAINS=(); USERS=()

strip_csv() { sed '1s/^\xEF\xBB\xBF//' "$1" | tr -d '\r'; }

load_fixture() {
  local dir="$1" sid name seq kind a b c d u
  STATIONS=(); TRAINS=(); USERS=()
  while IFS=$'\t' read -r sid name seq; do
    STATIONS+=("$sid"); SEQ[$sid]=$seq; SNAME[$sid]=$name
  done < <(strip_csv "$dir/stations.csv" | awk -F, 'NR>1 && $1!="" {print $1"\t"$2"\t"$3}' | sort -t$'\t' -k3,3n)

  while IFS=$'\t' read -r kind a b c d; do
    if [ "$kind" = T ]; then
      TRAINS+=("$a"); TDIR[$a]=$b; TDAYS[$a]=$c; CARS[$a]=$d
    else
      STIME[$a,$b]=$c
    fi
  done < <(strip_csv "$dir/timetable.csv" | awk -F, '
      NR==1 { for (i = 5; i <= NF; i++) col[i] = $i; next }
      $1 != "" { print "T\t"$1"\t"$2"\t"$3"\t"$4
                 for (i = 5; i <= NF; i++) if ($i != "") print "S\t"$1"\t"col[i]"\t"$i }')

  while IFS= read -r u; do USERS+=("$u"); done < <(strip_csv "$dir/users.csv" | awk -F, 'NR>1 && $1!="" {print $1}')
}

# ---------- 小工具 ----------
fail() {
  echo "$*" >> "$CASE_DIR/reason"
  echo "[FAIL] $*" >> "$CASE_DIR/http.log"
  exit 1
}
note() { echo "# $*" >> "$CASE_DIR/http.log"; }
trunc() { local s="$1"; [ ${#s} -gt 300 ] && s="${s:0:300}..."; printf '%s' "$s"; }
user_at() { echo "${USERS[$(( $1 % ${#USERS[@]} ))]}"; }      # 依序輪流使用使用者
day() { date -d "$1" +%u; }                                   # 1=週一 ... 7=週日
runs_on() { [[ "${TDAYS[$1]}" == *"$(day "$2")"* ]]; }

# 依行駛方向列出停靠站
stops_of() {
  local tr=$1 s out=() i
  for s in "${STATIONS[@]}"; do [ -n "${STIME[$tr,$s]}" ] && out+=("$s"); done
  if [ "${TDIR[$tr]}" = N ]; then
    for (( i=${#out[@]}-1; i>=0; i-- )); do printf '%s ' "${out[$i]}"; done
  else
    printf '%s ' "${out[@]}"
  fi
}

# 該車次是否依序停靠 from、to
serves() {
  local tr=$1 f=$2 t=$3
  [ -n "${STIME[$tr,$f]}" ] && [ -n "${STIME[$tr,$t]}" ] || return 1
  if [ "${TDIR[$tr]}" = N ]; then [ "${SEQ[$f]}" -gt "${SEQ[$t]}" ]; else [ "${SEQ[$f]}" -lt "${SEQ[$t]}" ]; fi
}

# 檢查程式需要的參數物件
# 第 7 個參數（選填）：window / aisle 代表座位偏好；adj 代表要求連號（adjacent=true）；留空代表都不要求
mkP() { # user train date from to n [pref|adj] [order]
  local a=${SEQ[$4]} b=${SEQ[$5]} t
  [ "$a" -gt "$b" ] && { t=$a; a=$b; b=$t; }
  jq -nc --arg user "$1" --arg train "$2" --arg date "$3" --arg from "$4" --arg to "$5" \
    --argjson n "$6" --arg pref "${7:-}" --argjson a "$a" --argjson b "$b" \
    --argjson cars "${CARS[$2]}" --arg dep "${STIME[$2,$4]}" --arg arr "${STIME[$2,$5]}" \
    --argjson order "${8:-false}" \
    '{user:$user,train:$train,date:$date,from:$from,to:$to,n:$n,
      pref:(if $pref=="" or $pref=="adj" then null else $pref end),adj:($pref=="adj"),
      a:$a,b:$b,cars:$cars,dep:$dep,arr:$arr,order:$order}'
}

check() { # mode response P [code]
  jq -rn --arg mode "$1" --arg Rraw "$2" --argjson P "$3" --arg code "${4:-}" \
     --slurpfile L "$LEDGER" -f "$CHECKER" 2>&1
}

free_count() { check freecount "" "$(mkP U000 "$1" "$2" "$3" "$4" 1)"; }
free_list()  { check free "" "$(mkP U000 "$1" "$2" "$3" "$4" 1)"; }

# ---------- HTTP ----------
# req METHOD PATH [BODY] → 設定 HTTP_CODE、HTTP_BODY
req() {
  local m=$1 p=$2 d=$3 out
  if [ -n "$d" ]; then
    out=$(curl -s -m "$CURL_TIMEOUT" -w $'\n%{http_code}' -X "$m" -H 'Content-Type: application/json' --data-binary "$d" "$BASE_URL$p" 2>/dev/null)
  else
    out=$(curl -s -m "$CURL_TIMEOUT" -w $'\n%{http_code}' -X "$m" "$BASE_URL$p" 2>/dev/null)
  fi
  HTTP_CODE=${out##*$'\n'}
  HTTP_BODY=${out%$'\n'*}
  [ "$HTTP_BODY" = "$out" ] && HTTP_BODY=""
  printf '> %s %s %s\n< %s %s\n' "$m" "$p" "$d" "$HTTP_CODE" "$(trunc "$HTTP_BODY")" >> "$CASE_DIR/http.log"
}
is_2xx() { [ "$HTTP_CODE" = 200 ] || [ "$HTTP_CODE" = 201 ]; }
err_code() { jq -r '.error.code // empty' <<<"$HTTP_BODY" 2>/dev/null; }

expect_status() { # 預期狀態碼 [預期 error.code] 說明
  local want=$1 code=$2 msg=$3
  [ "$HTTP_CODE" = "$want" ] || fail "$msg：預期 HTTP $want，實際 $HTTP_CODE $(trunc "$HTTP_BODY")"
  if [ -n "$code" ]; then
    local got; got=$(err_code)
    [ "$got" = "$code" ] || fail "$msg：預期 error.code=$code，實際 '$got'"
  fi
}

expect_empty_list() { # path 說明：預期 200 與空列表
  req GET "$1"
  expect_status 200 "" "$2（GET $1）"
  [ "$(jq -c . <<<"$HTTP_BODY" 2>/dev/null)" = "[]" ] || fail "$2（GET $1）應回傳空列表，實際 $(trunc "$HTTP_BODY")"
}

# ---------- 併發：所有背景請求先就位，再同時起跑 ----------
bg_begin() { BG_ROUND=$(( ${BG_ROUND:-0} + 1 )); BG_GO="$CASE_DIR/bg/go.$$.$BG_ROUND.$RANDOM"; }
bg_req() { # tag METHOD PATH [BODY]
  local tag=$1; shift
  ( while [ ! -e "$BG_GO" ]; do sleep 0.005; done
    req "$@"
    printf '%s' "$HTTP_CODE" > "$CASE_DIR/bg/$tag.code"
    printf '%s' "$HTTP_BODY" > "$CASE_DIR/bg/$tag.body" ) &
}
bg_go() { sleep 0.3; touch "$BG_GO"; wait; }
bg_load() { HTTP_CODE=$(cat "$CASE_DIR/bg/$1.code" 2>/dev/null); HTTP_BODY=$(cat "$CASE_DIR/bg/$1.body" 2>/dev/null); }

booking_body() { # user train date from to n [pref|adj]
  # 與助教前端範本相同：一律帶 adjacent 布林值；adj 時為 true、preference 為 null
  jq -nc --arg u "$1" --arg t "$2" --arg d "$3" --arg f "$4" --arg to "$5" --argjson n "$6" --arg p "${7:-}" \
    '{user_id:$u,train_no:$t,date:$d,from_station_id:$f,to_station_id:$to,seat_count:$n,
      preference:(if $p=="" or $p=="adj" then null else $p end),adjacent:($p=="adj")}'
}

# ---------- 帳本 ----------
ledger_add() { # id user P seats_json
  jq --arg id "$1" --arg user "$2" --argjson P "$3" --argjson s "$4" \
    '. + [{id:$id,user:$user,train:$P.train,date:$P.date,from:$P.from,to:$P.to,a:$P.a,b:$P.b,n:$P.n,pref:$P.pref,adj:$P.adj,seats:$s,status:"confirmed"}]' \
    "$LEDGER" > "$LEDGER.tmp" && mv "$LEDGER.tmp" "$LEDGER"
}
ledger_cancel() { jq --arg id "$1" 'map(if .id == $id then .status = "cancelled" else . end)' "$LEDGER" > "$LEDGER.tmp" && mv "$LEDGER.tmp" "$LEDGER"; }
ledger_get() { jq -c --arg id "$1" 'first(.[] | select(.id == $id)) // empty' "$LEDGER"; }
ledger_field() { jq -r --arg id "$1" --arg f "$2" 'first(.[] | select(.id == $id)) | .[$f] // empty' "$LEDGER"; }
ledger_confirmed_ids() { jq -r --arg t "$1" --arg d "$2" '.[] | select(.status=="confirmed" and .train==$t and .date==$d) | .id' "$LEDGER"; }
bid_of_seat() { # train date seat → 持有該座位的有效訂單
  jq -r --arg t "$1" --arg d "$2" --arg s "$3" \
    'first(.[] | select(.status=="confirmed" and .train==$t and .date==$d and (.seats | index($s)))) | .id // empty' "$LEDGER"
}

# ---------- 訂票 ----------
# absorb_booking：根據目前的 HTTP_CODE/HTTP_BODY 檢查並更新帳本
#   成功 → 用 checker 檢查回應、寫入帳本，return 0（BID、BSEATS 為結果）
#   409  → 用帳本判斷這個失敗是否合理（NO_JUSTIFY=1 時略過），return 1（ERR 為錯誤碼）
#   其他 → fail
absorb_booking() {
  local P errs
  P=$(mkP "$@"); BID=""; BSEATS=""; ERR=""
  if is_2xx; then
    errs=$(check validate "$HTTP_BODY" "$P")
    [ -n "$errs" ] && fail "訂票回應不合法（$*）：$errs"
    BID=$(jq -r '.booking_id | tostring' <<<"$HTTP_BODY")
    BSEATS=$(jq -c '[.seats[].seat_id]' <<<"$HTTP_BODY")
    ledger_add "$BID" "$1" "$P" "$BSEATS"
    return 0
  fi
  ERR=$(err_code)
  if [ "$HTTP_CODE" = 409 ]; then
    if [ "${NO_JUSTIFY:-0}" != 1 ]; then
      errs=$(check justify "" "$P" "$ERR")
      [ -n "$errs" ] && fail "訂票失敗的理由不成立（$*）：$errs"
    fi
    return 1
  fi
  fail "訂票回傳非預期狀態 $HTTP_CODE（$*）：$(trunc "$HTTP_BODY")"
}

do_book() { req POST /bookings "$(booking_body "$@")"; absorb_booking "$@"; }
book_ok() { do_book "$@" || fail "預期訂票成功，實際 $HTTP_CODE $ERR（$*）"; }
book_err() { # 預期錯誤碼 user train date from to n [pref]
  local want=$1; shift
  do_book "$@" && fail "預期失敗 $want，卻訂票成功（$*）座位 $BSEATS"
  [ "$ERR" = "$want" ] || fail "預期 409 $want，實際 409 $ERR（$*）"
}
try_book() { do_book "$@"; return 0; }   # 成功或合理的失敗都可以

# 把一段區間全部賣光（每次 1 張），回傳時帳本記錄每一席由哪張訂單持有
fill_segment() { # train date from to [users_offset]
  local n i
  n=$(free_count "$1" "$2" "$3" "$4")
  for (( i=0; i<n; i++ )); do book_ok "$(user_at $(( i + ${5:-0} )))" "$1" "$2" "$3" "$4" 1; done
}
# 取消持有指定座位的訂單，讓那些座位空出來
free_specific() { # train date seat...
  local tr=$1 d=$2 s bid; shift 2
  for s in "$@"; do
    bid=$(bid_of_seat "$tr" "$d" "$s")
    [ -n "$bid" ] || fail "測試準備錯誤：帳本裡找不到持有 $s 的訂單"
    cancel_ok "$bid" "$(ledger_field "$bid" user)"
  done
}

# 檢查剛才訂票回應的 preference_met、adjacent_met（規格：未指定為 null，指定且成功為 true）
expect_met() { # 預期 preference_met 預期 adjacent_met 說明
  local got; got=$(jq -r '"\(.preference_met) \(.adjacent_met)"' <<<"$HTTP_BODY" 2>/dev/null)
  [ "$got" = "$1 $2" ] || fail "$3：preference_met、adjacent_met 應為 $1、$2，實際 $got"
}

# ---------- 取消 ----------
cancel_body() { jq -nc --arg u "$1" '{user_id:$u}'; }
absorb_cancel() { # bid user
  ERR=""
  if [ "$HTTP_CODE" = 200 ]; then
    local L e; L=$(ledger_get "$1")
    [ -n "$L" ] || fail "測試內部錯誤：帳本沒有訂單 $1"
    e=$(jq -r --argjson L "$L" '
      [ (if .status != "cancelled" then "status 應為 cancelled，實際 \(.status)" else empty end),
        (if ((.booking_id // "") | tostring) != $L.id then "booking_id 不符" else empty end),
        (if ([.seats[]?.seat_id] | sort) != ($L.seats | sort) then "取消後應保留原分配座位供查詢" else empty end)
      ] | .[]' <<<"$HTTP_BODY" 2>&1)
    [ -n "$e" ] && fail "取消回應不合法（$1）：$e"
    ledger_cancel "$1"
    return 0
  fi
  ERR=$(err_code)
  return 1
}
cancel_ok() {
  req POST "/bookings/$1/cancel" "$(cancel_body "$2")"
  absorb_cancel "$1" "$2" || fail "預期取消 $1 成功，實際 $HTTP_CODE $ERR"
}

# ---------- 查詢檢查 ----------
check_seats() { # train date from to [order]
  req GET "/seats?train_no=$1&date=$2&from_station_id=$3&to_station_id=$4"
  [ "$HTTP_CODE" = 200 ] || fail "GET /seats $1 $2 $3→$4 回傳 $HTTP_CODE"
  local errs; errs=$(check inventory "$HTTP_BODY" "$(mkP U000 "$1" "$2" "$3" "$4" 1 "" "${5:-false}")")
  [ -n "$errs" ] && fail "座位查詢與已賣座位紀錄不一致（$1 $2 $3→$4）：$errs"
}

check_remain() { # train date from to ：/schedules 的 remain_seats
  req GET "/schedules?date=$2&from_station_id=$3&to_station_id=$4"
  [ "$HTTP_CODE" = 200 ] || fail "GET /schedules $2 $3→$4 回傳 $HTTP_CODE"
  local got exp
  got=$(jq -r --arg t "$1" 'first(.[]? | select((.train_no|tostring) == $t)) | .remain_seats // "缺少"' <<<"$HTTP_BODY" 2>/dev/null)
  exp=$(free_count "$1" "$2" "$3" "$4")
  [ -n "$got" ] || fail "GET /schedules $2 $3→$4 沒有列出車次 $1（沒座位也要顯示）"
  [ "$got" = "$exp" ] || fail "車次 $1 $3→$4 remain_seats 應為 $exp，實際 $got"
}

# 一個車次所有起訖組合都查一次座位，與帳本比對
check_all_segments() { # train date
  local st=($(stops_of "$1")) i j
  for (( i=0; i<${#st[@]}; i++ )); do
    for (( j=i+1; j<${#st[@]}; j++ )); do check_seats "$1" "$2" "${st[$i]}" "${st[$j]}"; done
  done
}

# 用 CSV 推算 /schedules 應回傳的車次（依起站出發時間、再依車次排序）
expected_schedules() { # date from to [time_from] [time_to]
  local d=$1 f=$2 t=$3 tf=${4:-00:00} tt=${5:-99:99} tr dep
  for tr in "${TRAINS[@]}"; do
    runs_on "$tr" "$d" || continue
    serves "$tr" "$f" "$t" || continue
    dep=${STIME[$tr,$f]}
    [[ "$dep" < "$tf" ]] && continue
    [[ "$dep" > "$tt" ]] && continue
    printf '%s\t%s\t%s\n' "$dep" "$tr" "${STIME[$tr,$t]}"
  done | sort -t$'\t' -k1,1 -k2,2 | jq -Rsc 'split("\n") | map(select(length > 0) | split("\t") | {train_no: .[1], departure_time: .[0], arrival_time: .[2]})'
}

check_schedules() { # date from to [time_from] [time_to]
  local q="/schedules?date=$1&from_station_id=$2&to_station_id=$3"
  [ -n "$4" ] && q+="&departure_time_from=$4"
  [ -n "$5" ] && q+="&departure_time_to=$5"
  req GET "$q"
  [ "$HTTP_CODE" = 200 ] || fail "GET $q 回傳 $HTTP_CODE"
  local exp got
  exp=$(expected_schedules "$@")
  got=$(jq -c '[.[] | {train_no: (.train_no|tostring), departure_time, arrival_time}]' <<<"$HTTP_BODY" 2>/dev/null)
  [ "$got" = "$exp" ] || fail "GET $q 結果不符；預期 $exp，實際 ${got:-$(trunc "$HTTP_BODY")}"
  # 日期欄位與剩餘座位
  local bad; bad=$(jq -r --arg d "$1" '.[] | select(.date != $d or (.remain_seats | type) != "number") | .train_no' <<<"$HTTP_BODY")
  [ -z "$bad" ] || fail "GET $q 車次 $bad 的 date 或 remain_seats 欄位錯誤"
  local tr
  for tr in $(jq -r '.[].train_no' <<<"$exp"); do
    local g e
    g=$(jq -r --arg t "$tr" 'first(.[] | select((.train_no|tostring)==$t)) | .remain_seats' <<<"$HTTP_BODY")
    e=$(free_count "$tr" "$1" "$2" "$3")
    [ "$g" = "$e" ] || fail "GET $q 車次 $tr remain_seats 應為 $e，實際 $g"
  done
}

# GET /bookings 與帳本比對：該使用者在帳本中的每張訂單都要出現，且狀態、座位一致
check_user_bookings() { # user
  req GET "/bookings?user_id=$1"
  [ "$HTTP_CODE" = 200 ] || fail "GET /bookings?user_id=$1 回傳 $HTTP_CODE"
  local e
  e=$(jq -r --arg u "$1" --slurpfile L "$LEDGER" '
    . as $R
    | if type != "array" then "回應不是列表" else
      ( (.[] | select(.user_id != $u) | "出現別人的訂單 \(.booking_id)（\(.user_id)）"),
        ($L[0][] | select(.user == $u) as $x
          | [$R[] | select((.booking_id|tostring) == $x.id)] as $m
          | if ($m | length) != 1 then "訂單 \($x.id) 應出現 1 次，實際 \($m | length) 次"
            else $m[0] as $r
              | (if $r.status != $x.status then "訂單 \($x.id) status 應為 \($x.status)，實際 \($r.status)" else empty end),
                (if ([$r.seats[]?.seat_id] | sort) != ($x.seats | sort) then "訂單 \($x.id) 座位與訂票時不同" else empty end),
                (if ($r.train_no|tostring) != $x.train or $r.date != $x.date or $r.from_station_id != $x.from or $r.to_station_id != $x.to
                   then "訂單 \($x.id) 車次/日期/區間不符" else empty end)
            end) )
      end' <<<"$HTTP_BODY" 2>&1)
  [ -n "$e" ] && fail "GET /bookings?user_id=$1 與訂單紀錄不符：$e"
}
