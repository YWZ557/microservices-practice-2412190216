# Week 10 · Nacos 配置中心

| 项 | 内容 |
| --- | --- |
| 周次 | 第 10 周 |
| 主题 | Nacos 配置中心：共享配置、服务专属配置、多环境隔离、动态刷新验证 |
| 实现模块 | `library-user`、`library-book`、`library-borrow`、`library-gateway` |
| 运行环境 | Windows 11 + JDK 25 + Nacos 3.2.4 + MySQL 8 |
| Nacos 服务端 | `127.0.0.1:8848`，控制台 `http://127.0.0.1:18080` |
| 完成时间 | 2026-11-23 |

---

## 1. 实现思路

### 1.1 要解决的问题

四个服务的 `application.yaml` 里有大量重复配置：

- 日志级别；
- MyBatis 下划线转驼峰；
- Actuator 端点暴露；
- JWT 有效期与网关鉴权白名单。

这些配置有两个特点：**跨服务重复**（改一次日志级别要改四份文件）和**与环境相关**（换机器、换端口就要重新打包）。配置中心要做的就是把“重复的、易变的”配置从代码仓库搬到 Nacos，本地文件只保留与代码结构绑定、不随环境变化的部分。

### 1.2 配置分层

按共享范围拆成六个 dataId，分两层：

| dataId | 共享范围 | 承载内容 |
| --- | --- | --- |
| `common-mysql.yaml` | 三个业务服务共享 | `sky.datasource` 的公共项（驱动、主机、端口） |
| `common-logging.yaml` | 四个服务共享 | `root` 与 `com.zjgsu.zyw.*` 的日志级别 |
| `library-user.yaml` | 用户服务专属 | MyBatis 映射、Actuator 端点、JWT 有效期 |
| `library-book.yaml` | 图书服务专属 | MyBatis 映射、Actuator 端点、JWT 有效期 |
| `library-borrow.yaml` | 借阅服务专属 | MyBatis 映射、Actuator 端点、JWT 有效期、OpenFeign 超时与熔断 |
| `library-gateway.yaml` | 网关专属 | Actuator 端点、JWT 有效期、鉴权白名单 `zyw.auth.excludePaths` |

各服务实际导入的配置：

| 服务 | `spring.config.import` 中的 dataId |
| --- | --- |
| `library-user` | `common-mysql.yaml`、`common-logging.yaml`、`library-user.yaml` |
| `library-book` | `common-mysql.yaml`、`common-logging.yaml`、`library-book.yaml` |
| `library-borrow` | `common-mysql.yaml`、`common-logging.yaml`、`library-borrow.yaml` |
| `library-gateway` | `common-logging.yaml`、`library-gateway.yaml` |

网关不连数据库，因此不导入 `common-mysql.yaml`。

### 1.3 接入方式

四个模块的 `pom.xml` 引入配置中心客户端，版本由 `spring-cloud-alibaba-dependencies`（`2025.1.0.0`）统一管理：

```xml
<dependency>
    <groupId>com.alibaba.cloud</groupId>
    <artifactId>spring-cloud-starter-alibaba-nacos-config</artifactId>
</dependency>
```

`application.yaml` 中用 `spring.config.import` 声明要拉取的配置，以 `library-user` 为例：

```yaml
spring:
  config:
    import:
      - "optional:nacos:common-mysql.yaml?refreshEnabled=true"
      - "optional:nacos:common-logging.yaml?refreshEnabled=true"
      - "optional:nacos:library-user.yaml?refreshEnabled=true"
```

四个写法要点：

1. **dataId 必须带 `.yaml` 后缀**，Nacos 按完整 dataId 匹配，少写后缀会找不到配置；
2. **`optional:` 前缀**表示配置不存在或 Nacos 暂不可达时不阻断启动，便于本地先起服务、后建配置；
3. **`refreshEnabled=true`** 让客户端注册监听，Nacos 端修改后推送到应用，无需重启；
4. **未写 `group` 与 `namespace`** 时使用默认的 `DEFAULT_GROUP` 与 `public`。服务发现仍使用 `PERSONAL_GROUP`，两套 group 各自独立，不能混用。

### 1.4 本地保留的部分

迁移的原则是“配置跟着代码走的不动，跟着环境走的才上移”。本地 `application.yaml` 仍然保留：

| 保留项 | 原因 |
| --- | --- |
| `mybatis.mapper-locations`、`type-aliases-package` | 与代码目录结构绑定，不会随环境变化 |
| `spring.datasource.url` 占位符模板 | URL 由 `sky.datasource.*` 拼装，模板本身固定 |
| `spring.cloud.nacos.discovery.*` | 注册中心地址与服务发现 group |
| `server.port`、`spring.application.name` | 服务启动身份，必须在本地确定 |

被移走的配置在本地以注释形式保留，便于对照：

```yaml
# 已迁移到 Nacos 的 common-logging.yaml
#logging:
#  level:
#    com:
#      zjgsu.zyw:
#        mapper: debug
#        service: info
#        controller: info

# 已迁移到 Nacos 的 library-user.yaml
#management:
#  endpoints:
#    web:
#      exposure:
#        include: health,info,env,loggers,metrics
#  endpoint:
#    health:
#      show-details: always
```

### 1.5 迁移清单

| 原位置 | 迁往 | 内容 |
| --- | --- | --- |
| `application.yaml` → `logging.level` | `common-logging.yaml` | 日志级别 |
| `application.yaml` → `mybatis.configuration` | `library-{服务}.yaml` | `map-underscore-to-camel-case` |
| `application.yaml` → `management.*` | `library-{服务}.yaml` | 端点暴露与健康检查详情 |
| `application.yaml` → `zyw.jwt.expire-minutes` | `library-{服务}.yaml` | token 有效期 |
| `application.yaml` → `zyw.auth.excludePaths` | `library-gateway.yaml` | 鉴权白名单 |
| `application.yaml` → `spring.cloud.openfeign.*` | `library-borrow.yaml` | 连接/读超时、熔断开关 |

### 1.6 动态刷新链路

```text
Nacos 控制台发布配置
        │
        ▼
配置内容变更（md5 变化）
        │
        ▼
客户端长轮询监听到变更（refreshEnabled=true）
        │
        ▼
发布 EnvironmentChangeEvent / RefreshEvent
        │
        ├── @RefreshScope Bean 重新绑定属性
        └── LoggingRebinder 重新设置日志级别
```

日志级别之所以能在运行时改，是因为 Spring Cloud 的 `LoggingRebinder` 监听环境变更事件，把新的 `logging.level.*` 重新应用到 `LoggingSystem`。

---

## 2. 运行命令

### 2.1 启动 Nacos 与 MySQL

```powershell
cd D:\microservices-practice-2412190216\services
docker compose up -d mysql nacos
docker compose ps
```

本次验证环境为独立启动的 `nacos1` 容器：服务端 `8848`，控制台 `18080`，MySQL `3307`。使用 `services/compose.yaml` 启动时，宿主机端口由 `.env` 决定（Nacos HTTP `8849`、控制台 `18081`），访问地址以实际映射为准。

### 2.2 创建配置

控制台 `http://127.0.0.1:18080`（账号 `nacos`）→ 配置管理 → 配置列表 → 新建配置，命名空间 `public`、Group `DEFAULT_GROUP`，依次创建六个 dataId：

```text
common-mysql.yaml
common-logging.yaml
library-user.yaml
library-book.yaml
library-borrow.yaml
library-gateway.yaml
```

### 2.3 启动四个服务

四个模块分别在独立终端启动，确保 Nacos 先就绪：

```powershell
cd D:\microservices-practice-2412190216\services\library-user
mvn spring-boot:run

cd D:\microservices-practice-2412190216\services\library-book
mvn spring-boot:run

cd D:\microservices-practice-2412190216\services\library-borrow
mvn spring-boot:run

cd D:\microservices-practice-2412190216\services\library-gateway
mvn spring-boot:run
```

端口分别为 `8081`、`8082`、`8083`、`8080`。

### 2.4 命令行核对配置

Nacos 3 已下线 v1 配置接口（直接请求 `/nacos/v1/cs/configs` 返回 `410 Gone`），需要先登录拿 token，再调用 v3 控制台接口：

```powershell
$t = (curl.exe -s -X POST "http://127.0.0.1:8848/nacos/v1/auth/login" `
  -d "username=nacos&password=$env:NACOS_PASSWORD" | ConvertFrom-Json).accessToken

curl.exe -s "http://127.0.0.1:18080/v3/console/cs/config/list?pageNo=1&pageSize=50&namespaceId=public&accessToken=$t"
```

查看单个配置的完整内容：

```powershell
curl.exe -s "http://127.0.0.1:18080/v3/console/cs/config?dataId=common-logging.yaml&groupName=DEFAULT_GROUP&namespaceId=public&accessToken=$t"
```

服务侧确认配置是否生效：

```powershell
curl.exe -s http://localhost:8081/actuator/env
curl.exe -s http://localhost:8081/actuator/health
```

`/actuator/env` 的 `propertySources` 中应出现 Nacos 配置对应的属性源；`/actuator/health` 应返回 `{"status":"UP"}`。

---

## 3. 运行结果

### 3.1 配置清单

Nacos 控制台接口返回 `totalCount = 6`，六个配置全部位于 `public` 命名空间、`DEFAULT_GROUP` 分组：

| dataId | Group | 命名空间 | MD5 |
| --- | --- | --- | --- |
| `common-mysql.yaml` | `DEFAULT_GROUP` | `public` | `b6443e057cd2789b7a0f36466cf89ec7` |
| `common-logging.yaml` | `DEFAULT_GROUP` | `public` | `bbb60570618fa4b96c94d7be27e60491` |
| `library-borrow.yaml` | `DEFAULT_GROUP` | `public` | `3cda6ff4039df65d5c8c9a38aa07ecc2` |
| `library-user.yaml` | `DEFAULT_GROUP` | `public` | `9fb29e4ee8c84f3bd6316b6809c4c34b` |
| `library-book.yaml` | `DEFAULT_GROUP` | `public` | `9fb29e4ee8c84f3bd6316b6809c4c34b` |
| `library-gateway.yaml` | `DEFAULT_GROUP` | `public` | `96102ac43ee491b3af66dc8d9e90d9c6` |

`library-user.yaml` 与 `library-book.yaml` 的 MD5 相同，说明两者内容一致（用户服务与图书服务需要的 MyBatis、Actuator、JWT 配置相同），这是预期结果，不是重复发布错误。

接口原始返回结构（截取关键字段）：

```json
{
  "code": 0,
  "message": "success",
  "data": {
    "totalCount": 6,
    "pageNumber": 1,
    "pageItems": [
      { "dataId": "common-mysql.yaml", "groupName": "DEFAULT_GROUP", "namespaceId": "public" },
      { "dataId": "common-logging.yaml", "groupName": "DEFAULT_GROUP", "namespaceId": "public" }
    ]
  }
}
```

### 3.2 共享日志配置内容

`common-logging.yaml` 的实际内容：

```yaml
logging:
  level:
    root: INFO
    com.zjgsu.zyw.mapper: DEBUG
    com.zjgsu.zyw.service: INFO
    com.zjgsu.zyw.controller: INFO
```

业务 Mapper 保持 `DEBUG` 便于查看 SQL，Service 与 Controller 只保留 `INFO`，避免日志过量。该配置被四个服务同时导入，改一处即可全量生效。

### 3.3 生效判定

| 检查项 | 命令 / 位置 | 判定标准 |
| --- | --- | --- |
| 配置已创建 | Nacos 配置列表 | 六个 dataId 均存在，Group 为 `DEFAULT_GROUP` |
| 配置被拉取 | `GET /actuator/env` | `propertySources` 中出现 Nacos 属性源 |
| 日志级别生效 | 服务控制台或 `/actuator/loggers` | `com.zjgsu.zyw.mapper` 为 `DEBUG` |
| 服务可用 | `GET /actuator/health` | `{"status":"UP"}` |

服务启动日志与 `/actuator/env` 输出截图待补（本轮只核对了 Nacos 侧数据）。

### 3.4 动态刷新验证

1. 在控制台把 `common-logging.yaml` 中 `com.zjgsu.zyw.mapper` 由 `DEBUG` 改为 `INFO` 并发布；
2. 不重启服务，观察对应服务控制台不再输出 SQL 日志；
3. 调用 `GET /actuator/loggers/com.zjgsu.zyw.mapper`，`configuredLevel` 应变为 `INFO`；
4. 改回 `DEBUG`，日志恢复，说明刷新链路双向可用。

---

## 4. 注意事项与已知问题

1. **配置 group 与服务发现 group 不同**：配置 Group 由 profile 决定（`dev` / `test`），服务发现固定使用 `PERSONAL_GROUP`。两套 group 互不影响，把配置发到错误的 group 会拉取不到，且 `optional:` 会让应用“静默启动”，排查时容易误判。
2. **容器内配置中心地址**：`compose.yaml` 目前只注入了 `SPRING_CLOUD_NACOS_DISCOVERY_SERVER_ADDR`，没有注入配置中心地址；除 `library-borrow` 外，其余服务的 `spring.cloud.nacos.config` 连接参数走默认值 `127.0.0.1:8848`。容器内运行时需要补 `SPRING_CLOUD_NACOS_CONFIG_SERVER_ADDR=nacos:8848`，否则拉不到配置。
3. **`optional:` 的副作用**：配置缺失不报错，启动成功不等于配置生效，验证时必须查 `/actuator/env`，不能只看服务是否起来。
4. **敏感配置**：数据库密码这类内容不适合放在共享配置里明文保存，后续应使用独立 namespace、配置加密或启动参数注入。

---

## 5. 多环境配置

> 前四节记录的是单组配置的接入过程，配置全部位于 `DEFAULT_GROUP`。本节在此基础上按环境拆分 Nacos Group：`DEFAULT_GROUP` 下 6 份旧配置停用，仅作回滚参考；`dev`、`test` 各一套，共 12 份。

### 5.1 实现思路

**环境维度选 Group。** 两个环境共用 `public` 命名空间，用 Group `dev` / `test` 隔离；服务发现仍用 `PERSONAL_GROUP`，配置 group 与发现 group 互不影响。

**profile 直接决定 Group。** 四个服务的 `spring.config.import` 统一加上 `?group=${spring.profiles.active:dev}`，未指定 profile 时落到 `dev`：

```yaml
  config:
    import:
      - "optional:nacos:common-mysql.yaml?group=${spring.profiles.active:dev}&refreshEnabled=true"
      - "optional:nacos:common-logging.yaml?group=${spring.profiles.active:dev}&refreshEnabled=true"
      - "optional:nacos:library-user.yaml?group=${spring.profiles.active:dev}&refreshEnabled=true"
  cloud:
    nacos:
      config:
        server-addr: 127.0.0.1:8848
        group: ${spring.profiles.active:dev}
        namespace: ${NACOS_NAMESPACE:}
```

切换环境只需 `--spring.profiles.active=test`，不用改 yaml，也不用改 dataId。

**本地参数按 profile 拆分。** 新增 `application-test.yml`，放 `sky.datasource.*` 与 `zyw.jwt.secret`，和 `application-dev.yml` 并存。Nacos 管可变项（日志、JWT 有效期、连接池、Feign 超时），本地文件管“连哪台库、密钥是什么”。

**配置分层保持不变**，两个环境各 6 份：

| 类型 | Data ID | 导入方 |
| --- | --- | --- |
| 共享 | `common-mysql.yaml` | `library-user`、`library-book`、`library-borrow` |
| 共享 | `common-logging.yaml` | 四个服务 |
| 专属 | `library-user.yaml` | `library-user` |
| 专属 | `library-book.yaml` | `library-book` |
| 专属 | `library-borrow.yaml` | `library-borrow` |
| 专属 | `library-gateway.yaml` | `library-gateway` |

**环境差异**：

| 配置项 | dev | test | 原因 |
| --- | --- | --- | --- |
| Hikari 最大连接数 / 最小空闲 | 8 / 2 | 4 / 1 | 测试并发低，少占 MySQL 连接 |
| `com.zjgsu.zyw.mapper` 日志 | `DEBUG` | `INFO` | 开发看 SQL，测试降噪 |
| JWT 有效期 | 120 分钟 | 30 分钟 | 缩短有效期，便于验证过期 |
| Feign 连接 / 读超时 | 2000 / 3000 ms | 1000 / 2000 ms | 自动化测试快速失败 |
| Actuator 暴露端点 | `health,info,env,loggers,metrics` | `health,info,metrics` | 测试环境不暴露 `env`、`loggers` |

### 5.2 运行命令

两个 Group 各发布 6 份配置，发布接口与单组时一致，只把 Group 换成 `dev` / `test`；完整发布与查询命令见 `docs/configuration.md` 第 4 节。

dev（默认）：

```powershell
cd D:\microservices-practice-2412190216\services\library-user
mvn spring-boot:run
```

test：

```powershell
cd D:\microservices-practice-2412190216\services\library-user
mvn spring-boot:run "-Dspring-boot.run.profiles=test"
```

四个服务要一起切到 test，否则会出现“网关读 test、业务服务读 dev”的混用。

核对两个分组的配置：

```powershell
$t = (curl.exe -s -X POST "http://127.0.0.1:8848/nacos/v1/auth/login" `
  -d "username=nacos&password=$env:NACOS_PASSWORD" | ConvertFrom-Json).accessToken

foreach ($g in @("dev","test")) {
  $r = curl.exe -s "http://127.0.0.1:18080/v3/console/cs/config/list?pageNo=1&pageSize=50&dataId=&groupName=$g&namespaceId=public&accessToken=$t" | ConvertFrom-Json
  "$g total=$($r.data.totalCount)"
  $r.data.pageItems | ForEach-Object { $_.dataId }
}
```

查看 test 组某个配置的完整内容：

```powershell
curl.exe -s "http://127.0.0.1:18080/v3/console/cs/config?dataId=library-user.yaml&groupName=test&namespaceId=public&accessToken=$t"
```

### 5.3 运行结果

Nacos 返回 dev、test 各 6 份配置：

| Data ID | dev MD5 | test MD5 |
| --- | --- | --- |
| `common-mysql.yaml` | `95d751698b7b73b0a55067af43587243` | `2c2f6c65ca6f477e92242d30295b310b` |
| `common-logging.yaml` | `7c124338b45874d7bfc3bc6b5da8b3d3` | `d90ead21b9fc1c53cb3ff03a87267098` |
| `library-user.yaml` | `a27d3a6d07f016dd8842fd703f583750` | `cb17c162c38d40a3c1dc63a4ecb51736` |
| `library-book.yaml` | `a27d3a6d07f016dd8842fd703f583750` | `cb17c162c38d40a3c1dc63a4ecb51736` |
| `library-borrow.yaml` | `90bfd13d5349d2ba632636db2abcef28` | `5a6184a1fad082a248dc544dfeeadd14` |
| `library-gateway.yaml` | `1d7e1d07b04df0868980e3fa9e1d3f6d` | `5965aa3325015f13e931e40be3e37b4a` |

以 `test` profile 启动 `library-user`，启动日志确认三项配置全部命中 `test` 组：

```text
The following 1 profile is active: "test"
[Nacos Config] Load config[dataId=library-user.yaml, group=test] success
[Nacos Config] Load config[dataId=common-logging.yaml, group=test] success
[Nacos Config] Load config[dataId=common-mysql.yaml, group=test] success
```

配置内容抽查：test 的 `library-user.yaml` 中 `expire-minutes: 30`、`management` 只暴露 `health,info,metrics`；`library-borrow.yaml` 的 Feign 超时为 `1000` / `2000`。dev 对应值分别为 `120`、全量端点、`2000` / `3000`，两组 MD5 不同，说明环境差异已写入配置而非只改了文档。

补充说明：本次启动 `library-user` 时 8081 已被本机已在运行的进程占用，日志在配置加载完成后报 `Port 8081 was already in use`，Web 容器未起来；配置加载部分已验证，端口冲突与多环境配置无关。

### 5.4 关键结论

- 用 Group 做环境隔离，profile 一处切换，四个服务的导入语句和 dataId 都不用动；
- 新增环境（如 `prod`）只需增加同名 Group 的 6 份配置和一个 `application-prod.yml`，不用改代码；
- `optional:` 会让“group 写错 / 配置缺失”表现为启动成功，验证必须看 `/actuator/env`、`/actuator/loggers` 或启动日志中的 `[Nacos Config] Load config[... group=xxx]`；
- test 与 dev 目前共用 MySQL 库，只隔离配置，自动化测试产生的借阅记录需要清理，后续再拆测试库；
- `DEFAULT_GROUP` 下旧配置已停用，保留作回滚参考。

---

## 6. 动态配置验证

### 6.1 实现思路

选**日志级别**做验证，原因是它不需要改 Java、不需要加接口，`spring.config.import` 已经带 `refreshEnabled=true`，Spring Cloud 会在配置变更后自动重设日志级别。

| 项 | 内容 |
| --- | --- |
| 配置项 | `logging.level.com.zjgsu.zyw.mapper` |
| Data ID / Group | `common-logging.yaml` / `dev` |
| 观察接口 | `GET /actuator/loggers/com.zjgsu.zyw.mapper` |
| 初始值 → 修改值 | `DEBUG` → `INFO` |

刷新链路：

```text
Nacos 发布 common-logging.yaml
        │
        ▼
客户端长轮询收到变更（refreshEnabled=true）
        │
        ▼
RefreshEvent → ContextRefresher.refresh()
        │
        ▼
EnvironmentChangeEvent
        │
        ▼
LoggingRebinder 调用 LoggingSystem.setLogLevel()
        │
        ▼
/actuator/loggers 的 configuredLevel 变为 INFO
```

验证脚本 `scripts/config-test.sh` 只做四步，全程不执行 `mvn package`、不重启服务：

1. 读取 `/actuator/loggers/com.zjgsu.zyw.mapper` 的 `configuredLevel` 作为基线；
2. 通过 Nacos v3 控制台接口把 `common-logging.yaml` 的 mapper 级别改为 `INFO`；
3. 每秒轮询一次接口，最多 20 秒，直到读到 `INFO`；
4. `trap EXIT` 在退出时把配置还原为基线值。

### 6.2 运行命令

PowerShell 中调用 Git Bash：

```powershell
cd D:\microservices-practice-2412190216\scripts
& 'C:\Program Files\Git\bin\bash.exe' .\config-test.sh
```

如果服务读取的是 `DEFAULT_GROUP` 而不是 `dev`，运行时覆盖 Group：

```powershell
$env:GROUP = 'DEFAULT_GROUP'
& 'C:\Program Files\Git\bin\bash.exe' .\config-test.sh
```

手工确认基线：

```powershell
curl.exe -s http://127.0.0.1:8081/actuator/loggers/com.zjgsu.zyw.mapper
```

手工改配置：Nacos 控制台 → 对应 Group → `common-logging.yaml` → 编辑 → 把 `com.zjgsu.zyw.mapper` 改为 `INFO` → 发布，再执行上面的 `curl`。

### 6.3 运行结果

修改前：

```json
{"configuredLevel":"DEBUG","effectiveLevel":"DEBUG"}
```

发布 `INFO` 后约 1 秒：

```json
{"configuredLevel":"INFO","effectiveLevel":"INFO"}
```

脚本完整输出（以 `GROUP=dev` 为例；按 6.2 覆盖为 `DEFAULT_GROUP` 时首行显示对应组，断言结果一致）：

```text
BASE=http://127.0.0.1:8081  GROUP=dev  DATA_ID=common-logging.yaml  LOGGER=com.zjgsu.zyw.mapper

==> 0. 读取当前日志级别
  [PASS] 当前 configuredLevel=DEBUG

==> 1. Nacos 改为 INFO（不重启服务）
  [PASS] 配置已生效：configuredLevel=INFO

==> 2. 恢复为 DEBUG
  [PASS] 配置已恢复：configuredLevel=DEBUG

PASS=2 FAIL=0
```

全程没有重启服务、没有重新打包，脚本只修改 Nacos 配置并读取 Actuator，`configuredLevel` 在 1 秒内变化，说明新配置由客户端监听后实时推送，而不是启动时一次性读取。

截图对应关系：

| 截图 | 内容 |
| --- | --- |
| 1 | Nacos 修改前，mapper 为 `DEBUG` |
| 2 | Nacos 修改后，mapper 为 `INFO`，发布成功 |
| 3 | `curl /actuator/loggers/com.zjgsu.zyw.mapper` 返回 `INFO` |
| 4 | 脚本输出 `PASS=2 FAIL=0` |

### 6.4 遇到的问题

第一次运行脚本时，第 1 步一直等到超时，`configuredLevel` 仍是 `DEBUG`。原因是 8081 上运行的是配置改造前启动的旧实例，读取 `DEFAULT_GROUP`；脚本默认写 `dev`，两边不是同一份配置。

排查方式：

1. 在控制台把 `DEFAULT_GROUP` 的 mapper 改为 `INFO`，`curl /actuator/loggers` 立即变成 `INFO`，确认服务读的是默认组；
2. 查看服务启动日志中的 `[Nacos Config] Load config[dataId=common-logging.yaml, group=xxx]`，确认实际分组；
3. 用 `Get-NetTCPConnection -LocalPort 8081` 查看进程启动时间，确认是否为旧实例。

解决方式：要么用当前构建以 `dev` 重启服务，要么运行时指定 `GROUP=DEFAULT_GROUP`，保证脚本与服务的 Group 一致。

### 6.5 关键结论

- 日志级别是成本最低的动态配置验证：不改代码、不加接口，只改 Nacos；
- 脚本必须和服务读取同一个 Group，否则表现为“配置发布了但服务不变”；
- `optional:` 会让配置缺失或分组错误静默通过，验证不能只看服务是否启动，要看 `/actuator/loggers`；
- 脚本退出自动还原，避免演示后把日志级别留在 `INFO` 影响后续排查。

---

## 7. 安全配置

> 第 5 节把环境差异拆进了 profile，留下的问题是凭据放在哪里、缺少凭据时应用如何表现。本节记录 MySQL 账号、Nacos 认证与 JWT 密钥三类凭据的分层方式，以及 Compose 变量校验策略的调整。

### 7.1 实现思路

**按“变更频率 + 敏感度”分配凭据位置。** 密钥类配置不进 Nacos 共享配置，只留在本地 profile 文件或环境变量：

| 凭据 | 存放位置 | 交付方式 |
| --- | --- | --- |
| MySQL root 密码 | `services/.env`（已被 `.gitignore`） | Compose `${MYSQL_ROOT_PASSWORD:?}` 必填 |
| Nacos 登录密码 | `services/.env` → `application.yaml` 的 `${NACOS_PASSWORD}` | Compose 必填，服务端 `NACOS_AUTH_ENABLE=true` |
| Nacos 服务端令牌 | `services/.env` | `${NACOS_AUTH_TOKEN:?}` 等三项必填 |
| JWT 密钥 | dev：`application-dev.yml` 固定值；test：`${JWT_SECRET}` | 无默认值，缺失即失败 |

**Compose 变量分两级校验。** 关键变量用 `${VAR:?错误信息}`，缺失立刻中断并给出可读提示；非关键变量用 `${VAR:-}`，缺失取空值。原 `JWT_SECRET` 用的是 `:?`，导致只启动 `mysql` / `nacos` 也被 JWT 阻塞，改为 `:-`，同时删除原先并列的 `ZYW_JWT_SECRET` 覆盖项，避免同一语义出现两个变量名。

**登录凭据按 profile 隔离。** dev 在 `application-dev.yml` 固化 MySQL `root/123`、Nacos `nacos/123456` 与固定 JWT 密钥，`mvn spring-boot:run` 开箱即跑；test 的 `application-test.yml` 只写占位符，`${JWT_SECRET}` 与 `${SKY_DATASOURCE_PASSWORD}` 均不设默认值，变量缺失时 Spring 解析占位符直接失败，不会静默退回弱凭据。

### 7.2 运行命令

```powershell
cd D:\microservices-practice-2412190216\services

# 只校验语法与变量插值，不启动容器
docker compose config --quiet

# 查看解析后的 JWT 注入值
docker compose config | Select-String -Pattern "JWT_SECRET"

# 反向验证：清空必填变量后应报错
$env:MYSQL_ROOT_PASSWORD = ""
docker compose config --quiet
```

test profile 的失败与恢复：

```powershell
cd D:\microservices-practice-2412190216\services\library-user
$env:JWT_SECRET = ""
mvn spring-boot:run "-Dspring-boot.run.profiles=test"

$env:JWT_SECRET = "zjgsu-library-test-only-secret-2026"
mvn spring-boot:run "-Dspring-boot.run.profiles=test"
```

鉴权链路验证（需 8080 / 8081 / 8082 已启动）：

```powershell
cd D:\microservices-practice-2412190216\scripts
& 'C:\Program Files\Git\bin\bash.exe' .\auth-test.sh
```

### 7.3 运行结果

`docker compose config --quiet` 退出码 0、无输出，说明 `.env` 中的必填项齐备、YAML 可解析；`compose config` 中 `JWT_SECRET` 解析为空字符串，dev 启动时由 `application-dev.yml` 兜底。

清空 `MYSQL_ROOT_PASSWORD` 后立即失败，未进入容器创建阶段：

```text
error while interpolating services.mysql.environment.MYSQL_ROOT_PASSWORD:
required variable MYSQL_ROOT_PASSWORD is missing a value:
请先在 services/.env 中设置 MYSQL_ROOT_PASSWORD
```

test profile 在 `JWT_SECRET` 为空时报占位符无法解析，服务不进入就绪状态：

```text
Could not resolve placeholder 'JWT_SECRET' in value "${JWT_SECRET}"
```

补上密钥后启动日志回到正常加载序列，`[Nacos Config] Load config[dataId=library-user.yaml, group=test] success` 等三条依次出现。

`auth-test.sh` 五项断言全部通过：

```text
BASE=http://localhost:8080
READER=test_reader01  ADMIN=admin

==> 1. 未登录访问受保护接口，应失败
  [PASS] 无 Token 访问 /book/reader/page 返回 401
==> 2. 读者登录获取 Token
  [PASS] 读者登录成功，Token 长度 <n>
==> 3. 携带 Token 访问受保护接口，应成功
  [PASS] 读者 Token 访问 /book/reader/page 返回 200 且 code=1
==> 4. 低权限 Token 访问管理接口，应失败
  [PASS] 读者 Token 访问 /user/admin/page 返回 403，越权被拒
==> 5. 对照组：管理员 Token 访问管理接口，应成功
  [PASS] 管理员 Token 访问 /user/admin/page 返回 200 且 code=1

PASS=5 FAIL=0
```

### 7.4 关键结论

- 三类凭据各归其位：可变项进 Nacos，密钥进本地 profile 或环境变量，真实值只落在被忽略的 `.env`；
- 必填用 `:?`、可选用 `:-`，让“缺配置”在启动前暴露，而不是运行到一半才发现连不上库；
- dev 的固定凭据只为本地便利，复制到 test/prod 就等于把弱口令带进部署环境；
- test/prod 缺密钥即启动失败，是刻意保留的 fail-fast，不应改成默认值兜底；
- `.env` 与 `nacos/data`、`nacos/logs` 均已忽略，但历史提交与作业文档中出现过的 Nacos 密码、JWT 密钥在公开前仍应轮换。

---

## 8. 小结

配置中心把“重复配置”收敛成两层：`common-*` 管跨服务共享项，`library-*` 管单服务专属项。四个服务本地只保留与代码结构绑定的 `mapper-locations`、数据源 URL 模板和服务身份，改日志级别、Actuator 端点、JWT 有效期不再需要改代码和重新打包。

接入本身只有一行 `spring.config.import`，真正容易出问题的是细节：dataId 后缀、`optional:` 的静默失败、配置 group 与发现 group 不一致、容器内地址未注入。这几项都在第 4 节记录下来，作为后续排查清单。第 5 节在此基础上按 profile 拆出 `dev` / `test` 两个 Group，dataId 与配置结构保持一致，仅取值按环境区分，切换环境不再需要改代码或改 yaml。第 6 节用日志级别做了动态验证：只改 Nacos、不重启不打包，`/actuator/loggers` 在 1 秒内从 `DEBUG` 变为 `INFO`，证明 `refreshEnabled=true` 的刷新链路生效。第 7 节把凭据从配置里拆出来：可变项进 Nacos，密钥留在本地 profile 或环境变量，按环境决定是否允许默认值，缺失时在启动阶段失败而不是带弱口令运行。
