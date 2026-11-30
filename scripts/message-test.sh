#!/usr/bin/env bash
# ============================================================
# 异步消息链路验证脚本
# ------------------------------------------------------------
# 覆盖：
#   1. 管理员登录获取 Token
#   2. 借阅事件队列已声明且消费者在线
#   3. 借书接口返回成功
#   4. 队列消息被消费（Ready 回落为 0）
#   5. 通知表新增一条记录，event_id 非空
#   6. 归还图书，恢复库存并提供可重复执行
#
# 用法：bash scripts/message-test.sh
# 前置：
#   - gateway 8080、borrow 8083、notification 8084 已启动
#   - RabbitMQ 容器（默认 rabbitmq）、MySQL 容器（默认 mysql）在运行
#   环境变量：BASE / ADMIN_USER / ADMIN_PASS / READER_ID /
#             RABBIT_CONTAINER / MYSQL_CONTAINER / MYSQL_ROOT_PASS
# ============================================================
set -uo pipefail

BASE="${BASE:-http://localhost:8080}"
ADMIN_USER="${ADMIN_USER:-admin}"
ADMIN_PASS="${ADMIN_PASS:-123456}"
READER_ID="${READER_ID:-2}"
RABBIT_CONTAINER="${RABBIT_CONTAINER:-rabbitmq}"
MYSQL_CONTAINER="${MYSQL_CONTAINER:-mysql}"
MYSQL_ROOT_PASS="${MYSQL_ROOT_PASS:-123}"
QUEUE="${QUEUE:-library.notification.borrow.queue}"
DLQ="${DLQ:-library.notification.borrow.dlq}"
WAIT_SECONDS="${WAIT_SECONDS:-10}"

PASS=0
FAIL=0

pass() { printf '  [PASS] %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '  [FAIL] %s\n' "$1"; FAIL=$((FAIL + 1)); }
info() { printf '  [INFO] %s\n' "$1"; }
step() { printf '\n==> %s\n' "$1"; }

# 从 JSON 中取第一层字段，兼容字符串与数字
extract() {
    printf '%s' "$1" | tr -d '\r\n' |
        sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\{0,1\}\([^\",}]*\)\"\{0,1\}.*/\1/p"
}

need() {
    command -v "$1" >/dev/null 2>&1 || {
        printf '缺少命令: %s\n' "$1"
        exit 1
    }
}
need curl
need docker

BODY_FILE="$(mktemp)"
trap 'rm -f "$BODY_FILE"' EXIT

request() {
    local method=$1 path=$2 data=${3:-} token=${4:-}
    local args=(-s -o "$BODY_FILE" -w '%{http_code}' -X "$method" "$BASE$path")
    [ -n "$data" ] && args+=(-H 'Content-Type: application/json' -d "$data")
    [ -n "$token" ] && args+=(-H "Authorization: $token")
    curl "${args[@]}"
}
BODY() { cat "$BODY_FILE" 2>/dev/null; }

# 队列指标：输出 "<ready> <consumers>"，队列不存在则输出 "- -"
queue_stat() {
    docker exec "$RABBIT_CONTAINER" rabbitmqctl list_queues name messages_ready consumers 2>/dev/null |
        awk -v q="$1" '$1 == q { print $2" "$3 }'
}

# 数据库查询（只取一个值）
sql_value() {
    docker exec "$MYSQL_CONTAINER" mysql -uroot -p"$MYSQL_ROOT_PASS" -N -e "$1" 2>/dev/null | tr -d '\r'
}

printf 'BASE=%s  READER_ID=%s\n' "$BASE" "$READER_ID"
printf 'QUEUE=%s\n' "$QUEUE"

# ------------------------------------------------------------
step "1. 管理员登录"
CODE=$(request POST /admin/login "{\"username\":\"$ADMIN_USER\",\"password\":\"$ADMIN_PASS\"}")
TOKEN=$(extract "$(BODY)" data)
if [ "$CODE" = "200" ] && [ -n "$TOKEN" ] && [ "$TOKEN" != "null" ]; then
    pass "管理员登录成功，Token 长度 ${#TOKEN}"
else
    fail "管理员登录失败：HTTP $CODE $(BODY)"
    printf '\nPASS=%d FAIL=%d\n' "$PASS" "$FAIL"
    exit 1
fi

# ------------------------------------------------------------
step "2. 检查借阅事件队列"
STAT=$(queue_stat "$QUEUE")
READY=$(printf '%s' "$STAT" | awk '{ print $1 }')
CONSUMERS=$(printf '%s' "$STAT" | awk '{ print $2 }')
if [ -z "$STAT" ]; then
    fail "队列 $QUEUE 不存在，notification-service 是否已启动？"
    printf '\nPASS=%d FAIL=%d\n' "$PASS" "$FAIL"
    exit 1
fi
if [ "${CONSUMERS:-0}" -ge 1 ]; then
    pass "队列 $QUEUE 存在，consumers=$CONSUMERS，ready=$READY"
else
    fail "队列 $QUEUE 没有消费者，请先启动 library-notification"
    printf '\nPASS=%d FAIL=%d\n' "$PASS" "$FAIL"
    exit 1
fi

DLQ_READY=$(queue_stat "$DLQ" | awk '{ print $1 }')
if [ "${DLQ_READY:-0}" = "0" ]; then
    pass "死信队列 $DLQ 为空"
else
    fail "死信队列有 $DLQ_READY 条消息，需查看消费者异常栈"
fi

# ------------------------------------------------------------
step "3. 选择可借图书并创建借阅"
BOOK_ID=$(sql_value "select id from library_book.book where status='AVAILABLE' order by id limit 1")
if [ -z "$BOOK_ID" ]; then
    fail "没有可借图书（status=AVAILABLE），请先恢复库存"
    printf '\nPASS=%d FAIL=%d\n' "$PASS" "$FAIL"
    exit 1
fi
info "使用 bookId=$BOOK_ID readerId=$READER_ID"

NOTIFY_BEFORE=$(sql_value "select count(*) from library_notification.notification")

CODE=$(request POST /borrow/admin \
    "{\"bookId\":$BOOK_ID,\"readerId\":$READER_ID,\"dueDate\":\"2026-12-30\"}" "$TOKEN")
RESULT_CODE=$(extract "$(BODY)" code)
RESULT_MSG=$(extract "$(BODY)" msg)
if [ "$CODE" = "200" ] && [ "$RESULT_CODE" = "1" ]; then
    pass "借阅创建成功：$RESULT_MSG"
else
    fail "借阅创建失败：HTTP $CODE code=$RESULT_CODE msg=$RESULT_MSG"
    printf '\nPASS=%d FAIL=%d\n' "$PASS" "$FAIL"
    exit 1
fi

# ------------------------------------------------------------
step "4. 等待异步消费（最多 ${WAIT_SECONDS}s）"
NOTIFY_AFTER=$NOTIFY_BEFORE
for _ in $(seq 1 "$WAIT_SECONDS"); do
    sleep 1
    NOTIFY_AFTER=$(sql_value "select count(*) from library_notification.notification")
    [ "${NOTIFY_AFTER:-0}" -gt "${NOTIFY_BEFORE:-0}" ] && break
done

if [ "${NOTIFY_AFTER:-0}" -gt "${NOTIFY_BEFORE:-0}" ]; then
    pass "通知表新增 $((NOTIFY_AFTER - NOTIFY_BEFORE)) 条记录（$NOTIFY_BEFORE -> $NOTIFY_AFTER）"
else
    fail "等待 ${WAIT_SECONDS}s 后通知表仍为 $NOTIFY_BEFORE 条，消息未被消费"
fi

# ------------------------------------------------------------
step "5. 核对消息与落库内容"
READY_AFTER=$(queue_stat "$QUEUE" | awk '{ print $1 }')
if [ "${READY_AFTER:-1}" = "0" ]; then
    pass "队列 Ready 回落为 0，消息已被消费"
else
    fail "队列仍有 $READY_AFTER 条未消费消息"
fi

EVENT_ID=$(sql_value "select event_id from library_notification.notification order by id desc limit 1")
if [ -n "$EVENT_ID" ] && [ "$EVENT_ID" != "NULL" ]; then
    pass "最新通知 event_id=$EVENT_ID"
else
    fail "最新通知的 event_id 为空"
fi

ROW=$(sql_value "select concat(reader_id,'|',book_id,'|',title) from library_notification.notification order by id desc limit 1")
ROW_READER=$(printf '%s' "$ROW" | cut -d'|' -f1)
ROW_BOOK=$(printf '%s' "$ROW" | cut -d'|' -f2)
if [ "$ROW_READER" = "$READER_ID" ] && [ "$ROW_BOOK" = "$BOOK_ID" ]; then
    pass "通知内容与请求一致：reader=$ROW_READER book=$ROW_BOOK"
else
    fail "通知内容不匹配：期望 reader=$READER_ID book=$BOOK_ID，实际 $ROW"
fi

# ------------------------------------------------------------
step "6. 归还图书，恢复库存"
RECORD_ID=$(sql_value "select id from library_borrow.borrow_record where book_id=$BOOK_ID and reader_id=$READER_ID and status='BORROWED' order by id desc limit 1")
if [ -n "$RECORD_ID" ]; then
    CODE=$(request GET "/borrow/admin/return/$RECORD_ID" "" "$TOKEN")
    BOOK_STATUS=$(sql_value "select status from library_book.book where id=$BOOK_ID")
    if [ "$CODE" = "200" ] && [ "$BOOK_STATUS" = "AVAILABLE" ]; then
        pass "归还记录 $RECORD_ID 成功，图书恢复 AVAILABLE"
    else
        fail "归还不完整：HTTP $CODE bookStatus=$BOOK_STATUS"
    fi
else
    info "未找到对应的 BORROWED 记录，跳过归还"
fi

printf '\nPASS=%d FAIL=%d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
