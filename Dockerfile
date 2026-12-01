# Mini THSR 評分容器：只含 bash、curl、jq 與測資
FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8
RUN apt-get update && apt-get install -y --no-install-recommends bash curl jq ca-certificates \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY tests/ ./tests/
COPY fixtures/ ./fixtures/
RUN rm -rf ./tests/tmp && mkdir -p ./tests/tmp
# 預設常駐，之後用 docker exec 進來跑：
#   docker exec thsr-grader bash tests/test.sh http://host.docker.internal:8000 --suite public
CMD ["sleep", "infinity"]
