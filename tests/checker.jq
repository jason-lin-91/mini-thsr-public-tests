# ==============================================================================
# checker.jq — 檢查程式（規格書要求的「另外寫一段程式」）
#
# 輸入參數：
#   $mode  : validate | justify | inventory | freecount | free
#   $Rraw  : API 回應原文（字串，可能不是合法 JSON）
#   $P     : 這次操作的參數 {user,train,date,from,to,n,pref,adj,a,b,cars,dep,arr,order}
#            adj=true 代表請求帶 adjacent=true（要求連號）
#            a、b 為乘車區間的「站序」較小值與較大值（南下、北上都適用）
#   $L     : 已賣座位紀錄（帳本），由 --slurpfile 傳入，因此實際內容在 $L[0]
#   $code  : justify 模式下，伺服器回傳的 error.code
#
# 輸出：每行一個錯誤訊息；沒有輸出代表檢查通過。
# freecount 模式輸出空位數，free 模式輸出空位清單。
# ==============================================================================

def letters: ["A","B","C","D","E"];

# 一列車所有座位，順序即規格要求的排序（車廂、排、字母）
def all_seats($cars):
  [range(1; $cars + 1) as $c | range(1; 5) as $r | letters[] as $l | "\($c)-\($r)\($l)"];

# 區間重疊：同車次同日期、有效訂單，且 a < b' 且 a' < b（相接不算重疊）
def occupied($L; $P):
  [ $L[] | select(.status == "confirmed" and .train == $P.train and .date == $P.date
                  and .a < $P.b and $P.a < .b) | .seats[] ];

def free_seats($L; $P): all_seats($P.cars) - occupied($L; $P);

def pref_letters($p):
  if $p == "window" then ["A","E"] elif $p == "aisle" then ["C","D"] else letters end;

def seat_re: "^[0-9]+-[1-4][A-E]$";

def split_seat: capture("^(?<c>[0-9]+)-(?<r>[0-9]+)(?<l>[A-E])$");

# 連號：同車廂、同排、字母連續（走道不算間隔，C、D 視為相鄰）
# 只有請求帶 adjacent=true 時才要求連號（依助教前端範本：多張票可選擇是否連號）
def adjacent($ids):
  # 先把每個綁定都放在最前面，避免 `A and B as $x | ...` 在不同 jq 版本解讀不同
  ($ids | map(split_seat)) as $s
  | ([$s[].l as $x | letters | index($x)] | sort) as $ix
  | ($s | length) == ($ids | length)
    and ([$s[].c] | unique | length) == 1
    and ([$s[].r] | unique | length) == 1
    and ($ix | unique | length) == ($ix | length)
    and ($ix[-1] - $ix[0]) == (($ix | length) - 1);

# 所有可能的 n 連號組合
def groups($cars; $n):
  [range(1; $cars + 1) as $c | range(1; 5) as $r | range(0; 6 - $n) as $s
   | [letters[$s:$s + $n][] | "\($c)-\($r)\(.)"]];

def has_group($free; $cars; $n): any(groups($cars; $n)[]; (. - $free) | length == 0);

# ---------- 訂票成功時：檢查回應是否合法 ----------
def validate($R; $L; $P):
  if ($R | type) != "object" then ["回應不是 JSON 物件"]
  else
    ([$R.seats[]? | .seat_id?] ) as $ids
    | ([$ids[] | select(type == "string")]) as $sids
    | [
        (if (($R.booking_id // "") | tostring) == "" then "缺少 booking_id" else empty end),
        (if $R.status != "confirmed" then "status 應為 confirmed，實際為 \($R.status)" else empty end),
        (if $R.user_id != $P.user then "user_id 應為 \($P.user)，實際為 \($R.user_id)" else empty end),
        (if (($R.train_no // "") | tostring) != $P.train then "train_no 應為 \($P.train)，實際為 \($R.train_no)" else empty end),
        (if $R.date != $P.date then "date 應為 \($P.date)，實際為 \($R.date)" else empty end),
        (if $R.from_station_id != $P.from then "from_station_id 不符" else empty end),
        (if $R.to_station_id != $P.to then "to_station_id 不符" else empty end),
        (if $R.departure_time != $P.dep then "departure_time 應為 \($P.dep)，實際為 \($R.departure_time)" else empty end),
        (if $R.arrival_time != $P.arr then "arrival_time 應為 \($P.arr)，實際為 \($R.arrival_time)" else empty end),
        (if $R.seat_count != $P.n then "seat_count 應為 \($P.n)，實際為 \($R.seat_count)" else empty end),
        (if ($R.seats | type) != "array" or ($R.seats | length) != $P.n
           then "seats 應有 \($P.n) 個，實際為 \($R.seats | if type == "array" then length else type end)" else empty end),
        ($R.seats[]? | select((.seat_id | type) != "string" or ((.seat_id // "") | test(seat_re) | not))
           | "座位編號格式錯誤：\(.seat_id)"),
        ($R.seats[]? | select((.seat_id | type) == "string" and ("\(.car_no)-\(.row_no)\(.seat_letter)" != .seat_id))
           | "car_no/row_no/seat_letter 與 seat_id 不一致：\(.seat_id)"),
        ($sids[] | select(test(seat_re)) | select((split("-")[0] | tonumber) as $c | $c < 1 or $c > $P.cars)
           | "車廂超出範圍（本車次只有 \($P.cars) 節）：\(.)"),
        (if ($ids | unique | length) != ($ids | length) then "同一訂單內座位重複" else empty end),
        (($sids - ($sids - occupied($L; $P))) | select(length > 0)
           | "與其他有效訂單的乘車區間重疊（超賣）：\(join(","))"),
        (if $P.pref != null then
           ($sids[] | select((.[-1:]) as $l | ($l | IN(pref_letters($P.pref)[])) | not)
            | "不符合偏好 \($P.pref)：\(.)")
         else empty end),
        (if $P.pref != null and ($R | has("preference_met")) and $R.preference_met != true
           then "preference_met 應為 true" else empty end),
        (if ($P.adj // false) and (adjacent($sids) | not) then "要求連號（adjacent=true）卻未配給連號座位：\($sids | join(","))" else empty end),
        (if ($P.adj // false) and ($R | has("adjacent_met")) and $R.adjacent_met != true
           then "要求連號時 adjacent_met 應為 true" else empty end),
        (if any($L[]; .id == (($R.booking_id // "") | tostring)) then "booking_id 與既有訂單重複" else empty end)
      ]
  end;

# ---------- 訂票失敗（409）時：依帳本判斷這個失敗是否合理 ----------
def justify($code; $L; $P):
  free_seats($L; $P) as $f | ($f | length) as $nf
  | if $code == "NO_SEAT" then
      (if $nf < $P.n then [] else ["回傳 NO_SEAT，但該區間仍有 \($nf) 席空位（需要 \($P.n) 席）"] end)
    elif $code == "NO_ADJACENT_SEATS" then
      (if ($P.adj // false) | not then ["未要求連號（adjacent 不是 true），不應回傳 NO_ADJACENT_SEATS"]
       elif $P.n < 2 then ["單張票不應回傳 NO_ADJACENT_SEATS"]
       elif $nf < $P.n then ["空位只有 \($nf) 席、不足 \($P.n) 席，應回傳 NO_SEAT"]
       elif has_group($f; $P.cars; $P.n) then ["仍有 \($P.n) 連號空位，卻回傳 NO_ADJACENT_SEATS"]
       else [] end)
    elif $code == "NO_PREFERENCE" then
      (if $P.pref == null then ["未指定偏好卻回傳 NO_PREFERENCE"]
       elif $nf < $P.n then ["空位總數不足應先回傳 NO_SEAT（規格：座位條件依序判斷）"]
       elif ([$f[] | select(.[-1:] | IN(pref_letters($P.pref)[]))] | length) > 0
         then ["仍有符合 \($P.pref) 的空位，卻回傳 NO_PREFERENCE"]
       else [] end)
    else ["409 的 error.code 無法辨識：\($code)"] end;

# ---------- 查座位時：回應是否與帳本推得的空位一致 ----------
def inventory($R; $L; $P):
  free_seats($L; $P) as $f
  | if ($R | type) != "object" then ["GET /seats 回應不是 JSON 物件"]
    elif ($R.seats | type) != "array" then ["GET /seats 缺少 seats 陣列"]
    else
      [$R.seats[] | .seat_id?] as $got
      | [
          (if $R.available_seat_count != ($f | length)
             then "available_seat_count 應為 \($f | length)，實際為 \($R.available_seat_count)" else empty end),
          (if ($got | sort) != ($f | sort)
             then "可用座位清單不符；多出：[\(($got - $f) | join(","))] 缺少：[\(($f - $got) | join(","))]" else empty end),
          ($R.seats[] | select("\(.car_no)-\(.row_no)\(.seat_letter)" != .seat_id)
             | "car_no/row_no/seat_letter 與 seat_id 不一致：\(.seat_id)"),
          (if ($P.order // false) and ($got | sort) == ($f | sort) and $got != $f
             then "座位未依 車廂、排、字母 排序" else empty end)
        ]
    end;

($Rraw | try fromjson catch "__INVALID_JSON__") as $R
| $L[0] as $LG
| if $mode == "validate" then
    (if $R == "__INVALID_JSON__" then ["回應不是合法 JSON"] else validate($R; $LG; $P) end) | .[]
  elif $mode == "justify" then justify($code; $LG; $P) | .[]
  elif $mode == "inventory" then
    (if $R == "__INVALID_JSON__" then ["GET /seats 回應不是合法 JSON"] else inventory($R; $LG; $P) end) | .[]
  elif $mode == "freecount" then free_seats($LG; $P) | length
  elif $mode == "free" then free_seats($LG; $P) | join(" ")
  else "checker.jq：未知模式 \($mode)" end
