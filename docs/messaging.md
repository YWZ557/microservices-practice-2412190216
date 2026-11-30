# 异步消息设计：借阅成功提醒

## 场景选择

图书系统里"借阅成功 → 生成提醒"是典型的旁路逻辑：

- 借阅接口的核心不变量是"图书可借、读者未冻结、未超借阅上限、记录落库"，提醒不属于它的一部分；
- 提醒需要读者姓名、书名、应还日期，跨 `library-user`、`library-book` 两个库拼装，放进借阅事务会拉长事务、扩大失败面；
- 提醒允许延迟、允许重试、允许事后补发，用户感知的是"稍后收到"，而不是"借阅失败"。

因此把它从 `library-borrow` 的同步链路中摘出，改为事件驱动。

## 事件名称

`BorrowCreatedEvent`，事件类型字段 `type` = `BorrowCreated`。

触发时机：`library-borrow` 的借阅记录事务**提交成功后**发布，不在事务内发送。

## 生产者服务

| 项 | 内容 |
| --- | --- |
| 服务 | `library-borrow`（8083） |
| 发布位置 | `BorrowServiceImpl.CreateRecord` 事务提交后的回调（`afterCommit`） |
| 消息内容 | 借阅记录快照 + 读者/图书名称 |
| 发送失败 | 只记日志，不回滚借阅事务；由后续补偿任务重发 |
| 日志 | 必须打印 `eventId` 与 `borrowRecordId`，便于对账 |

## 消费者服务

| 项 | 内容 |
| --- | --- |
| 服务 | `library-notification`（8084，本章新增） |
| 监听队列 | `library.notification.borrow.queue` |
| 处理顺序 | 校验并去重 `eventId` → 写通知表 → ACK |
| 幂等 | 通知表 `event_id` 唯一索引；消费记录与通知写入同一本地事务 |
| 失败处理 | 重试 3 次仍失败 → 进死信队列，人工介入，不无限重投 |

## Exchange、Queue、Routing Key

| 组件 | 名称 | 说明 |
| --- | --- | --- |
| Exchange | `library.borrow.exchange` | direct，durable |
| Routing Key | `borrow.created` | 借阅创建事件 |
| Queue | `library.notification.borrow.queue` | durable，绑定上述 key |
| Dead Letter Exchange | `library.dlx.exchange` | direct |
| Dead Letter Routing Key | `borrow.created.dlq` | 死信路由 |
| Dead Letter Queue | `library.notification.borrow.dlq` | 存放多次重试仍失败的消息 |

选择 `direct` 的理由：当前只有一种事件，精确路由已经够用；将来新增"积分服务"想听同一事件，只需把新队列绑定到同一个 routing key，**生产者代码不需要改**。

拓扑关系：

```text
library-borrow
    │  publish  routing key = borrow.created
    ▼
library.borrow.exchange  (direct)
    │
    ▼
library.notification.borrow.queue ──consume──> library-notification
    │
    └─ 重试耗尽 / 拒绝 ──> library.dlx.exchange ──> library.notification.borrow.dlq
```

## 消息 JSON 示例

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

字段说明：

| 字段 | 作用 |
| --- | --- |
| `eventId` | 消费者幂等键，同时用于日志串联和人工对账 |
| `type` | 事件类型，为后续 `BorrowOverdue`、`BorrowReturned` 预留 |
| `occurredAt` | 业务发生时间（不是发送时间），判断乱序和补发时使用 |
| `borrowRecordId` | 借阅记录主键，对应 `borrow_record.id` |
| `readerId` / `bookId` | 业务关联键，和现有实体字段一致 |
| `readerName` / `bookName` | 事件发生时的快照，避免消费者回调 `library-user`、`library-book`；后续改名不影响历史通知 |
| `borrowDate` / `dueDate` | 提醒正文需要，和 `BorrowRecord` 实体一致 |
| `status` | 固定 `BORROWED`，与 `BorrowStatusConstant` 取值一致 |

## 可靠性边界

1. **事务提交与发送不是原子操作**：提交成功、发送失败会丢提醒。本章不解决，后续用本地消息表（Outbox）补，做法是把"待发消息"和借阅记录写进同一个本地事务。
2. **投递语义是至少一次**：网络抖动、ACK 丢失、消费后宕机都会导致重复投递，消费者必须靠 `eventId` 幂等。
3. **队列清空不等于业务成功**：验证时要同时看通知表内容和消费者日志，不能只看 Ready 归零。
4. **逾期提醒是另一个事件**：现有 `CheckTimeOut` 定时任务每天 0 点扫描并更新 `OVERDUE`，可以在同一位置发布 `BorrowOverdueEvent`，复用同一个 exchange，routing key 用 `borrow.overdue`。

## 与现有工程的衔接点

- `library-borrow` 需要引入 `spring-boot-starter-amqp`，并声明 exchange / queue / 绑定 / DLX；
- 新增 `library-notification` 服务（8084），独立库 `library_notification`；
- 网关增加路由：`/api/notifications/**` → `lb://library-notification`；
- `compose.yaml` 增加 `rabbitmq` 服务（`rabbitmq:4.3.6-management`，5672 / 15672），并给 `library-borrow`、`library-notification` 注入连接参数；
- 当前 `services` 下没有任何 AMQP 依赖与 RabbitMQ 服务，上述均为新增。
