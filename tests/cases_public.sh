#!/usr/bin/env bash
# ==============================================================================
# cases_public.sh — 公開測資（B1~B6、A1~A4 各 1 題），搭配 fixtures/public（即規格書範例 CSV）
# 日期、車次都與隱藏測資不同。學生可用同一套框架自我檢查：
#   bash tests/test.sh http://localhost:8000 --suite public
# ==============================================================================

CASES=(
  "B1|P-B1|車站列表與順序|p_b1"
  "B2|P-B2|車次查詢：平日／假日、排序、剩餘座位|p_b2"
  "B3|P-B3|座位查詢：完整清單與排序|p_b3"
  "B4|P-B4|建立訂位：單張訂票與併發搶最後一席|p_b4"
  "B5|P-B5|訂單查詢：全部、單筆、別人的訂單|p_b5"
  "B6|P-B6|取消訂單：座位釋出與重複取消|p_b6"
  "A1|P-A1|多張票：正確配位，剩 2 席訂 3 張整筆失敗|p_a1"
  "A2|P-A2|多張票併發：剩 4 席兩筆各 3 張同時搶|p_a2"
  "A3|P-A3|座位偏好：靠窗配滿回 NO_PREFERENCE、參數錯誤|p_a3"
  "A4|P-A4|連號：配給連號、找不到連號、單張帶 adjacent|p_a4"
)
CAT_ORDER_B=(B1 B2 B3 B4 B5 B6)
CAT_ORDER_A=(A1 A2 A3 A4)

p_b1() {
  req GET /stations
  expect_status 200 "" "GET /stations"
  local got exp
  got=$(jq -r '[.[] | "\(.station_id):\(.name)"] | join(",")' <<<"$HTTP_BODY" 2>/dev/null)
  exp=$(for s in "${STATIONS[@]}"; do printf '%s:%s,' "$s" "${SNAME[$s]}"; done); exp=${exp%,}
  [ "$got" = "$exp" ] || fail "車站列表應為 $exp，實際 $got"
}
p_b2() {
  check_schedules 2027-01-18 TPE TXG      # 週一
  check_schedules 2027-01-23 TPE TXG      # 週六：0603 不行駛
  check_schedules 2027-01-18 TXG TPE      # 北上
}
p_b3() {
  check_seats 0601 2027-01-19 TPE TXG true
  req GET "/seats?train_no=0603&date=2027-01-23&from_station_id=TPE&to_station_id=ZUY"
  expect_status 404 NOT_FOUND "車次當天不行駛"
}
p_b4() {
  local D=2027-01-20 i ok=0
  for (( i=0; i<19; i++ )); do book_ok "$(user_at $i)" 0603 $D TPE ZUY 1; done
  check_seats 0603 $D TPE ZUY            # 只剩 1 席
  bg_begin
  bg_req r1 POST /bookings "$(booking_body U001 0603 $D TPE ZUY 1)"
  bg_req r2 POST /bookings "$(booking_body U002 0603 $D TPE ZUY 1)"
  bg_go
  for i in 1 2; do
    bg_load r$i
    if NO_JUSTIFY=1 absorb_booking "U00$i" 0603 $D TPE ZUY 1; then ok=$((ok+1))
    else [ "$HTTP_CODE" = 409 ] && [ "$ERR" = NO_SEAT ] || fail "失敗者應回 409 NO_SEAT，實際 $HTTP_CODE $ERR"; fi
  done
  [ $ok -eq 1 ] || fail "最後一席應恰好 1 人成功，實際 $ok"
  check_seats 0603 $D TPE ZUY
}
p_b5() {
  local D=2027-01-21 b
  book_ok U003 0601 $D TPE TXG 1; b=$BID
  book_ok U003 0602 $D ZUY TPE 1
  check_user_bookings U003
  req GET "/bookings?user_id=U003&booking_id=$b"
  [ "$(jq -r 'length' <<<"$HTTP_BODY" 2>/dev/null)" = 1 ] || fail "依訂單編號應查到 1 筆"
  req GET "/bookings?user_id=U004&booking_id=$b"
  [ "$(jq -c . <<<"$HTTP_BODY" 2>/dev/null)" = "[]" ] || fail "查詢別人的訂單應回空列表"
}
p_b6() {
  local D=2027-01-22 b
  book_ok U004 0601 $D TPE ZUY 1; b=$BID
  cancel_ok "$b" U004
  check_seats 0601 $D TPE ZUY
  req POST "/bookings/$b/cancel" "$(cancel_body U004)"
  expect_status 409 ALREADY_CANCELLED "重複取消"
  check_user_bookings U004
}

# ------------------------------------------------------------------ A
p_a1() {
  local D=2027-01-25 i                     # 週一
  book_ok U001 0601 $D TPE TXG 3           # 3 張，不要求連號
  expect_met null null "多張票、未要求連號"
  book_ok U002 0601 $D BAQ ZUY 5           # 5 張（上限）
  check_seats 0601 $D TPE ZUY
  for (( i=0; i<18; i++ )); do book_ok "$(user_at $i)" 0603 $D TPE ZUY 1; done   # 0603 只剩 2 席
  book_err NO_SEAT U003 0603 $D TPE ZUY 3  # 不足 3 席 → 整筆失敗
  check_seats 0603 $D TPE ZUY              # 仍剩 2 席，沒有被部分占用
}
p_a2() {
  local D=2027-01-26 ok=0 i                # 週二
  fill_segment 0603 $D TPE ZUY
  free_specific 0603 $D 1-1A 1-1B 1-1C 1-3E    # 剩 4 席
  bg_begin
  bg_req x1 POST /bookings "$(booking_body U001 0603 $D TPE ZUY 3)"
  bg_req x2 POST /bookings "$(booking_body U002 0603 $D TPE ZUY 3)"
  bg_go
  for i in 1 2; do
    bg_load x$i
    if NO_JUSTIFY=1 absorb_booking "U00$i" 0603 $D TPE ZUY 3; then ok=$((ok+1))
    else [ "$HTTP_CODE" = 409 ] && [ "$ERR" = NO_SEAT ] || fail "失敗者此時只剩 1 席，應回 409 NO_SEAT，實際 $HTTP_CODE $ERR"; fi
  done
  [ $ok -eq 1 ] || fail "應恰好 1 筆成功，實際 $ok 筆"
  check_seats 0603 $D TPE ZUY              # 只剩 1 席，失敗者沒有殘留占位
}
p_a3() {
  local D=2027-01-27 i                     # 週三
  for (( i=0; i<8; i++ )); do book_ok "$(user_at $i)" 0603 $D TYN TNN 1 window; done   # 1 節車廂靠窗共 8 席
  book_err NO_PREFERENCE U001 0603 $D TYN TNN 1 window
  book_ok U002 0603 $D TYN TNN 1 aisle
  req POST /bookings "$(booking_body U003 0603 $D TYN TNN 2 window)"
  expect_status 422 INVALID_PARAMETER "多張票帶 preference"
  check_seats 0603 $D TYN TNN
}
p_a4() {
  local D=2027-01-28 s                     # 週四
  book_ok U001 0601 $D TPE ZUY 5 adj       # 5 連號
  expect_met null true "多張票、adjacent=true"
  book_ok U002 0601 $D TPE TXG 2 adj
  fill_segment 0603 $D TPE ZUY
  free_specific 0603 $D 1-1E 1-2C 1-2D 1-4A    # 剩 4 席，唯一的連號是跨走道的 1-2C、1-2D
  book_err NO_ADJACENT_SEATS U003 0603 $D TPE ZUY 3 adj
  book_ok U004 0603 $D TPE ZUY 2 adj
  s=$(jq -r 'sort | join(",")' <<<"$BSEATS")
  [ "$s" = "1-2C,1-2D" ] || fail "唯一的連號是 1-2C,1-2D，實際配到 $s"
  req POST /bookings "$(booking_body U001 0603 $D TPE ZUY 1 adj)"
  expect_status 422 INVALID_PARAMETER "單張票帶 adjacent=true"
  check_seats 0603 $D TPE ZUY
}
