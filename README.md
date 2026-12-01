# Mini THSR 公開測資

期末專題的公開測資，共 10 題（B1～B6、A1～A4 各 1 題），用來在繳交前自我檢查：

- 系統能否用 `docker compose up` 一個指令啟動，並從 `data/` 匯入 CSV。
- API 能否被測試腳本正常呼叫，回應格式是否符合規格書附錄 C。

正式評分使用的是**隱藏測資**：題數較多，車站、車次、使用者和日期都與這裡不同。公開測資全部通過**不代表**隱藏測資也會通過，請以規格書為準完成所有功能。

## 需求

- Docker（Windows 請用 Docker Desktop，並在 WSL 中執行以下指令）
- 你們的系統必須在 `http://localhost:8000` 提供 API

## 方法一：完整流程（建議，與助教評分流程相同）

把你們的專案壓縮成 `DB_Final_GroupXX.zip`（格式依規格書第七節），放在這個資料夾，然後執行：

```bash
bash grade_team.sh DB_Final_GroupXX.zip
```

腳本會依序：

1. 解壓到 `work/`。
2. 把 `fixtures/public/` 的三份 CSV 放進你們的 `data/`。
3. `docker compose up -d --build` 啟動你們的系統。
4. 建立測試容器，對 `http://host.docker.internal:8000` 執行 10 題。
5. 成績存到 `results/`，最後 `docker compose down -v` 關閉並清除資料。

這個流程跑得過，代表助教那邊也能用同樣的方式啟動你們的系統。若出現 `permission denied`，請改用 `sudo bash grade_team.sh ...`。

## 方法二：系統已經在跑，直接測

適合開發中反覆測試。先確認：

- 你們的系統使用的是 **`fixtures/public/` 的 CSV**（測試會用這份資料計算正確答案）。
- 資料庫是**剛匯入、還沒有訂單**的狀態。每次重測前先 `docker compose down -v` 再重新啟動。

```bash
docker build -t thsr-public .
docker run --rm --add-host=host.docker.internal:host-gateway thsr-public \
  bash tests/test.sh http://host.docker.internal:8000
```

只測某幾題：在最後加上 `--only P-B4,P-A2`。

如果電腦本身已經裝有 bash、curl、jq，也可以不用 Docker：

```bash
bash tests/test.sh http://localhost:8000
```

## 輸出

```
  [PASS] P-B1   車站列表與順序
  [FAIL] P-B4   建立訂位：單張訂票與併發搶最後一席
         └ 失敗者應回 409 NO_SEAT，實際 500 
...
B1 1/1   B2 1/1   B3 1/1   B4 0/1   B5 1/1   B6 1/1
A1 1/1   A2 1/1   A3 1/1   A4 1/1
總分 9/10
```

每題送出的請求與收到的回應記錄在 `tests/tmp/public/<題號>/http.log`；使用方法一時會複製到 `results/`。失敗時先看這個檔案。

## 題目

每題使用自己專屬的日期，題目之間互不影響。

| 題號 | 測試內容 |
|---|---|
| P-B1 | `GET /stations`：車站代碼、名稱與 CSV 相同，由北到南排列 |
| P-B2 | `GET /schedules`：平日車在週六不出現、北上查詢只出現北上車；班次、出發與抵達時刻、排序、`date`、`remain_seats` 都要正確 |
| P-B3 | `GET /seats`：完整座位清單與排序（車廂、排、字母）；車次當天不行駛回 404 |
| P-B4 | `POST /bookings`：先訂到只剩 1 席，再讓兩人**同時**搶最後一席，恰好 1 人成功，另一人回 409 `NO_SEAT` |
| P-B5 | `GET /bookings`：查全部訂單、依訂單編號查單筆（回傳列表）、查別人的訂單回空列表 |
| P-B6 | `POST /bookings/{id}/cancel`：取消後座位立即釋出；重複取消回 409 `ALREADY_CANCELLED` |
| P-A1 | 多張票：3 張、5 張正確配位；只剩 2 席時訂 3 張回 409 `NO_SEAT`，而且**沒有留下部分占位** |
| P-A2 | 多張票併發：剩 4 席時兩筆各 3 張**同時**送出，恰好 1 筆成功，失敗者回 409 `NO_SEAT` 且不留占位 |
| P-A3 | 座位偏好：靠窗位（A、E）配滿後回 409 `NO_PREFERENCE`；多張票帶 `preference` 回 422 |
| P-A4 | 連號：`adjacent=true` 時配同車廂、同排、連續座位（C、D 視為相鄰）；找不到連號回 409 `NO_ADJACENT_SEATS`；單張票帶 `adjacent=true` 回 422 |

## 檢查方式

- 測試腳本只透過 API 檢查，不讀你們的資料庫，因此資料表怎麼設計都可以。
- 錯誤回應只檢查 **HTTP 狀態碼**與 **`error.code`**，不檢查 `message`。
- 座位怎麼配由你們決定。腳本會記下每次配到的座位，檢查：座位存在、同一座位的有效訂單區間沒有重疊、偏好與連號符合要求、查詢到的空位與剩餘座位數和已賣出的票一致。
- 回傳 409 時，腳本也會檢查理由是否成立。例如還有空位卻回 `NO_SEAT`，會判定錯誤。

## 常見問題

- **「無法啟動」**：腳本會等待最多 180 秒，期間 `GET /stations` 一直沒有回 200。請確認 compose 能在新環境啟動，而且 CSV 匯入沒有出錯（`docker compose logs` 查看）。
- **「8000 port 已經被占用」**：先關掉正在跑的系統（`docker ps` 查看）。
- **第二次跑結果不同**：資料庫裡還有上次的訂單。每次測試前都要 `docker compose down -v` 重新啟動；方法一會自動處理。
- **`getcwd: cannot access parent directories`**：終端機目前的資料夾失效了，重新 `cd` 進這個資料夾再執行。
