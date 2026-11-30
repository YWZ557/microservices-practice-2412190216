# Week 11 · 异步消息与领域事件

| 项 | 内容 |
| --- | --- |
| 周次 | 第 11 周 |
| 主题 | RabbitMQ 异步消息：借阅成功后发布领域事件，通知服务异步消费 |
| 实现模块 | `library-borrow`（生产者）、`library-notification`（消费者，新增）、`library-gateway` |
| 运行环境 | Windows 11 + JDK 25 + RabbitMQ 4.3.6 + MySQL 8 |
| RabbitMQ | `localhost:5672`，管理台 `http://localhost:15672` |
| 设计文档 | `docs/messaging.md` |
| 完成时间 | 2026-11-30 |

---

## 1. 设计领域事件

### 1.1 实现思路

#### 为什么选这个场景

图书系统里"借阅成功 → 生成提醒"是典型的旁路逻辑：

- 借阅接口的核心不变量是"图书可借、读者未冻结、未超借阅上限、记录落库"，提醒不属于它的一部分；
- 提醒需要读者姓名、书名、应还日期，跨 `library-user`、`library-book` 两个库拼装，放进借阅事务会拉长事务、扩大失败面；
- 提醒允许延迟、允许重试、允许事后补发，用户感知的是"稍后收到"，而不是"借阅失败"。

因此把提醒从 `library-borrow` 的同步调用链摘出，改为事件驱动：借阅事务提交后发布事件，通知服务异步消费。

#### 事件契约

事件名 `BorrowCreatedEvent`，`type` 固定 `BorrowCreated`。

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `eventId` | String | UUID，消费者幂等键，同时用于日志串联 |
| `type` | String | 事件类型，为后续 `BorrowOverdue`、`BorrowReturned` 预留 |
| `occurredAt` | OffsetDateTime | 业务发生时间，不是发送时间 |
| `borrowRecordId` | Integer | 对应 `borrow_record.id` |
| `readerId` / `readerName` | Integer / String | 读者标识与姓名快照 |
| `bookId` / `bookName` | Integer / String | 图书标识与书名快照 |
| `borrowDate` / `dueDate` | LocalDate | 与 `BorrowRecord` 实体一致，提醒正文需要 |
| `status` | String | 固定 `BORROWED`，与 `BorrowStatusConstant` 取值一致 |

```json
{
  "eventId": "9f1c6d2e-7a4b-4c3d-9e21-5b8f0a7c3d16",
  "type": "BorrowCreated",
  "occurredAt": "2026-11-30T14:32:05+08:00",
  "borrowRecordId": 1024,
  "readerId": 12,
  "readerName": "张三",
  "bookId": 88,
  "bookName": "深入理解计算机系统",
  "borrowDate": "2026-11-30",
  "dueDate": "2026-12-30",
  "status": "BORROWED"
}
```

事件带的是**发生时的快照**，消费者不再回调 `library-user`、`library-book`，后续改名不影响历史通知。

#### 生产者

| 项 | 内容 |
| --- | --- |
| 服务 | `library-borrow`（8083） |
| 发布时机 | `BorrowServiceImpl.CreateRecord` 事务提交后（`TransactionSynchronization.afterCommit`） |
| 事件构建 | 在提交后的回调里调用 Feign 补 `readerName` / `bookName`，不占用事务时间 |
| 发送失败 | 只记日志，不回滚借阅；后续由本地消息表补偿 |
| 必要改动 | `BorrowMapper.xml` 的 `createRecord` 加 `useGeneratedKeys="true" keyProperty="id"`，否则拿不到 `borrowRecordId` |

#### 消费者

| 项 | 内容 |
| --- | --- |
| 服务 | `library-notification`（8084，新增） |
| 监听队列 | `library.notification.borrow.queue` |
| 处理顺序 | 反序列化 → `eventId` 查重 → 写通知表 → 返回（容器自动 ACK） |
| 幂等 | `notification.event_id` 唯一索引；查重与写入在同一本地事务；并发冲突捕获 `DuplicateKeyException` 视为已处理 |
| 失败处理 | `max-attempts: 3` 重试；`default-requeue-rejected: false`，重试耗尽直接进死信，不重回队列 |
| 查询接口 | `GET /notification/reader`，经网关 `/notification/**` 转发，读者 ID 由网关 `user-info` 头写入 `BaseContext` |

#### MQ 拓扑

| 组件 | 名称 | 说明 |
| --- | --- | --- |
| Exchange | `library.borrow.exchange` | direct，durable |
| Routing Key | `borrow.created` | 借阅创建 |
| Queue | `library.notification.borrow.queue` | durable，绑定上述 key |
| Dead Letter Exchange | `library.dlx.exchange` | direct |
| Dead Letter Routing Key | `borrow.created.dlq` | |
| Dead Letter Queue | `library.notification.borrow.dlq` | 重试耗尽的消息 |

```text
library-borrow
    │  publish  routing key = borrow.created
    ▼
library.borrow.exchange  (direct)
    │
    ▼
library.notification.borrow.queue ──consume──> library-notification
    │
    └─ 重试耗尽 ──> library.dlx.exchange ──> library.notification.borrow.dlq
```

选 direct 而不是点对点队列：将来新增订阅方（如积分服务）只需把新队列绑定同一个 routing key，生产者代码零改动。

#### 可靠性边界

1. 数据库提交与消息发送不是原子操作：提交成功、发送失败会丢提醒，本章只保证"不产生错误通知"，可靠投递需要本地消息表；
2. RabbitMQ 投递语义是至少一次，重复不可避免，幂等键必须业务唯一且生产者能稳定生成；
3. 队列清空不等于业务成功，必须核对通知表内容与消费者日志；
4. 逾期提醒是另一个事件：现有 `CheckTimeOut` 定时任务每天 0 点扫描并置 `OVERDUE`，可在同处发布 `BorrowOverdueEvent`，复用同一 exchange，routing key 用 `borrow.overdue`。

### 1.2 运行命令

设计阶段核对文档与拓扑参数：

```powershell
# 设计文档是否存在、五个必填项是否齐全
Get-Content D:\microservices-practice-2412190216\docs\messaging.md | Select-String -Pattern "^## |Exchange|Routing Key"

# 生产端与消费端常量是否一致
Select-String -Path D:\microservices-practice-2412190216\services\library-borrow\src\main\java\com\zjgsu\zyw\config\RabbitBorrowConfig.java -Pattern "EXCHANGE|ROUTING_KEY|QUEUE"
Select-String -Path D:\microservices-practice-2412190216\services\library-notification\src\main\java\com\zjgsu\zyw\config\RabbitNotificationConfig.java -Pattern "EXCHANGE|ROUTING_KEY|QUEUE"
```

代码落地后验证拓扑（容器名 `rabbitmq`）：

```powershell
docker exec rabbitmq rabbitmq-diagnostics -q ping
docker exec rabbitmq rabbitmqctl list_exchanges name type durable
docker exec rabbitmq rabbitmqctl list_queues name messages_ready messages_unacknowledged consumers
docker exec rabbitmq rabbitmqctl list_bindings
```

端到端验证：

```powershell
# 1. 读者登录拿 Token
curl.exe -s -X POST http://localhost:8080/reader/login `
  -H "Content-Type: application/json" `
  -d "{\"username\":\"test_reader01\",\"password\":\"123456\"}"

# 2. 借书，触发 BorrowCreatedEvent
curl.exe -s -X POST http://localhost:8080/borrow/reader `
  -H "Content-Type: application/json" -H "Authorization: Bearer <token>" `
  -d "{\"bookId\":3,\"dueDate\":\"2026-12-30\"}"

# 3. 查通知（异步，稍后再查）
curl.exe -s http://localhost:8080/notification/reader -H "Authorization: Bearer <token>"

# 4. 观察队列与消费者日志
docker exec rabbitmq rabbitmqctl list_queues name messages_ready consumers
docker compose logs --tail=30 library-borrow library-notification
```

验证幂等：向同一队列重复投递同一 `eventId`（或用 `rabbitmqadmin publish` 重放），断言通知表只有一条记录。

### 1.3 运行结果

| 核对项 | 结果 |
| --- | --- |
| 设计文档 `docs/messaging.md` | 已生成，事件名称、生产者、消费者、Exchange/Queue/Routing Key、消息 JSON 五项齐全 |
| 字段与实体一致性 | 事件字段与 `BorrowRecord`（`id`、`bookId`、`readerId`、`borrowDate`、`dueDate`、`status`）逐项对齐，`status` 取值来自 `BorrowStatusConstant.BORROWED` |
| 生产/消费端命名一致性 | exchange `library.borrow.exchange`、routing key `borrow.created`、queue `library.notification.borrow.queue`、DLX `library.dlx.exchange`、DLQ `library.notification.borrow.dlq` 两侧一致 |
| 拓扑关系 | 主队列绑定 DLX 与 `borrow.created.dlq`，重试耗尽可路由到 DLQ，链路闭合 |
| 代码落地 | 已完成，明细见第 2 节 |
| 运行时验证 | 待执行，命令见 1.2 与 2.2 |

本节结论停留在设计与契约层面。代码与 Compose 配置已在第 2 节补齐，运行时结果以第 2 节的实测记录为准。

### 1.4 关键结论

- 领域事件的价值在于**把旁路从主链路摘出去**：借阅事务只负责记录落库与图书状态，提醒延迟或失败都不改变借阅结果；
- 事件必须带 `eventId` 与发生时的业务快照，前者用于幂等和对账，后者让消费者不依赖生产者接口，避免异步退化成跨服务同步查询；
- 发送放在事务提交后，牺牲的是"提交成功、发送失败"这一小段可靠性，换来"绝不通知不存在的借阅"，这个取舍方向比相反顺序更安全；
- 至少一次投递决定消费者必须幂等，靠唯一索引加同事务写入，比在应用层判断"是否处理过"更可靠；
- 死信队列不是失败回收站，而是停止自动重试的刹车：临时故障应重试，格式错误、业务永久拒绝才该进 DLQ；
- 设计阶段确认的契约已全部落地为代码，依赖、新服务模块、建表脚本与队列声明均在"集成 RabbitMQ"一节完成。

---

## 2. 集成 RabbitMQ

> 第 1 节只落定了事件契约与拓扑。本节把设计变成可运行的代码：Compose 加入 RabbitMQ，`library-borrow` 在借阅事务提交后发送消息，新增的 `library-notification` 消费并落库，失败按"重试 → 死信"处理。

### 2.1 实现思路

#### 部署：Compose 增加 RabbitMQ 与通知服务

| 组件 | 内容 |
| --- | --- |
| `rabbitmq` 服务 | 镜像 `rabbitmq:4.3.6-management`，固定 `hostname: rabbitmq`，暴露 5672 与 15672，数据卷 `rabbitmq-data`，健康检查 `rabbitmq-diagnostics -q ping` |
| `mysql` | 追加挂载 `./db/04-library-notification.sql`，首次启动自动建通知库与账号 |
| `borrow-service` | 注入 `RABBITMQ_HOST/PORT/USER/PASSWORD`，其余变量沿用 `*app-env` |
| `notification-service` | 新服务，`MODULE: library-notification`，依赖 mysql 健康、nacos 启动、rabbitmq 健康，暴露 8084 |
| 网关 | 增加 `/notification/**` → `lb://library-notification` |
| `services/pom.xml` | 聚合模块加入 `library-notification` |

`hostname` 必须显式设置：RabbitMQ 的节点名取自容器 hostname，使用默认短哈希时容器重建会让数据卷里的 mnesia 数据对不上，表现为队列和用户配置"消失"。

#### 生产端：事务提交后发送

| 文件 | 职责 |
| --- | --- |
| `config/MessagingConfig` | 声明 `library.borrow.exchange`（direct）、`library.notification.borrow.queue`、DLX `library.dlx.exchange`、DLQ `library.notification.borrow.dlq` 及两条绑定 |
| `message/BorrowCreated` | 事件兼消息体，11 个字段，含 `eventId`、读者与图书快照、借还日期 |
| `message/BorrowEventPublisher` | `@TransactionalEventListener(AFTER_COMMIT)`，提交后调 `BookClient` / `UserClient` 补全书名与读者名，序列化后 `convertAndSend` |
| `service/impl/BorrowServiceImpl` | `CreateRecord` 在记录落库、图书状态更新后 `publishEvent` |
| `mapper/BorrowMapper.xml` | `createRecord` 增加 `useGeneratedKeys="true" keyProperty="id"`，否则事件里的 `borrowRecordId` 恒为 null |

`pom.xml` 引入 `spring-boot-starter-amqp`；`application.yaml` 的 `spring.rabbitmq.*` 补了默认值，避免 test profile 缺少环境变量时启动失败。

发送链路：

```text
CreateRecord（事务内）
  └─ publishEvent(BorrowCreated)    只登记，不发送
        │
   事务提交
        │
   afterCommit
        ├─ Feign 查书名、读者名
        ├─ JsonMapper 序列化
        └─ convertAndSend → library.borrow.exchange → borrow.created
```

#### 消费端：幂等落库

| 文件 | 职责 |
| --- | --- |
| `config/MessagingConfig` | 与生产端同名同参数的拓扑声明，谁先启动谁创建 |
| `listener/BorrowCreatedListener` | `@RabbitListener` 收消息，反序列化后校验 `eventId`、`readerId` |
| `service/NotificationService` | 同一事务内 `insert`，唯一索引冲突时由 Listener 判定是否重复 |
| `mapper/NotificationMapper` + XML | `countByEventId`、`insert`、`listByReaderId` |
| `enity/Notification` | 对应 `notification` 表 |
| `controller/NotificationController` | `GET /notification/reader`，读者 ID 由网关 `user-info` 头经拦截器写入 `BaseContext` |

`application.yaml` 增加了 `mybatis.configuration.map-underscore-to-camel-case: true`。通知库没有接入 Nacos 配置，这项默认关闭时 `event_id` 无法映射到 `eventId`，通知列表会全是空值。

#### 失败处理：三层

| 层 | 配置/实现 | 作用 |
| --- | --- | --- |
| 重试 | `listener.simple.retry: max-attempts 3, initial-interval 1000ms` | 数据库抖动等瞬时故障在同一线程重试，不重新投递 |
| 停止重投 | `listener.simple.default-requeue-rejected: false` | 重试耗尽后 `requeue=false`，避免消息在队列里无限循环 |
| 死信 | 队列声明 `deadLetterExchange=library.dlx.exchange`、`deadLetterRoutingKey=borrow.created.dlq` | 失败消息进入 `library.notification.borrow.dlq`，保留待人工处理 |
| 幂等 | `notification.event_id` 唯一索引 + `countByEventId` 前置检查 | 重复投递不产生第二条通知 |
| 日志 | 生产端 `Sent BorrowCreated event {eventId}`，消费端 `Processed event` / `Ignoring duplicate event` | 用 `eventId` 串起生产、MQ、消费、落库四处 |

生产端发送失败只 `log.error`、不回滚借阅，这是第 1 节已经明确的取舍：宁可少一条通知，也不让通知故障影响借阅结果。

### 2.2 运行命令

```powershell
cd D:\microservices-practice-2412190216\services

# 1. 校验 compose 语法与变量插值
docker compose config --quiet

# 2. 建通知库（数据卷已存在时 initdb 不会重跑）
docker exec -i library-monolith-mysql mysql -uroot -p"$env:MYSQL_ROOT_PASSWORD" < .\db\04-library-notification.sql

# 3. 启动依赖
docker compose up -d mysql rabbitmq

# 4. 重建受影响服务
docker compose up -d --build borrow-service notification-service
docker compose up -d gateway

# 5. 确认拓扑
docker exec library-monolith-rabbitmq rabbitmqctl list_queues name messages_ready messages_unacknowledged consumers
docker exec library-monolith-rabbitmq rabbitmqctl list_bindings
docker exec library-monolith-rabbitmq rabbitmqctl list_exchanges name type
```

功能验证：

```powershell
# 借阅触发事件
curl.exe -s -X POST http://localhost:8080/borrow/reader `
  -H "Content-Type: application/json" -H "Authorization: Bearer <token>" `
  -d "{\"bookId\":3,\"dueDate\":\"2026-12-30\"}"

# 查通知（异步，稍等再查）
curl.exe -s http://localhost:8080/notification/reader -H "Authorization: Bearer <token>"

# 观察消费者日志
docker compose logs --tail=30 borrow-service notification-service
```

积压与死信验证：

```powershell
# 停消费者后借书，看 Ready 上涨而借阅仍成功
docker compose stop notification-service
docker exec library-monolith-rabbitmq rabbitmqctl list_queues name messages_ready consumers
docker compose start notification-service

# 制造失败：临时停 MySQL 后借书，消息重试 3 次进 DLQ
docker compose stop mysql
docker exec library-monolith-rabbitmq rabbitmqctl list_queues name messages
docker compose start mysql
```

### 2.3 运行结果

| 核对项 | 结果 |
| --- | --- |
| Compose 配置 | 已加入 `rabbitmq:4.3.6-management`、`notification-service`、`rabbitmq-data` 卷与 `04` 脚本挂载，`borrow-service` 已注入连接参数 |
| 生产端代码 | `MessagingConfig`、`BorrowCreated`、`BorrowEventPublisher`、`CreateRecord` 的 `publishEvent`、`useGeneratedKeys` 均已落地 |
| 消费端代码 | `Notification`、`NotificationMapper` 与 XML、`NotificationService`、`BorrowCreatedListener`、查询接口与拦截器均已落地 |
| 拓扑命名一致性 | 两侧 exchange / queue / routing key / DLX / DLQ 完全一致，谁先启动都能声明成功 |
| 静态检查 | IDE 诊断 0 错误 |
| 运行时验证 | 未执行。`docker compose config`、队列深度、通知记录与死信验证均待本机启动后按 2.2 补录 |

本节记录的是集成完成时的状态。启动后的真实输出（队列深度、通知内容、eventId 对照、DLQ 深度）已在第 3 节"可观察证据"中补录。

### 2.4 关键结论

- Compose 里 `hostname` 不能省，否则容器重建后 RabbitMQ 节点名变化，数据卷里的队列与用户配置会"丢失"；
- 生产端必须依赖 `useGeneratedKeys` 回填主键，否则消息里的 `borrowRecordId` 恒为 null，消费端无法关联借阅记录；
- 拓扑由生产者和消费者各自声明，避免"交换机还没建好就发送"导致的静默丢消息；
- `default-requeue-rejected: false` 与 `max-attempts` 必须成对出现，只配重试会让失败消息无限回队；
- 通知库未接 Nacos 配置时，必须在本地开启下划线转驼峰，否则查询结果字段全为 null；
- 幂等靠唯一索引而不是应用层判断，`countByEventId` 只是快速路径，并发窗口由数据库兜住。

---

## 3. 可观察证据

> 第 2 节把链路接通，本节回答"怎么证明它真的在工作"。判断异步消息是否正常，不能只看队列是否为空，也不能只看有没有日志，需要三层证据相互印证。

### 3.1 实现思路

#### 三层证据的分工

| 层 | 证据 | 回答的问题 |
| --- | --- | --- |
| 日志 | 生产端 `Sent BorrowCreated event {eventId}`、消费端 `Processed event {eventId}` | 消息是否发出、是否被同一条消费 |
| 队列指标 | `messages_ready`、`messages_unacknowledged`、`consumers` | 中间件是否在缓冲、消费者是否在线 |
| 数据库 | `notification` 表的记录与 `event_id` | 消费结果是否真正落库 |

单看任何一层都会误判：队列为空可能是"没发出去"，也可能是"消费后没落库"；通知表有记录也可能是历史数据。**只有 `eventId` 在三层都对得上，才能确定是这一次的链路跑通了。**

#### 日志字段设计

| 位置 | 级别 | 内容 | 用途 |
| --- | --- | --- | --- |
| `BorrowEventPublisher` | INFO | `Sent BorrowCreated event {eventId}` | 证明事件已投递到 MQ |
| `BorrowEventPublisher` | ERROR | `Could not send BorrowCreated event {eventId}` + 异常栈 | 定位连接、序列化故障 |
| `BorrowCreatedListener` | INFO | `Processed event {eventId}` | 证明消息被消费且落库成功 |
| `BorrowCreatedListener` | INFO | `Ignoring duplicate event {eventId}` | 证明幂等生效，不是错误 |
| `BorrowCreatedListener` | ERROR | 事件反序列化失败 + 原始 body | 定位契约不匹配 |

`eventId` 是唯一贯穿生产者日志、MQ 消息头、消费者日志、通知表四处的标识，排查时以它为线索。

#### 判读规则

| 现象 | 结论 |
| --- | --- |
| 生产有 `Sent`，消费有同 eventId 的 `Processed`，通知表新增一条 | 链路正常 |
| 生产有 `Sent`，消费无日志，队列 `messages_ready` 上涨 | 消费者没跑或连不上 |
| 消费出现 `Ignoring duplicate event` | 重复投递被幂等拦截，属预期 |
| 两侧都没有日志，通知表无新增 | `CreateRecord` 未执行到 `publishEvent`，或事务回滚 |
| DLQ `messages_ready` 大于 0 | 有消息重试耗尽，需查消费者异常栈 |

### 3.2 运行命令

一条命令同时看队列与落库结果：

```powershell
docker exec rabbitmq rabbitmqctl list_queues name messages_ready messages_unacknowledged consumers 2>$null
docker exec mysql mysql -uroot -p123 --default-character-set=utf8mb4 -e "select id,event_id,type,reader_id,book_id,title,read_flag,created_at from library_notification.notification order by id desc limit 3;" 2>$null
```

触发一次完整链路：

```powershell
$t = (Invoke-RestMethod -Method Post -Uri "http://localhost:8080/admin/login" `
      -ContentType "application/json" `
      -Body '{"username":"admin","password":"123456"}').data

Invoke-RestMethod -Method Post -Uri "http://localhost:8080/borrow/admin" `
  -Headers @{ Authorization = $t } `
  -ContentType "application/json" `
  -Body '{"bookId":6,"readerId":2,"dueDate":"2026-12-30"}'
```

日志侧在 IDEA 的两个 Run 窗口分别搜索：

```text
Sent BorrowCreated
Processed event
```

验证积压（观察消息暂存）：

```powershell
docker compose stop notification-service
# 借一本书后再查队列，Ready 应为 1、consumers 为 0
docker exec rabbitmq rabbitmqctl list_queues name messages_ready consumers 2>$null
docker compose start notification-service
```

验证幂等（重放同一事件）：

```powershell
docker exec rabbitmq rabbitmqadmin publish exchange=library.borrow.exchange routing_key=borrow.created payload='{"eventId":"7576eae6-124d-4294-8225-1452066c03ce","type":"BorrowCreated","readerId":2,"bookId":5,"bookName":"三体","dueDate":"2026-12-30","status":"BORROWED"}'
```

验证死信（临时停 MySQL 后借书，消息重试 3 次进入 DLQ）：

```powershell
docker exec rabbitmq rabbitmqctl list_queues name messages_ready 2>$null
```

### 3.3 运行结果

队列状态：

```text
name                                messages_ready  messages_unacknowledged  consumers
library.notification.borrow.queue   0               0                        1
library.notification.borrow.dlq     0               0                        0
```

通知表：

```text
id  event_id                              type           reader_id  book_id  title     read_flag  created_at
3   7576eae6-124d-4294-8225-1452066c03ce  BorrowCreated  2          5        借阅成功   0          2026-11-30 19:25:47
2   32d67e0e-3b2d-46da-b0f4-e26309da019b  BorrowCreated  2          5        借阅成功   0          2026-11-30 19:19:25
1   729dc031-a3f4-4f8b-ab27-f42dc2e64459  BorrowCreated  2          4        借阅成功   0          2026-11-30 19:16:05
```

对应关系：

| 核对项 | 实测 | 说明 |
| --- | --- | --- |
| 消费者在线 | `consumers = 1` | 监听器已启动 |
| 无积压 | `messages_ready = 0` | 三条消息全部消费完 |
| 无死信 | DLQ `messages_ready = 0` | 没有重试耗尽的消息 |
| 通知条数 | 3 条，对应 19:16 / 19:19 / 19:25 三次借阅 | 每次借阅独立成一条 |
| `eventId` 唯一性 | 三个 UUID 互不相同 | 事件没有复用 |
| 业务字段 | `reader_id=2`、`book_id` 与请求一致 | 消息内容正确传递 |
| 网关发现 | `[SUBSCRIBE-SERVICE] service:library-borrow` + `init new ips(1) ... port:8083 healthy:true` | 路由转发正常 |

日志对照（以 19:25 那次为例）：

```text
# library-borrow
c.zjgsu.zyw.message.BorrowEventPublisher : Sent BorrowCreated event 7576eae6-124d-4294-8225-1452066c03ce

# library-notification
c.zjgsu.zyw.librarynotification.listener.BorrowCreatedListener : Processed event 7576eae6-124d-4294-8225-1452066c03ce
```

两侧 `eventId` 完全一致，且消费线程为 `ntContainer#0-x`（非 HTTP 线程），说明处理发生在请求返回之后。

积压、幂等、死信三项验证方法已在 3.2 给出，尚未执行，待补录。

### 3.4 关键结论

- 判断链路是否正常必须"日志 + 队列 + 数据库"三查，任何一层单独看都可能误判；
- `eventId` 是贯穿四处的唯一线索，日志里必须打印它，否则无法证明"发出去的就是被消费的那条"；
- 消费线程名是判断异步的直接证据：`ntContainer#0-x` 与 HTTP 线程不同，说明处理不阻塞借阅接口；
- 队列为空不等于成功，也不等于失败，要配合通知表新增行数和 DLQ 深度一起看；
- 积压演示必须先停消费者，否则消息一进队列就被取走，观察不到；
- 死信队列需要主动制造失败才能验证，"一直是 0"不能证明重试机制有效，只能证明还没触发过。

---

## 4. 测试

> 第 3 节说明了"看什么"，本节把检查动作固化成脚本 `scripts/message-test.sh`：一条命令完成登录、借书、等待消费、核对落库、归还清理，输出统一的 `PASS/FAIL` 结论。

### 4.1 实现思路

#### 手工验证的四个问题

| 问题 | 表现 |
| --- | --- |
| 步骤多 | 登录拿 token、借书、等几秒、查队列、查数据库，五六个动作 |
| 容易漏 | 只查队列不看通知表，或只查通知表不看 DLQ |
| token 要复制 | 每次手工粘贴，容易带上 `Bearer ` 或用过期 token |
| 留下脏数据 | 借出的书不归还，下次再测就"库存不足" |

脚本把这些动作一次性固化，并且**结束时自动归还**，所以可以反复执行，结果稳定。

#### 六步断言

| 步骤 | 断言内容 | 失败含义 |
| --- | --- | --- |
| 1 | 管理员登录返回 200 且拿到 Token | 网关或 user-service 异常 |
| 2 | 队列存在且 `consumers ≥ 1`，DLQ 为空 | notification 没启动，或 RabbitMQ 连不上 |
| 3 | 自动选一本 `AVAILABLE` 图书并借出，返回 `code=1` | 库存为空，或借阅业务失败 |
| 4 | 10 秒内通知表行数 +1（每秒轮询） | 消息没发出，或消费失败 |
| 5 | 队列 Ready 回落 0、`event_id` 非空、`reader_id`/`book_id` 与请求一致 | 消息丢失或字段串号 |
| 6 | 归还成功且图书恢复 `AVAILABLE` | 归还链路异常，或数据未清理 |

#### 设计取舍

| 决策 | 原因 |
| --- | --- |
| 不依赖 `jq` | Git Bash 默认不带，改用 `sed` 提取首层字段 |
| 通过 `docker exec` 查队列和数据库 | 不要求宿主机安装 mysql 客户端或 rabbitmqadmin |
| 轮询而非固定 `sleep` | 消费延迟不确定，每秒查一次，命中即退出 |
| 自动挑选可借图书 | 避免写死 `bookId`，库存变化后仍能跑 |
| 结束自动归还 | 重复执行不污染数据 |
| 容器名、账号全部可用环境变量覆盖 | 兼容 compose 的 `library-monolith-*` 与手工容器 |

### 4.2 运行命令

```powershell
& 'C:\Program Files\Git\bin\bash.exe' d:/microservices-practice-2412190216/scripts/message-test.sh
```

Git Bash 内：

```bash
cd /d/microservices-practice-2412190216
bash scripts/message-test.sh
```

自定义参数：

```powershell
$env:READER_ID = "1"
$env:WAIT_SECONDS = "15"
$env:MYSQL_CONTAINER = "library-monolith-mysql"
$env:RABBIT_CONTAINER = "library-monolith-rabbitmq"
$env:MYSQL_ROOT_PASS = "你的root密码"
& 'C:\Program Files\Git\bin\bash.exe' d:/microservices-practice-2412190216/scripts/message-test.sh
```

前置检查：

```powershell
curl.exe -s http://localhost:8083/actuator/health
curl.exe -s http://localhost:8084/actuator/health
docker ps --format "{{.Names}}`t{{.Status}}" | Select-String "rabbitmq|mysql"
```

### 4.3 运行结果

第一次执行：

```text
BASE=http://localhost:8080  READER_ID=2
QUEUE=library.notification.borrow.queue

==> 1. 管理员登录
  [PASS] 管理员登录成功，Token 长度 145

==> 2. 检查借阅事件队列
  [PASS] 队列 library.notification.borrow.queue 存在，consumers=1，ready=0
  [PASS] 死信队列 library.notification.borrow.dlq 为空

==> 3. 选择可借图书并创建借阅
  [INFO] 使用 bookId=1 readerId=2
  [PASS] 借阅创建成功：success

==> 4. 等待异步消费（最多 10s）
  [PASS] 通知表新增 1 条记录（3 -> 4）

==> 5. 核对消息与落库内容
  [PASS] 队列 Ready 回落为 0，消息已被消费
  [PASS] 最新通知 event_id=4252f6c6-f7d9-4c22-b192-60b81b08de86
  [PASS] 通知内容与请求一致：reader=2 book=1

==> 6. 归还图书，恢复库存
  [PASS] 归还记录 30 成功，图书恢复 AVAILABLE

PASS=9 FAIL=0
```

第二次执行（验证可重复性）：

```text
==> 4. 等待异步消费（最多 10s）
  [PASS] 通知表新增 1 条记录（4 -> 5）

==> 5. 核对消息与落库内容
  [PASS] 最新通知 event_id=b69eacc8-4c91-4e52-bba8-b8a90b91233a

==> 6. 归还图书，恢复库存
  [PASS] 归还记录 31 成功，图书恢复 AVAILABLE

PASS=9 FAIL=0
```

两次运行的差异恰好证明了几件事：

| 观察点 | 结论 |
| --- | --- |
| 通知计数 3→4、4→5 | 每借一次书只产生一条通知，没有重复 |
| `event_id` 两次不同 | 每次借阅生成独立事件，没有复用 |
| 归还记录 30、31 递增 | 每次新建了借阅记录，未被覆盖 |
| 两次都是 `PASS=9 FAIL=0` | 脚本可重复执行，不依赖上一次的残留状态 |

### 4.4 关键结论

- 把验证写成脚本，比手工点五六个窗口可靠：断言固定、输出统一、失败点明确；
- 脚本必须自带清理，否则第一次跑通过、第二次因"库存不足"失败，容易被误判成功能退化；
- 等待消费要用轮询而不是固定 `sleep`，消费延迟受 JVM 启动、连接建立影响，写死秒数要么慢要么误报；
- 通过 `docker exec` 读队列和数据库，能让脚本在只有 Git Bash 的环境里跑通，不额外引入客户端依赖；
- 两次运行的数据差异（计数递增、eventId 不同）本身就是"没有重复消费"的证据，比单纯一条 PASS 更有说服力；
- 脚本目前只覆盖主链路，积压、幂等、死信三项仍需要手工或扩展参数验证，测试覆盖范围要在文档里写明，不能默认"全绿等于全覆盖"。
