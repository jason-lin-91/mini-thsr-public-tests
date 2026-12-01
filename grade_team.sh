#!/usr/bin/env bash
# ==============================================================================
# grade_team.sh — 與助教評分相同的流程，可用來自我檢查（需 docker）
#   用法：bash grade_team.sh <DB_Final_GroupXX.zip> [public]
#   1. 解壓到 work/<組名>/
#   2. 把 fixtures/<suite>/ 的三份 CSV 放進該組的 data/
#   3. docker compose up（該組系統，需開在 8000 port）
#   4. 重新 build 並啟動評分容器（每次都用最新版考題），docker exec 跑 test.sh
#   5. 成績存到 results/<組名>_<suite>.txt，詳細紀錄存到 results/<組名>_<suite>_logs/
#   6. docker compose down -v，並清掉評分容器內的暫存
# ==============================================================================
ZIP="$1"; SUITE="${2:-public}"
[ -f "$ZIP" ] || { echo "用法：bash grade_team.sh <zip> [public]"; exit 1; }
if ! docker info >/dev/null 2>&1; then
  echo "無法連線到 Docker：$(docker info 2>&1 | grep -m1 -iE 'permission|cannot|error')"
  echo "→ 權限不足請改用 sudo bash grade_team.sh ...，或執行 sudo usermod -aG docker \$USER 後重開 WSL"
  echo "→ 用 Docker Desktop 的話，請確認已啟動且 Settings → Resources → WSL integration 已勾選此發行版"
  exit 1
fi
KIT="$(cd "$(dirname "$0")" && pwd)"
TEAM="$(basename "$ZIP" .zip)"
WORK="$KIT/work/$TEAM"; RES="$KIT/results"; mkdir -p "$RES"
GRADER=thsr-grader; IMAGE=thsr-grader:latest
PROJ="thsr_$(echo "$TEAM" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9_')"

echo "== [1] 解壓 $ZIP"
rm -rf "$WORK"; mkdir -p "$WORK"; unzip -q "$ZIP" -d "$WORK"
COMPOSE=$(find "$WORK" -maxdepth 3 \( -name docker-compose.yml -o -name docker-compose.yaml -o -name compose.yml -o -name compose.yaml \) | head -1)
[ -n "$COMPOSE" ] || { echo "找不到 docker-compose.yml → 無法啟動"; echo "無法啟動（無 compose 檔）" > "$RES/${TEAM}_$SUITE.txt"; exit 1; }
APP="$(dirname "$COMPOSE")"

# 範本的 compose 需要 .env；學生繳交時通常不會附（被 .gitignore 排除），就用 .env.example
if [ ! -f "$APP/.env" ] && [ -f "$APP/.env.example" ]; then
  cp "$APP/.env.example" "$APP/.env"; echo "（找不到 .env，已從 .env.example 複製）"
fi

echo "== [2] 放入測試 CSV（$SUITE）→ $APP/data/"
mkdir -p "$APP/data"; cp "$KIT/fixtures/$SUITE/"*.csv "$APP/data/"

echo "== [3] 啟動受測系統"
# 8000 port 已經有東西在回應（例如忘了關的 mock、上一組沒關乾淨），就不要繼續，避免測到錯的系統
if [ "$(curl -s -m 3 -o /dev/null -w '%{http_code}' http://localhost:8000/stations 2>/dev/null)" != "000" ]; then
  echo "8000 port 已經被占用（可能是還開著的 mock 或上一組的系統），請先關掉："
  echo "  pkill -f mock_server.py        # 關 mock"
  echo "  docker ps                      # 查看是否有上一組的容器還在跑"
  exit 1
fi
( cd "$APP" && docker compose -p "$PROJ" down -v >/dev/null 2>&1; docker compose -p "$PROJ" up -d --build )

echo "== [4] 評分容器"
# 每次都重新 build（有快取，沒改東西只要幾秒），並用最新版開一個新的評分容器，確保考題一定是最新的
docker build -q -t "$IMAGE" "$KIT" >/dev/null || { echo "評分容器 build 失敗"; exit 1; }
docker rm -f "$GRADER" >/dev/null 2>&1
docker run -d --name "$GRADER" --add-host=host.docker.internal:host-gateway "$IMAGE" >/dev/null
docker exec "$GRADER" bash tests/test.sh http://host.docker.internal:8000 --suite "$SUITE" --wait 180 | tee "$RES/${TEAM}_$SUITE.txt"
rm -rf "$RES/${TEAM}_${SUITE}_logs"; docker cp "$GRADER:/app/tests/tmp/$SUITE" "$RES/${TEAM}_${SUITE}_logs" >/dev/null 2>&1

echo "== [5] 關閉受測系統並清理"
( cd "$APP" && docker compose -p "$PROJ" down -v )
docker exec "$GRADER" sh -c 'rm -rf /app/tests/tmp/*'
echo "完成：$RES/${TEAM}_$SUITE.txt"
