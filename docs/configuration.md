# 配置中心：多环境配置说明

配置集中存放在 Nacos（`127.0.0.1:8848`，控制台 `http://127.0.0.1:18080`），命名空间统一为 `public`，**用 Group 区分环境**：

| 环境 | Spring Profile | Nacos Group | 用途 | 配置文件来源 |
| --- | --- | --- | --- | --- |
| dev | `dev`（默认） | `dev` | 本地开发、调试，日志最详细 | Nacos `dev` 组 |
| test | `test` | `test` | 自动测试、课堂演示，日志收敛、token 短有效期 | Nacos `test` 组 |

服务启动时通过 `spring.profiles.active` 决定 Group，导入语句中已显式带上 `group`：

```yaml
spring:
  config:
    import:
      - "optional:nacos:common-mysql.yaml?group=${spring.profiles.active:dev}&refreshEnabled=true"
      - "optional:nacos:common-logging.yaml?group=${spring.profiles.active:dev}&refreshEnabled=true"
      - "optional:nacos:library-user.yaml?group=${spring.profiles.active:dev}&refreshEnabled=true"
```

未指定 profile 时默认 `dev`，与本地开发习惯一致；指定 `test` 时自动切换到 `test` 组，不需要改代码或改配置文件。

---

## 1. 配置清单

### 1.1 dev（本地开发）

| Data ID | Group | 用途 |
| --- | --- | --- |
| `common-mysql.yaml` | `dev` | 三个业务服务共享的 Hikari 连接池参数：最大 8、最小空闲 2、连接超时 3s |
| `common-logging.yaml` | `dev` | 四个服务共享的日志级别：`com.zjgsu.zyw.mapper` 为 `DEBUG`，其余 `INFO` |
| `library-user.yaml` | `dev` | 用户服务专属：JWT 有效期 120 分钟、MyBatis 下划线转驼峰、Actuator 暴露 `health,info,env,loggers,metrics` |
| `library-book.yaml` | `dev` | 图书服务专属：JWT 120 分钟、MyBatis 驼峰映射、Actuator 全量端点 |
| `library-borrow.yaml` | `dev` | 借阅服务专属：JWT 120 分钟、MyBatis 驼峰映射、Actuator 全量端点、OpenFeign 连接 2s / 读 3s、熔断开启 |
| `library-gateway.yaml` | `dev` | 网关专属：JWT 120 分钟、鉴权白名单 `zyw.auth.excludePaths`、Actuator 全量端点 |

### 1.2 test（自动测试 / 演示）

| Data ID | Group | 用途 |
| --- | --- | --- |
| `common-mysql.yaml` | `test` | 测试环境连接池：最大 4、最小空闲 1，池名 `library-hikari-test`，降低测试机资源占用 |
| `common-logging.yaml` | `test` | 测试环境日志级别：`com.zjgsu.zyw.mapper` 降为 `INFO`，减少自动化测试输出 |
| `library-user.yaml` | `test` | 用户服务专属：JWT 30 分钟、MyBatis 驼峰映射、Actuator 仅暴露 `health,info,metrics` |
| `library-book.yaml` | `test` | 图书服务专属：JWT 30 分钟、MyBatis 驼峰映射、Actuator 仅暴露 `health,info,metrics` |
| `library-borrow.yaml` | `test` | 借阅服务专属：JWT 30 分钟、MyBatis 驼峰映射、Actuator 精简端点、OpenFeign 连接 1s / 读 2s、熔断开启 |
| `library-gateway.yaml` | `test` | 网关专属：JWT 30 分钟、同一套鉴权白名单、Actuator 仅暴露 `health,info,metrics` |

### 1.3 共享与专属

| 类型 | Data ID | 导入方 |
| --- | --- | --- |
| 跨服务共享 | `common-mysql.yaml` | `library-user`、`library-book`、`library-borrow` |
| 跨服务共享 | `common-logging.yaml` | 四个服务全部导入 |
| 服务专属 | `library-user.yaml` | `library-user` |
| 服务专属 | `library-book.yaml` | `library-book` |
| 服务专属 | `library-borrow.yaml` | `library-borrow` |
| 服务专属 | `library-gateway.yaml` | `library-gateway` |

网关不连数据库，因此不导入 `common-mysql.yaml`。

---

## 2. 环境差异

| 配置项 | dev | test | 差异原因 |
| --- | --- | --- | --- |
| Hikari 最大连接数 / 最小空闲 | 8 / 2 | 4 / 1 | 测试环境并发低，避免占满 MySQL 连接 |
| `com.zjgsu.zyw.mapper` 日志 | `DEBUG` | `INFO` | 开发时看 SQL，测试时减少日志体积 |
| JWT 有效期 | 120 分钟 | 30 分钟 | 测试环境缩短有效期，便于验证过期逻辑 |
| OpenFeign 连接 / 读超时 | 2000 / 3000 ms | 1000 / 2000 ms | 自动化测试需要快速失败，避免卡住用例 |
| Actuator 暴露端点 | `health,info,env,loggers,metrics` | `health,info,metrics` | 测试环境不对外暴露 `env`、`loggers` |
| 鉴权白名单 | 六个路径 | 六个路径 | 两个环境行为一致，避免测试与开发鉴权规则不一致 |

其余配置（MyBatis 驼峰映射、熔断开关、健康检查详情）两个环境保持一致。

---

## 3. 环境切换

### 3.1 本地开发（dev，默认）

```powershell
cd D:\microservices-practice-2412190216\services\library-user
mvn spring-boot:run
```

`application.yaml` 中 `spring.profiles.active: dev`，无需额外参数。

### 3.2 测试 / 演示（test）

Maven 启动：

```powershell
cd D:\microservices-practice-2412190216\services\library-user
mvn spring-boot:run "-Dspring-boot.run.profiles=test"
```

Jar 启动：

```powershell
java -jar target\library-user-0.0.1-SNAPSHOT.jar --spring.profiles.active=test
```

当前终端临时切换：

```powershell
$env:SPRING_PROFILES_ACTIVE = "test"
mvn spring-boot:run
```

容器启动时在 `compose.yaml` 的 `environment` 中增加：

```yaml
SPRING_PROFILES_ACTIVE: test
```

四个服务需要一起切换到同一个 profile，否则会出现“网关读 test 配置、业务服务读 dev 配置”的混用。

test profile 的本地参数（`sky.datasource.*`、`zyw.jwt.secret`）分别放在各模块的 `application-test.yml`，与 `application-dev.yml` 并存。这样切到 `test` 后，Nacos 管的是日志、JWT 有效期、连接池等可变项，本地文件只管“连哪台机器、用哪个库、密钥是什么”。

---

## 4. 配置发布与更新

Nacos 3 已下线 v1 配置接口（`/nacos/v1/cs/configs` 返回 `410 Gone`），使用 v3 控制台接口。

### 4.1 登录获取 token

```powershell
$t = (curl.exe -s -X POST "http://127.0.0.1:8848/nacos/v1/auth/login" `
  -d "username=nacos&password=$env:NACOS_PASSWORD" | ConvertFrom-Json).accessToken
```

### 4.2 查看配置列表

```powershell
curl.exe -s "http://127.0.0.1:18080/v3/console/cs/config/list?pageNo=1&pageSize=50&dataId=&groupName=dev&namespaceId=public&accessToken=$t"
```

把 `groupName` 改为 `test` 即可查看测试环境配置。

### 4.3 读取单个配置

```powershell
curl.exe -s "http://127.0.0.1:18080/v3/console/cs/config?dataId=library-user.yaml&groupName=dev&namespaceId=public&accessToken=$t"
```

### 4.4 新建或更新配置

```powershell
$content = @"
zyw:
  jwt:
    expire-minutes: 30
"@

Invoke-RestMethod -Uri "http://127.0.0.1:18080/v3/console/cs/config" -Method Post -Body @{
    dataId      = "library-user.yaml"
    groupName   = "test"
    namespaceId = "public"
    type        = "yaml"
    content     = $content
    accessToken = $t
}
```

同一 Data ID + Group 重复发布即为更新，`refreshEnabled=true` 的服务无需重启即可收到变更。

---

## 5. 验证方式

### 5.1 配置存在且分组正确

```powershell
foreach ($g in @("dev","test")) {
  $r = curl.exe -s "http://127.0.0.1:18080/v3/console/cs/config/list?pageNo=1&pageSize=50&dataId=&groupName=$g&namespaceId=public&accessToken=$t" | ConvertFrom-Json
  "$g total=$($r.data.totalCount)"
  $r.data.pageItems | ForEach-Object { $_.dataId }
}
```

预期每个分组各 6 条，共 12 条。

### 5.2 服务读到了哪套配置

| 检查 | dev | test |
| --- | --- | --- |
| `GET /actuator/env` | 200，`propertySources` 中出现 Nacos 属性源 | 404（test 未暴露 `env`） |
| 日志级别 | `GET /actuator/loggers/com.zjgsu.zyw.mapper` 返回 `DEBUG` | 未暴露 `loggers`，以服务日志是否打印 SQL 为准 |
| 登录返回 token 的 `exp` | 签发后 120 分钟 | 签发后 30 分钟 |

`/actuator/env` 在 test 环境返回 404 本身就是“读到了 test 配置”的证据：如果仍是 dev 配置，该端点会正常返回 200。

以 `test` profile 启动 `library-user`，日志确认三项配置全部命中 `test` 组：

```text
The following 1 profile is active: "test"
[Nacos Config] Load config[dataId=library-user.yaml, group=test] success
[Nacos Config] Load config[dataId=common-logging.yaml, group=test] success
[Nacos Config] Load config[dataId=common-mysql.yaml, group=test] success
```

### 5.3 快速冒烟

```powershell
curl.exe -s http://localhost:8080/actuator/health
bash scripts/auth-test.sh
```

`auth-test.sh` 依赖的账号与接口不区分环境，两套配置下都应 `PASS=5 FAIL=0`。

---

## 6. 注意事项

1. **Group 大小写敏感**：环境 Group 为小写 `dev` / `test`，服务发现 Group 仍是 `PERSONAL_GROUP`，两者互不影响，不要混用。
2. **默认环境**：`${spring.profiles.active:dev}` 在未指定 profile 时解析为 `dev`，保证本地直接启动不会因为找不到配置而失败。
3. **`optional:` 的副作用**：配置不存在或 Nacos 不可达时服务仍能启动，启动成功不代表配置生效，验证必须查 `/actuator/env` 或 `/actuator/loggers`。
4. **历史配置**：`DEFAULT_GROUP` 下原有 6 份配置是拆分环境前的版本，当前已不被任何服务引用，保留作为回滚参考；确认不再需要后可在控制台删除。
5. **数据未隔离**：test 与 dev 目前共用同一套 MySQL 库（`library_user` / `library_book` / `library_borrow`），只隔离了配置。自动化测试会写入真实借阅记录，跑完需要清理；后续可拆出 `library_*_test` 库或使用独立 namespace。
6. **敏感信息**：JWT `secret`、数据库密码没有放进 Nacos，仍由本地配置或环境变量注入。
