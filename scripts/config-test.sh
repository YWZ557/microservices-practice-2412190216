#!/usr/bin/env bash
# 验证日志级别动态刷新：不重启服务、不重新打包
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${ENV_FILE:-$SCRIPT_DIR/../services/.env}"

read_env() {
  [ -f "$ENV_FILE" ] || return 1
  sed -n "s/^$1=//p" "$ENV_FILE" | tail -n 1
}

BASE="${BASE:-http://127.0.0.1:8081}"
NACOS="${NACOS:-http://127.0.0.1:8848}"
CONSOLE="${CONSOLE:-http://127.0.0.1:18080}"
GROUP="${GROUP:-dev}"
DATA_ID="${DATA_ID:-common-logging.yaml}"
NAMESPACE="${NAMESPACE:-public}"
LOGGER="${LOGGER:-com.zjgsu.zyw.mapper}"
CHANGED="${CHANGED:-INFO}"
NACOS_USER="${NACOS_USER:-$(read_env NACOS_USERNAME)}"
NACOS_USER="${NACOS_USER:-nacos}"
NACOS_PASS="${NACOS_PASS:-$(read_env NACOS_PASSWORD)}"

if [ -z "$NACOS_PASS" ]; then
  echo "未找到 Nacos 密码：请设置 NACOS_PASS，或在 $ENV_FILE 中配置 NACOS_PASSWORD"
  exit 1
fi

PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); echo "  [PASS] $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  [FAIL] $1"; }

login() {
  TOKEN=$(curl -s --max-time 5 -X POST "$NACOS/nacos/v1/auth/login" \
    -d "username=$NACOS_USER&password=$NACOS_PASS" \
    | sed -n 's/.*"accessToken":"\([^"]*\)".*/\1/p')
  if [ -z "$TOKEN" ]; then
    echo "Nacos 登录失败，请检查 $NACOS"
    exit 1
  fi
}

publish_level() {
  local level="$1" content code body
  content=$(printf 'logging:\n  level:\n    root: INFO\n    com.zjgsu.zyw.mapper: %s\n    com.zjgsu.zyw.service: INFO\n    com.zjgsu.zyw.controller: INFO\n' "$level")
  body=$(mktemp)
  code=$(curl -s --max-time 5 -o "$body" -w '%{http_code}' \
    -X POST "$CONSOLE/v3/console/cs/config" \
    --data-urlencode "dataId=$DATA_ID" \
    --data-urlencode "groupName=$GROUP" \
    --data-urlencode "namespaceId=$NAMESPACE" \
    --data-urlencode "type=yaml" \
    --data-urlencode "content=$content" \
    --data-urlencode "accessToken=$TOKEN")
  if [ "$code" != "200" ]; then
    echo "  [WARN] Nacos 发布失败 HTTP=$code $(cat "$body" 2>/dev/null)"
  fi
  rm -f "$body"
}

check_nacos_level() {
  local expect="$1" body
  body=$(curl -s --max-time 5 \
    "$CONSOLE/v3/console/cs/config?dataId=$DATA_ID&groupName=$GROUP&namespaceId=$NAMESPACE&accessToken=$TOKEN")
  if echo "$body" | grep -q "com.zjgsu.zyw.mapper: $expect"; then
    pass "Nacos 已保存 mapper=$expect"
  else
    fail "Nacos 未保存 mapper=$expect，检查控制台端口与 Group"
  fi
}

current_level() {
  curl -s --max-time 3 "$BASE/actuator/loggers/$LOGGER" \
    | sed -n 's/.*"configuredLevel":"\([A-Z]*\)".*/\1/p'
}

wait_for() {
  local expect="$1" i value
  for i in $(seq 1 20); do
    value=$(current_level)
    [ "$value" = "$expect" ] && return 0
    sleep 1
  done
  return 1
}

restore() {
  if [ -n "${TOKEN:-}" ] && [ -n "${RESTORE_LEVEL:-}" ]; then
    publish_level "$RESTORE_LEVEL" > /dev/null 2>&1 || true
  fi
}
trap restore EXIT

echo "BASE=$BASE  GROUP=$GROUP  DATA_ID=$DATA_ID  LOGGER=$LOGGER"
login

echo "==> 0. 读取当前日志级别"
BEFORE=$(current_level)
if [ -n "$BEFORE" ]; then
  pass "当前 configuredLevel=$BEFORE"
  RESTORE_LEVEL="$BEFORE"
else
  fail "未读到日志级别，请确认服务已启动且暴露了 loggers 端点"
  echo "PASS=$PASS FAIL=$FAIL"
  exit 1
fi

echo "==> 1. Nacos 改为 $CHANGED（不重启服务）"
publish_level "$CHANGED"
check_nacos_level "$CHANGED"
if wait_for "$CHANGED"; then
  pass "配置已生效：configuredLevel=$CHANGED"
else
  fail "等待生效超时，当前值 $(current_level)"
  echo "  提示：Nacos 已保存但服务未变化，通常是服务读取的 Group 与 GROUP=$GROUP 不一致；"
  echo "        查看启动日志 [Nacos Config] Load config[... group=xxx]，或改用 GROUP=DEFAULT_GROUP 重跑。"
fi

echo "==> 2. 恢复为 $RESTORE_LEVEL"
publish_level "$RESTORE_LEVEL"
if wait_for "$RESTORE_LEVEL"; then
  pass "配置已恢复：configuredLevel=$RESTORE_LEVEL"
else
  fail "恢复失败，当前值 $(current_level)"
fi

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
