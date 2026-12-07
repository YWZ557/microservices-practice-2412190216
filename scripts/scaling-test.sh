#!/usr/bin/env bash
# ============================================================
# Week 12 · borrow-service 多实例扩容验证
#
# 所有业务请求统一走网关 BASE，不使用数据库直连，也不调用 Nacos 管理接口。
# 脚本可重复运行：每次生成带时间戳的新书和新借阅记录，不删除既有数据。
#
# 用法：cd services && bash scripts/scaling-test.sh
# 可选环境变量：BASE / ADMIN_USER / ADMIN_PASSWORD / MARKER / MAX_WAIT /
#               DISCOVERY_WAIT / RETRY_MAX / RETRY_SLEEP
# ============================================================
set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR" || exit 1

BASE="${BASE:-http://localhost:8080}"
ADMIN_USER="${ADMIN_USER:-admin}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-123456}"
SERVICE="${SERVICE:-borrow-service}"
CONTAINER_PREFIX="${CONTAINER_PREFIX:-zjgsu-library-monolith-borrow-service-}"
MARKER="${MARKER:-WEEK12-$(date +%Y%m%d-%H%M%S)}"
READER_ID="${READER_ID:-2}"
DUE_DATE="${DUE_DATE:-2026-12-31}"
MAX_WAIT="${MAX_WAIT:-120}"
DISCOVERY_WAIT="${DISCOVERY_WAIT:-25}"
RETRY_MAX="${RETRY_MAX:-10}"
RETRY_SLEEP="${RETRY_SLEEP:-3}"

export PYTHONIOENCODING=utf-8
PYTHON_BIN="${PYTHON_BIN:-python3}"
DOCKER_BIN="${DOCKER_BIN:-docker.exe}"
command -v "$DOCKER_BIN" >/dev/null 2>&1 || DOCKER_BIN="docker"

PASS=0
FAIL=0
pass() { printf '  [PASS] %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '  [FAIL] %s\n' "$1"; FAIL=$((FAIL + 1)); }
step() { printf '\n==> %s\n' "$1"; }
die() { printf '\n[ABORT] %s\n' "$1"; exit 1; }

api() {
  local method=$1 url=$2 data=${3:-} token=${4:-}
  local args=(-s -w '\n%{http_code}' -X "$method" "$url")
  [ -n "$data" ] && args+=(-H 'Content-Type: application/json' -d "$data")
  [ -n "$token" ] && args+=(-H "Authorization: $token")
  curl "${args[@]}"
}

parse() {
  HTTP_CODE="$(printf '%s' "$1" | tail -n 1 | tr -d '\r')"
  BODY="$(printf '%s' "$1" | sed '$d')"
}

json_get() {
  local body=$1 path=$2
  "$PYTHON_BIN" -c '
import json, sys
data = json.loads(sys.argv[2])
path = sys.argv[1]
for part in path.lstrip(".").split("."):
    if not part:
        continue
    if isinstance(data, list):
        data = data[int(part)]
    else:
        data = data[part]
print("" if data is None else data)
' "$path" "$body"
}

find_book_id() {
  local body=$1 title=$2
  "$PYTHON_BIN" -c '
import json, sys
data = json.loads(sys.argv[2])
title = sys.argv[1]
records = (data.get("data") or {}).get("records") or []
for r in records:
    if r.get("title") == title:
        print(r.get("id"))
        break
' "$title" "$body"
}

find_record() {
  local body=$1 marker=$2
  "$PYTHON_BIN" -c '
import json, sys
data = json.loads(sys.argv[2])
marker = sys.argv[1]
records = data.get("data") or []
for r in records:
    if marker in (r.get("bookName") or ""):
        keys = ["id", "bookId", "readerId", "dueDate", "status", "bookName"]
        print(json.dumps({k: r.get(k) for k in keys}, ensure_ascii=False, sort_keys=True))
        break
' "$marker" "$body"
}

record_field() {
  local record=$1 field=$2
  "$PYTHON_BIN" -c '
import json, sys
data = json.loads(sys.argv[2])
v = data.get(sys.argv[1])
print("" if v is None else v)
' "$field" "$record"
}

wait_healthy() {
  local want=$1 deadline=$((SECONDS + MAX_WAIT))
  while [ "$SECONDS" -lt "$deadline" ]; do
    local total healthy
    total="$("$DOCKER_BIN" ps --filter "name=${CONTAINER_PREFIX}" --format '{{.Names}}' | wc -l | tr -d ' ')"
    healthy="$("$DOCKER_BIN" ps --filter "name=${CONTAINER_PREFIX}" --filter 'health=healthy' --format '{{.Names}}' | wc -l | tr -d ' ')"
    if [ "$total" -eq "$want" ] && [ "$healthy" -eq "$want" ]; then
      return 0
    fi
    sleep 2
  done
  return 1
}

wait_running_count() {
  local want=$1 deadline=$((SECONDS + MAX_WAIT))
  while [ "$SECONDS" -lt "$deadline" ]; do
    local total
    total="$("$DOCKER_BIN" ps --filter "name=${CONTAINER_PREFIX}" --format '{{.Names}}' | wc -l | tr -d ' ')"
    [ "$total" -eq "$want" ] && return 0
    sleep 2
  done
  return 1
}

wait_container_healthy() {
  local name=$1 deadline=$((SECONDS + MAX_WAIT))
  while [ "$SECONDS" -lt "$deadline" ]; do
    local status
    status="$("$DOCKER_BIN" inspect --format '{{.State.Health.Status}}' "$name" 2>/dev/null || true)"
    [ "$status" = "healthy" ] && return 0
    sleep 2
  done
  return 1
}

scale_service() {
  local n=$1
  "$DOCKER_BIN" compose up -d --no-deps --scale "${SERVICE}=${n}" "$SERVICE" >/dev/null 2>&1 || return 1
  wait_healthy "$n"
}

read_record_once() {
  local title=$1 outvar=$2 result
  parse "$(api GET "$BASE/borrow/admin/list" "" "$TOKEN")"
  [ "$HTTP_CODE" = "200" ] || return 1
  [ "$(json_get "$BODY" .code)" = "1" ] || return 1
  result="$(find_record "$BODY" "$title")"
  [ -n "$result" ] || return 1
  printf -v "$outvar" '%s' "$result"
  return 0
}

read_record_retry() {
  local title=$1 outvar=$2 i=0
  while [ "$i" -lt "$RETRY_MAX" ]; do
    if read_record_once "$title" "$outvar"; then
      return 0
    fi
    i=$((i + 1))
    sleep "$RETRY_SLEEP"
  done
  return 1
}

assert_record() {
  local label=$1 record=$2 want_id=$3 want_book_id=$4 want_reader_id=$5 want_due=$6 want_status=$7 want_book_name=$8
  local fields=(id bookId readerId dueDate status bookName)
  local wants=("$want_id" "$want_book_id" "$want_reader_id" "$want_due" "$want_status" "$want_book_name")
  local i got
  for i in "${!fields[@]}"; do
    got="$(record_field "$record" "${fields[$i]}")"
    if [ "$got" = "${wants[$i]}" ]; then
      pass "$label ${fields[$i]}=${got}"
    else
      fail "$label ${fields[$i]} 期望=${wants[$i]} 实际=${got}"
    fi
  done
}

create_reader() {
  local name=$1 user_json
  user_json="$(READER_NAME="$name" "$PYTHON_BIN" - <<'PY'
import json, os
print(json.dumps({'name': os.environ['READER_NAME'], 'password': 'Scale123'}, ensure_ascii=False))
PY
)"
  parse "$(api POST "$BASE/user/admin/create" "$user_json" "$TOKEN")"
  [ "$HTTP_CODE" = "200" ] && [ "$(json_get "$BODY" .code)" = "1" ] || return 1

  parse "$(api GET "$BASE/user/admin/name/$name" "" "$TOKEN")"
  [ "$HTTP_CODE" = "200" ] && [ "$(json_get "$BODY" .code)" = "1" ] || return 1
  READER_ID="$(json_get "$BODY" .data.id)"
  [ -n "$READER_ID" ] || return 1
}

create_book_and_borrow() {
  local title=$1
  local book_json page_json borrow_json book_id record
  book_json="$(BOOK_TITLE="$title" "$PYTHON_BIN" - <<'PY'
import json, os
t = os.environ['BOOK_TITLE']
print(json.dumps({
    'title': t,
    'author': 'ScalingTest',
    'publisher': 'Week12',
    'category': 'EXPERIMENT',
    'isbn': 'WEEK12-' + t,
    'status': 'AVAILABLE',
    'location': 'TEMP'
}, ensure_ascii=False))
PY
)"
  parse "$(api POST "$BASE/book/admin/craete" "$book_json" "$TOKEN")"
  [ "$HTTP_CODE" = "200" ] && [ "$(json_get "$BODY" .code)" = "1" ] || return 1

  page_json="$(BOOK_TITLE="$title" "$PYTHON_BIN" - <<'PY'
import json, os
print(json.dumps({'page': 1, 'pageSize': 20, 'title': os.environ['BOOK_TITLE']}, ensure_ascii=False))
PY
)"
  parse "$(api POST "$BASE/book/admin/page" "$page_json" "$TOKEN")"
  [ "$HTTP_CODE" = "200" ] && [ "$(json_get "$BODY" .code)" = "1" ] || return 1
  book_id="$(find_book_id "$BODY" "$title")"
  [ -n "$book_id" ] || return 1
  LAST_BOOK_ID="$book_id"

  borrow_json="$(BOOK_ID="$book_id" READER_ID="$READER_ID" DUE_DATE="$DUE_DATE" "$PYTHON_BIN" - <<'PY'
import json, os
print(json.dumps({
    'bookId': int(os.environ['BOOK_ID']),
    'readerId': int(os.environ['READER_ID']),
    'dueDate': os.environ['DUE_DATE']
}, ensure_ascii=False))
PY
)"
  parse "$(api POST "$BASE/borrow/admin" "$borrow_json" "$TOKEN")"
  [ "$HTTP_CODE" = "200" ] && [ "$(json_get "$BODY" .code)" = "1" ] || return 1

  if read_record_retry "$title" record; then
    LAST_RECORD="$record"
    return 0
  fi
  return 1
}

# ------------------------------------------------------------------
step "0. 登录网关并准备实验数据"
login_json="$(ADMIN_USER="$ADMIN_USER" ADMIN_PASSWORD="$ADMIN_PASSWORD" "$PYTHON_BIN" - <<'PY'
import json, os
print(json.dumps({'username': os.environ['ADMIN_USER'], 'password': os.environ['ADMIN_PASSWORD']}))
PY
)"
parse "$(api POST "$BASE/admin/login" "$login_json")"
if [ "$HTTP_CODE" = "200" ] && [ "$(json_get "$BODY" .code)" = "1" ]; then
  TOKEN="$(json_get "$BODY" .data)"
  [ -n "$TOKEN" ] || die "登录成功但未取得 Token"
  pass "网关登录成功（Token 已隐藏）"
else
  die "网关登录失败：HTTP=$HTTP_CODE BODY=$BODY"
fi

READER_NAME="SCALE-${MARKER}"
if ! create_reader "$READER_NAME"; then
  die "创建实验读者失败"
fi
pass "实验读者 ID=${READER_ID} name=${READER_NAME}"
RECORD2_ID=""
BOOK2_ID=""
TITLE2=""

# ------------------------------------------------------------------
step "1. 单实例基线"
scale_service 1 || die "无法建立单实例基线"
ORIGINAL_NAME="${CONTAINER_PREFIX}1"
ORIGINAL_CONTAINER="$("$DOCKER_BIN" inspect --format '{{.Id}}' "$ORIGINAL_NAME" 2>/dev/null | cut -c1-12)"
[ -n "$ORIGINAL_CONTAINER" ] || die "无法取得原容器 ID"
pass "原容器=${ORIGINAL_NAME} ID=${ORIGINAL_CONTAINER}"

TITLE1="${MARKER}-A"
if ! create_book_and_borrow "$TITLE1"; then
  die "创建基线借阅记录失败"
fi
RECORD1="$LAST_RECORD"
BOOK1_ID="$LAST_BOOK_ID"
RECORD1_ID="$(record_field "$RECORD1" id)"
pass "基线记录 ID=${RECORD1_ID} bookId=${BOOK1_ID} marker=${TITLE1}"
assert_record "基线记录" "$RECORD1" "$RECORD1_ID" "$BOOK1_ID" "$READER_ID" "$DUE_DATE" "BORROWED" "$TITLE1"

# ------------------------------------------------------------------
step "2. 双实例运行：扩容、重查原记录、证明两个实例都处理请求"
scale_service 2 || die "无法扩容到两个实例"
"$DOCKER_BIN" ps --filter "name=${CONTAINER_PREFIX}" --format '{{.Names}} {{.Status}}'
printf '  等待网关发现刷新 %s 秒...\n' "$DISCOVERY_WAIT"
sleep "$DISCOVERY_WAIT"

if read_record_retry "$TITLE1" RECORD1_AFTER_SCALE; then
  assert_record "双实例重查原记录" "$RECORD1_AFTER_SCALE" "$RECORD1_ID" "$BOOK1_ID" "$READER_ID" "$DUE_DATE" "BORROWED" "$TITLE1"
else
  fail "双实例下无法读取基线记录 ${TITLE1}"
fi

SECOND_NAME="$("$DOCKER_BIN" ps --filter "name=${CONTAINER_PREFIX}" --format '{{.Names}}' | grep -v "^${ORIGINAL_NAME}$" | head -n 1)"
BOTH_OK=0
ATTEMPT=1
while [ "$ATTEMPT" -le "$RETRY_MAX" ]; do
  for _ in $(seq 1 12); do
    parse "$(api GET "$BASE/borrow/admin/test/${RECORD1_ID}" "" "$TOKEN")"
  done
  sleep 2
  C1="$("$DOCKER_BIN" logs "$ORIGINAL_NAME" 2>&1 | grep -c -E "test${RECORD1_ID}([^0-9]|$)" || true)"
  C2="$("$DOCKER_BIN" logs "$SECOND_NAME" 2>&1 | grep -c -E "test${RECORD1_ID}([^0-9]|$)" || true)"
  printf '  第 %s 次检查: %s=%s, %s=%s\n' "$ATTEMPT" "$ORIGINAL_NAME" "$C1" "$SECOND_NAME" "$C2"
  if [ "$C1" -gt 0 ] && [ "$C2" -gt 0 ]; then
    BOTH_OK=1
    break
  fi
  ATTEMPT=$((ATTEMPT + 1))
  sleep "$RETRY_SLEEP"
done
if [ "$BOTH_OK" -eq 1 ]; then
  pass "两个实例均处理了经网关转发的请求"
else
  fail "未能证明两个实例都处理请求（${ORIGINAL_NAME}=${C1}, ${SECOND_NAME}=${C2}）"
fi

# ------------------------------------------------------------------
step "3. 停止原实例：等待发现刷新后读写"
"$DOCKER_BIN" stop "$ORIGINAL_NAME" >/dev/null 2>&1 || fail "停止原容器 ${ORIGINAL_NAME} 失败"
wait_running_count 1 || fail "停止原容器后实例数未收敛为 1"
printf '  等待网关发现刷新 %s 秒...\n' "$DISCOVERY_WAIT"
sleep "$DISCOVERY_WAIT"

if read_record_retry "$TITLE1" RECORD1_AFTER_STOP; then
  assert_record "停原实例后读原记录" "$RECORD1_AFTER_STOP" "$RECORD1_ID" "$BOOK1_ID" "$READER_ID" "$DUE_DATE" "BORROWED" "$TITLE1"
else
  fail "停原实例后无法读取基线记录 ${TITLE1}"
fi

TITLE2="${MARKER}-B"
if create_book_and_borrow "$TITLE2"; then
  RECORD2="$LAST_RECORD"
  BOOK2_ID="$LAST_BOOK_ID"
  RECORD2_ID="$(record_field "$RECORD2" id)"
  pass "停原实例后新建记录 ID=${RECORD2_ID} bookId=${BOOK2_ID} marker=${TITLE2}"
  assert_record "停原实例后新记录" "$RECORD2" "$RECORD2_ID" "$BOOK2_ID" "$READER_ID" "$DUE_DATE" "BORROWED" "$TITLE2"
else
  fail "停原实例后无法新建并读回记录 ${TITLE2}"
fi

# ------------------------------------------------------------------
step "4. 恢复并缩容：恢复原实例后缩至单实例，核对两条记录"
"$DOCKER_BIN" start "$ORIGINAL_NAME" >/dev/null 2>&1 || fail "恢复原容器 ${ORIGINAL_NAME} 失败"
wait_container_healthy "$ORIGINAL_NAME" || fail "原容器恢复后未达到 healthy"
scale_service 1 || die "无法缩容到单实例"
"$DOCKER_BIN" ps --filter "name=${CONTAINER_PREFIX}" --format '{{.Names}} {{.Status}}'

if read_record_retry "$TITLE1" RECORD1_FINAL; then
  assert_record "缩容后核对记录 A" "$RECORD1_FINAL" "$RECORD1_ID" "$BOOK1_ID" "$READER_ID" "$DUE_DATE" "BORROWED" "$TITLE1"
else
  fail "缩容后无法读取记录 A ${TITLE1}"
fi
if read_record_retry "$TITLE2" RECORD2_FINAL; then
  assert_record "缩容后核对记录 B" "$RECORD2_FINAL" "$RECORD2_ID" "$BOOK2_ID" "$READER_ID" "$DUE_DATE" "BORROWED" "$TITLE2"
else
  fail "缩容后无法读取记录 B ${TITLE2}"
fi

printf '\n实验标识: %s\n记录 A: id=%s bookId=%s bookName=%s\n记录 B: id=%s bookId=%s bookName=%s\n原容器: %s ID=%s\n' \
  "$MARKER" "$RECORD1_ID" "$BOOK1_ID" "$TITLE1" "$RECORD2_ID" "$BOOK2_ID" "$TITLE2" "$ORIGINAL_NAME" "$ORIGINAL_CONTAINER"
printf '\nPASS=%s FAIL=%s\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
