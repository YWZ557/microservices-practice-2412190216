# Week 12 · 业务实例扩容与网关高可用验证

| 项 | 内容 |
| --- | --- |
| 周次 | 第 12 周 |
| 主题 | 将个人图书项目的借阅服务从 1 实例扩容到 2 实例，验证网关转发、共享数据与实例故障后的可用性 |
| 个人项目 | `d:/microservices-practice-2412190216/services`（图书管理系统，非课堂 Course 工程） |
| 扩容对象 | `library-borrow`（borrow-service，借阅服务） |
| 完成时间 | 2026-12-07 |

---

## 1. 扩容方案

### 1.1 扩容对象：service 职责、数据库与读写接口

选择 `library-borrow` 作为扩容对象。它负责借阅记录的创建、查询、归还与删除；创建借阅时通过 Feign 调用 `library-user` 校验读者、调用 `library-book` 扣减库存，事务提交后通过 RabbitMQ 发布 `BorrowCreated` 事件。

| 项 | 内容 |
| --- | --- |
| service 名称 | `library-borrow`（Compose 服务名 `borrow-service`，Nacos 服务名 `library-borrow`，分组 `PERSONAL_GROUP`） |
| 数据库 | `library_borrow`，核心表 `borrow_record`；MySQL 容器 `library-monolith-mysql`，数据卷 `library-monolith-mysql-data` |
| 写接口 | `POST /borrow/admin`（管理员创建借阅记录） |
| 读接口 | `GET /borrow/admin/list`、`POST /borrow/admin/page`（按条件分页查询） |
| 登录接口 | `POST /admin/login`（获取 Token，后续请求带 `Authorization`） |

### 1.2 请求入口

所有请求统一从网关进入：`http://localhost:8080`。网关路由 `Path=/borrow/**` → `lb://library-borrow`，由 LoadBalancer 在 Nacos 已注册的实例间转发。两个实例共用同一镜像与同一数据库，网关不感知实例数量变化。

### 1.3 数据位置

两个实例共享同一份业务数据：MySQL 容器 `library-monolith-mysql` 中的 `library_borrow` 库，`borrow_record` 表。数据库沿用现有设计，不复制、不分片；本次只扩容应用实例。在实例 A 上创建的借阅记录，实例 B 必须能按同一 ID 查到，这是"共享业务数据"的核心验证点。

### 1.4 各阶段实例数

| 阶段 | 实例数 | 部署命令 | 说明 |
| --- | --- | --- | --- |
| 单实例（基线） | 1 | `docker compose up -d borrow-service` | 先建一条本周新数据，记录其 `id` 作为贯穿验证的主键 |
| 双实例（扩容） | 2 | `docker compose up -d --no-deps --scale borrow-service=2 borrow-service` | Nacos 注册两个实例，网关在两者间负载均衡 |
| 恢复单实例（缩容） | 1 | `docker compose up -d --no-deps --scale borrow-service=1 borrow-service` | 停掉一个实例后，剩余实例仍可读写同一条记录 |

扩容前已在 `compose.yaml` 中移除 `borrow-service` 的 `container_name`，并将固定端口映射改为 `expose: 8083`，避免两个实例出现容器名和宿主端口冲突。

### 1.5 组件对应关系

| 组件 | 数量 | 角色 |
| --- | --- | --- |
| Gateway（`library-gateway`） | 1 | 唯一入口，`lb://library-borrow` 做负载均衡转发 |
| Nacos（`nacos`） | 1 | 注册中心，`PERSONAL_GROUP` 下维护 `library-borrow` 的实例列表 |
| borrow-service 实例 | 1 → 2 → 1 | 无状态应用实例，处理借阅读写 |
| MySQL（`library-monolith-mysql`） | 1 | 唯一数据库，`library_borrow` 库被两个实例共享 |

简图：

```text
Client → Gateway(8080) ──lb──┬─→ borrow-service 实例 A ─┐
                             └─→ borrow-service 实例 B ─┼─→ MySQL(library_borrow.borrow_record)
                                      ↑ Nacos 注册/发现 ─┘
```

增加实例后，每个实例各自持有连接池（HikariCP），数据库连接总数近似按实例数线性增长（单实例约 N，双实例约 2N），因此 MySQL 的 `max_connections` 需能容纳峰值；本次不实现数据库复制、分片、Outbox 或 Saga。

---

## 2. 扩容验证

本次验证通过 `scripts/scaling-test.sh` 自动完成，所有业务请求统一经网关 `http://localhost:8080`，不直连数据库、不调用 Nacos 管理接口。脚本每次运行自动创建带时间戳的专属读者、图书和借阅记录，不清空已有业务数据。最终运行结果为 `PASS=42 FAIL=0`，脚本退出码为 `0`。

### 2.1 实际命令

```bash
cd d:/microservices-practice-2412190216/services

# 运行完整验证脚本：基线 → 双实例 → 停原实例 → 恢复并缩容
bash scripts/scaling-test.sh

# 脚本内部执行的关键 Compose 命令
docker compose up -d --no-deps --scale borrow-service=1 borrow-service
docker compose up -d --no-deps --scale borrow-service=2 borrow-service
docker stop zjgsu-library-monolith-borrow-service-1
docker start zjgsu-library-monolith-borrow-service-1
docker compose up -d --no-deps --scale borrow-service=1 borrow-service

# 查看实例状态
docker ps --filter "name=zjgsu-library-monolith-borrow-service-" \
  --format "{{.ID}}  {{.Names}}  {{.Status}}"

# Nacos 控制台：http://localhost:18081/
```

### 2.2 原容器 ID 与业务记录 ID

| 项 | 值 |
| --- | --- |
| 原容器名 | `zjgsu-library-monolith-borrow-service-1` |
| 原容器 ID | `e98345772efe` |
| 实验标识 | `WEEK12-20261207-171601` |
| 实验读者 ID | `5` |
| 记录 A ID | `8` |
| 记录 A bookId | `11` |
| 记录 B ID | `9` |
| 记录 B bookId | `12` |

记录 A 与记录 B 的关键字段均通过网关读取校验：`readerId=5`、`dueDate=2026-12-31`、`status=BORROWED`；`bookName` 分别为 `WEEK12-20261207-171601-A` 和 `WEEK12-20261207-171601-B`。脚本使用同一记录 ID 和关键字段贯穿所有阶段，避免用不同记录代替核对。

### 2.3 关键响应

```text
[PASS] 网关登录成功（Token 已隐藏）
[PASS] 实验读者 ID=5 name=SCALE-WEEK12-20261207-171601
[PASS] 原容器=zjgsu-library-monolith-borrow-service-1 ID=e98345772efe

[PASS] 基线记录 ID=8 bookId=11 marker=WEEK12-20261207-171601-A
[PASS] 基线记录 id=8
[PASS] 基线记录 bookId=11
[PASS] 基线记录 readerId=5
[PASS] 基线记录 dueDate=2026-12-31
[PASS] 基线记录 status=BORROWED
[PASS] 基线记录 bookName=WEEK12-20261207-171601-A

zjgsu-library-monolith-borrow-service-2 Up 21 seconds (healthy)
zjgsu-library-monolith-borrow-service-1 Up About a minute (healthy)
[PASS] 双实例重查原记录 id=8
[PASS] 双实例重查原记录 bookId=11
[PASS] 双实例重查原记录 readerId=5
[PASS] 双实例重查原记录 dueDate=2026-12-31
[PASS] 双实例重查原记录 status=BORROWED
[PASS] 双实例重查原记录 bookName=WEEK12-20261207-171601-A

第 1 次检查: zjgsu-library-monolith-borrow-service-1=6, zjgsu-library-monolith-borrow-service-2=6
[PASS] 两个实例均处理了经网关转发的请求

[PASS] 停原实例后读原记录 id=8
[PASS] 停原实例后新建记录 ID=9 bookId=12 marker=WEEK12-20261207-171601-B
[PASS] 停原实例后新记录 id=9

[PASS] 缩容后核对记录 A id=8
[PASS] 缩容后核对记录 A bookId=11
[PASS] 缩容后核对记录 B id=9
[PASS] 缩容后核对记录 B bookId=12

PASS=42 FAIL=0
```

### 2.4 实例日志与请求实例识别

仅看两个容器或两条 Nacos 注册记录不足以证明请求被两个实例处理，因此脚本通过带日志的接口 `/borrow/admin/test/{recordId}` 发出多次网关请求。该接口在控制器中打印 `test{recordId}`，可分别在两个实例日志中统计。

```bash
docker logs zjgsu-library-monolith-borrow-service-1 2>&1 \
  | grep -E 'test8([^0-9]|$)'

docker logs zjgsu-library-monolith-borrow-service-2 2>&1 \
  | grep -E 'test8([^0-9]|$)'
```

本次实际统计结果：

```text
第 1 次检查: zjgsu-library-monolith-borrow-service-1=6, zjgsu-library-monolith-borrow-service-2=6
```

同一记录 ID `8` 在两个实例日志中各出现 6 次，说明网关确实将请求转发到了两个实例，而不是只展示双实例容器状态。Nacos 日志中两个实例以同一服务名 `library-borrow`、不同容器 IP 和相同端口 `8083` 注册；容器 ID 与容器名用于对应宿主机上的具体实例。容器重建后 IP 可能变化，识别依据以本次运行时的容器名、容器 ID 和日志中的 `test{recordId}` 为准。

### 2.5 脚本使用方式

```bash
cd d:/microservices-practice-2412190216/services
bash scripts/scaling-test.sh
```

可选参数：

```bash
BASE=http://localhost:8080 \
MARKER=WEEK12-CUSTOM \
MAX_WAIT=120 \
DISCOVERY_WAIT=25 \
RETRY_MAX=10 \
bash scripts/scaling-test.sh
```

脚本会自动登录网关、创建实验读者/图书/借阅记录、执行扩缩容和停启实例、等待实例健康与网关发现刷新、重试读取，并核对业务记录 ID 与关键字段。关键检查失败时脚本返回非零退出码；成功时输出 `PASS=42 FAIL=0`。Token 等敏感信息不在脚本输出中打印。

---

## 3. 复盘说明

### 3.1 什么证据证明新增实例能够读取扩容前的数据

扩容前单实例阶段创建记录 A（ID=`8`，`bookId=11`，`readerId=5`，`dueDate=2026-12-31`，`status=BORROWED`，`bookName=WEEK12-20261207-171601-A`）。扩容到两个实例后，脚本再次经网关查询同一记录，所有字段一致；更关键的是，停止扩容前的原容器 `zjgsu-library-monolith-borrow-service-1`（ID=`e98345772efe`）后，只剩新增实例 `zjgsu-library-monolith-borrow-service-2`，该实例仍成功读取记录 A，并继续创建、读回记录 B（ID=`9`，`bookId=12`）。因此可证明新增实例读取的是扩容前已持久化在共享 MySQL `library_borrow.borrow_record` 中的数据，而不是某个实例内存或容器本地目录中的副本。

### 3.2 为什么停止一个应用实例后仍可继续服务

`borrow-service` 是无状态应用实例，业务数据放在共享数据库中，Token 由网关/服务按统一密钥解析，不依赖某个应用实例本地状态。停止原实例后，Nacos 将该实例摘除，网关通过 `lb://library-borrow` 继续把请求转发到剩余健康实例。脚本在停止原实例后等待 25 秒并带重试，最终仍能读取记录 A、写入并读回记录 B，说明剩余实例完成了读写闭环。

需要满足的就绪和依赖条件包括：剩余实例通过健康检查并注册到同一服务名 `library-borrow` 和同一分组 `PERSONAL_GROUP`；网关已刷新服务实例列表，不再把请求持续发给已停止实例；共享 MySQL 可访问；被 `borrow-service` 依赖的 `user-service`、`book-service`、Nacos 和 RabbitMQ 处于可用状态；锁、事务和网络调用未在切换期间产生不可恢复失败。

### 3.3 数据库成为瓶颈或不可用时，仅增加应用实例能否解决

不能。增加应用实例只能提高无状态业务逻辑的处理能力，不能消除共享数据库的瓶颈；相反，每个实例都有自己的连接池，实例越多，数据库连接数和竞争可能越高。本次两个实例都连接同一个 `library_borrow` 库，如果数据库不可用，所有应用实例都会失去业务数据源。数据库层问题需要通过连接池参数、索引与 SQL 优化、读写分离、分库分表、高可用切换或故障恢复等手段处理；这些内容属于数据库扩展与治理，本次作业不要求实现，也未被应用扩容替代。

### 3.4 本次配置问题与发现刷新现象

本次遇到的配置问题是 `borrow-service` 原配置包含固定 `container_name: library-monolith-borrow` 和固定宿主端口映射 `8083:8083`，会阻止第二个实例启动。处理方式是在 `compose.yaml` 中保留原代码注释，删除固定容器名，并将 `ports` 改为 `expose: 8083`；这样容器名由 Compose 自动生成，实例只在容器网络内暴露端口，由网关通过服务发现访问。

同时观察到网关发现刷新需要时间：扩容后短暂阶段请求可能仍集中在原实例，因此脚本在双实例就绪后等待 `DISCOVERY_WAIT=25` 秒，并通过 `/borrow/admin/test/{recordId}` 多次请求和重试统计。最终两个实例日志中各出现 6 次 `test8`，说明请求确实被两个实例处理。已核对的关键配置包括：服务名一致、Nacos 分组一致、网关 `lb://library-borrow`、共享数据库地址、健康检查和 `expose` 端口。

### 3.5 作业系统填写文本

本次实验将个人图书项目的 `library-borrow` 从 1 实例扩容到 2 实例。记录 A 在扩容前创建，扩容后及停止原实例后仍可由新增实例经网关读取；停止原实例后还能新建并读回记录 B，缩容后两条记录字段一致，脚本结果为 `PASS=42 FAIL=0`。结论是应用实例可水平扩容并共享数据库，但局限在于数据库仍是单点与潜在瓶颈，仅增加应用实例不能解决数据库瓶颈或不可用问题；网关发现刷新期间还需要等待与重试。
