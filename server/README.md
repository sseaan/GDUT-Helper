# dotd — 工大助手墨水屏推送服务

把工大助手的「今日课程 / 考试 / 假期」推到 Dot. Quote/0 墨水屏的常驻服务。

Quote/0 是 2.66 吋、296×152、黑白双色的电子墨水屏，内容由 Dot 云端下发，设备只负责渲染一张静态卡片。
它没有定时器、没有脚本、没有局域网接口，所以**「每天准点变一次」这件事必须由外部完成**。手机端做这件事有两个硬伤：
鸿蒙后台定时按应用活跃度限频（2h～48h，甚至禁止），而卡片内容要精确到「今天第几周、距考试几天、距放假几天」。
这个服务就是为了把这件事从手机搬到一台 7×24 的机器上。

```
        ┌──────────── 每 6 小时 ────────────┐
教务 CAS ──► jxfw 课表/考试 ──► 快照缓存 ──► 卡片渲染 ──► Dot 云端 ──► Quote/0
        └──────────── 每天 07:00 / 17:00 推送 ────────────┘
```

卡片布局（左侧今日课程，右侧考试与假期）：

```
┌────────────────────────────────────────────────┐
│ 12/11 周五                          第14周    │
├──────────────────────────────┬─────────────────┤
│ 高等数学                      │ 考试            │
│ 08:30 · 教3-201              │ 大学物理        │
│ 大学物理                      │ 12/16 09:00     │
│ 10:25 · 教4-105              │ 教2-101         │
│ 大学英语                      │ ───────────     │
│ 13:50 · 教1-302              │ 假期            │
│ 更新 10:00 · 另 1 门          │ 寒假 1/18 起    │
│                              │ 38 天后         │
└──────────────────────────────┴─────────────────┘
```

## 能力

- 原生 CAS 登录教务（AES-128-CBC 加密口令，与 App 同一套流程），无 WebView、无第三方依赖；
- 同步整学期课表（周次/单双周/节次/教室/教师）与考试安排，缓存到本地 JSON，同步失败不破坏旧数据；
- 每天按 `schedule.times` 推送，内容不变时自动跳过（省电、避免刷屏）；
- 课表有变化（教务调课、补考安排）时立刻重渲染，指纹不变则不动屏幕；
- 寒暑假起点来自「学期最后一个安排」（如 1/15 高数考完即放寒假），法定节假日写在 `holidays.yaml`，两者取最近的；
- 三套字体预设（`card.font`）：`hybrid`（标题粗黑 + 其余点阵，默认）、`pixel`、`sans`；
- `render --html` 可以在浏览器里先看 296×152 的效果，`push --dry-run` 只打印请求体；
- 单文件静态二进制（约 8MB），树莓派 / NAS / 国内 VPS 都能跑；容器里不需要装 tzdata。

## 快速开始

### 1. 在 Dot 侧准备三样东西

1. **把「画板 API」加进设备列表**：Dot App → 设备 → 内容 → 添加内容 → 搜索「画板 API」，放进循环列表（或固定列表）。
   服务只更新这条内容，不会替你创建；
2. **创建 API 密钥**：Dot App → 更多 → API 密钥与 OAuth → 创建（每个账号最多 10 个）；
3. **记下设备序列号**：设备详情页，或填好密钥后跑 `dotd devices`。

### 2. 配置

```bash
cd server
cp config.example.yaml config.yaml
mkdir -p secrets
printf '%s' '教务密码' > secrets/jxfw.pass   # 不要带换行
printf '%s' 'Dot API 密钥' > secrets/dot.key
chmod 600 config.yaml secrets/*.pass secrets/*.key
```

`config.yaml` 里至少填 `jxfw.username`、`dot.device_id`；`holidays.yaml` 只放法定节假日，
寒暑假会自动按学期最后一场考试推算（改完都需重启服务）。

### 3. 三步验证

```bash
go run ./cmd/dotd -config config.yaml render --html card.html   # 看布局（先用缓存或空数据）
go run ./cmd/dotd -config config.yaml sync                      # 真登录一次教务
go run ./cmd/dotd -config config.yaml push --dry-run            # 只渲染，不打扰设备
go run ./cmd/dotd -config config.yaml push                      # 真的推到屏幕
```

`render --html` 生成的 HTML 用浏览器打开即可，宽度就是 296px；它不是设备渲染器（字体是系统的），
但足够判断「内容会不会溢出、主次对不对」。

### 4. 常驻

```bash
go run ./cmd/dotd -config config.yaml run
```

`run` 会：启动时补推 → 每 30 秒检查一次时间段 → 到点推送 → 每 `refresh_hours` 小时同步一次教务。
按 `Ctrl+C` 退出。

登录相关的问题先跑诊断命令，它会逐步打印跳转（票据已脱敏），不打印任何凭据：

```bash
dotd -config config.yaml debug-login
```

## 部署

### 树莓派 / NAS（systemd）

在开发机上交叉编译，拷过去即可（不需要在 Pi 上装 Go）：

```bash
make build-arm64          # 生成 bin/dotd-linux-arm64
scp bin/dotd-linux-arm64 pi@raspberry:/tmp/dotd
ssh pi@raspberry 'sudo install -m 755 /tmp/dotd /opt/gdutdot/dotd'
```

然后：

```bash
sudo mkdir -p /opt/gdutdot/secrets /opt/gdutdot/state /etc/dotd
sudo cp config.example.yaml /opt/gdutdot/config.yaml
sudo cp holidays.yaml /opt/gdutdot/holidays.yaml
sudo install -m 600 /dev/null /etc/dotd/jxfw.pass && sudo editor /etc/dotd/jxfw.pass
sudo install -m 600 /dev/null /etc/dotd/dot.key   && sudo editor /etc/dotd/dot.key
sudo cp deploy/dotd.service /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now dotd
journalctl -u dotd -f
```

`deploy/dotd.service` 用 systemd 的 `LoadCredential` 把密钥挂进 `/run/credentials/`，
配置里用绝对路径引用即可，密码不会出现在 `ps` 或配置文件里：

```yaml
jxfw:
  password_file: "/run/credentials/dotd.service/jxfw.pass"
dot:
  api_key_file: "/run/credentials/dotd.service/dot.key"
```

### 无 sudo 的用户级部署（已验证：树莓派 Debian 13 / aarch64）

如果机器上已经开了 `loginctl enable-linger $USER`，可以用用户级 systemd，全程不需要 sudo：

```bash
make build-arm64 && scp bin/dotd-linux-arm64 pi:~/gdutdot/dotd
# 远端
mkdir -p ~/gdutdot/{state,secrets} ~/.config/systemd/user
cp deploy/dotd.user.service ~/.config/systemd/user/dotd.service
printf '%s' '教务密码' > ~/gdutdot/secrets/jxfw.pass
printf '%s' 'Dot 密钥' > ~/gdutdot/secrets/dot.key
chmod 600 ~/gdutdot/secrets/*
chmod 700 ~/gdutdot/secrets
~/.local/bin/dotd -config ~/gdutdot/config.yaml sync   # 先手动验一次登录
systemctl --user daemon-reload
systemctl --user enable --now dotd
systemctl --user status dotd
```

配置里的 `password_file` / `api_key_file` 用绝对路径。没有 linger 时服务只在你登录期间运行。

单元把 stdout/stderr 同时写进 `~/gdutdot/dotd.log`（普通用户读不到自己的 journal）：

```bash
tail -f ~/gdutdot/dotd.log
```

### VPS（Docker）

```bash
docker build -f deploy/Dockerfile -t gdutdot .
docker run -d --name dotd --restart=always \
  -v "$PWD/config.yaml:/app/config.yaml:ro" \
  -v "$PWD/holidays.yaml:/app/holidays.yaml:ro" \
  -v "$PWD/secrets:/app/secrets:ro" \
  -v "$PWD/state:/app/state" \
  gdutdot -config /app/config.yaml run
```

镜像基于 `distroless/static`，时区数据编译进二进制（`time/tzdata`），容器里不需要额外安装。
只需要出站 443（`dot.mindreset.tech`、`jxfw.gdut.edu.cn`、`authserver.gdut.edu.cn`），不需要开放任何端口。

> 服务**不读** `HTTP(S)_PROXY` 环境变量，默认直连。家里跑着 Clash/VPN 时，环境代理会让教务请求
> 从境外出口回来，被学校 WAF 判成 `403`；需要代理时在配置里显式写 `network.proxy`。

## 数据来源与规则

| 数据 | 来源 | 规则 |
|---|---|---|
| 课表 | `xsgrkbcx!xsAllKbList.action` 的 `var kbxx` | 周次按 `zcs`、节次按 `jcdm2` 展开；同一 ID 去重 |
| 开学日 | `xsgrkbcx!getKbRq.action?zc=1` | 取第 1 周周一；失败时用考试周次反推；再失败用 `jxfw.start_date` |
| 总周数 | 课表里出现过的最大周次（≤30） | 用于「第 N 周 / 学期结束」判定 |
| 考试 | `xsksap!getDataList.action` | `ksrq` + `kssj`（`09:00--11:00`）→ 绝对时间，取最近一场未结束的 |
| 假期 | `holidays.yaml` + 学期收尾 | 寒暑假按「最后一个安排」推算：最后一场考试结束日（没有考试时用最后一次课）；学期代码决定叫寒假还是暑假。法定节假日写在表里，和推算结果比谁先到 |

学期代码按 App 的规则从日期推算（8 月后算新学年第一学期），也可以在配置里写死。

**卡片不会说谎**：页眉永远是完整日期（`12/11 周五`），左下角是本次推送时间，
所以即使某天没推成功，也能一眼看出屏幕上是哪一天的内容。

## 推送行为

- **调度**：每天 `schedule.times` 各推一次；进程在时间段之后启动会补推（`catch_up`）；
  同一时段只推一次，跨天自动清理旧记录；
- **去重**：内容指纹（日期/周次/课程/考试/假期，不含「更新时间」）不变就不发请求；
  指纹还包含 `canvas.LayoutVersion`，改了版面记得把它 +1，否则老屏幕不会自动重绘（或手动 `push --force`）；
- **刷新**：`task_type: loop` 时带 `refreshNow`，设备在线会立刻刷新；固定列表按设备的固定排程显示；
- **限速**：命中 429 会按 `Retry-After` 等待后重试（最多 `max_attempts` 次）；
- **失败**：401/404 立即停止并写入 `state.last_error`，不会无用重试；同步失败时沿用上次缓存继续推。

## 安全

- 服务只需要**读**教务数据、**写**一张卡片，不写回 App、不改设备设置；
- 密码与 Dot 密钥支持环境变量或 0600 文件，日志里不打印任何凭据；
- 建议单独建一个只读用途的 Dot 密钥，泄露时可在 App 里一键删除；
- 这个服务把「学校密码」搬到了常开机器上，这是与 App「不依赖自建服务端」原则的**显式偏离**：
  只建议在自己的树莓派 / NAS / VPS 上给自己用，不要做成多用户托管。

## 故障排查

| 现象 | 原因 / 处理 |
|---|---|
| `该账号需要滑块验证码` | 教务对陌生 IP 要求滑块。先在浏览器登录一次，或换到常用网络；服务无法绕过 |
| `统一认证已通过，但教务未建立会话` | 票据交换没走完或教务要求二次验证；先跑 `dotd debug-login` 看每一跳，再在浏览器登录一次 |
| 登录/同步返回 `403` | 出站走了代理或 VPN。检查 `network.proxy` 是否为空，以及服务进程环境里有没有代理变量 |
| `统一认证页面结构已变化` | 学校改了登录页字段，需要更新 `internal/jxfw/cas.go` |
| `401` | Dot 密钥被删除或复制时多了空格；重新生成并更新 `dot.api_key_file` |
| `404` | 设备序列号不对，或设备列表里还没有「画板 API」内容 |
| 屏幕内容不更新 | 先看 `dotd check` 的「上次推送」与「上次错误」；再看是不是内容指纹没变（真的没变化） |
| 字迹发糊 | 1-bit 屏上描边字体在 10–12px 会糊；确认 `card.font` 为 `hybrid` 或 `pixel`，改完 `push --force` |
| 时间差 8 小时 | 容器时区问题；已内置 tzdata，确认 `timezone: Asia/Shanghai` 且配置被读到 |
| 电池供电时更新慢 | 设备睡眠时内容先存云端，醒来才取；属正常行为，见 Dot 文档「时间机制」 |

## 与 App 的关系

- **App 仍是主入口**：登录、成绩、图书馆、选课、停课/调课、手写课程都还在 App 里；
- **这个服务看不到 App 的本地改动**：手动添加的课程、单周停课/调课、手动日程、墓碑删除都不会同步到这里；
  卡片只反映 jxfw 的原始课表；
- 反过来，服务也不会改写 App 的数据，两边互不影响；
- 如果只想「手机开着就顺手更新一下」，App 内置的卡片快照（`WidgetSnapshotService`）已经覆盖了那个场景。

## 已知限制

- 教务要求验证码/短信验证时，需要人工介入一次；
- 卡片是静态快照，设备端不计算任何数字，所有倒计时都是推送那一刻的值；
- 固定列表（`task_type: fixed`）在 API 里不能携带位置，多条同类型内容时会更新第一条；
- 没有多用户、没有数据库、没有 Web 界面——这三件事如果需要，应该另起一个服务，而不是把它撑大。

## 目录结构

```
server/
├── cmd/dotd/               # CLI：run / sync / push / render / devices / check
├── internal/config/        # YAML + 环境变量，路径解析
├── internal/jxfw/          # CAS 登录、jxfw 接口、解析、同步
├── internal/engine/        # 周次、当日课程、下一场考试、学期结束
├── internal/holiday/       # 校历假期表
├── internal/card/          # 快照 → 卡片视图（截断、倒计时、空状态）
├── internal/canvas/        # 296×152 的 Canvas API 载荷与指纹
├── internal/dot/           # Dot OpenAPI 客户端（429/401/404 分类）
├── internal/service/       # 调度、去重、重试、状态
├── internal/store/         # 缓存与状态文件（原子写）
├── internal/preview/       # HTML 预览
├── deploy/                 # systemd unit、Dockerfile
├── config.example.yaml
└── holidays.yaml
```

开发：

```bash
make test    # go test ./...
make lint    # go vet ./...
make build   # 本机二进制
```
