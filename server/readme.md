# dotd — 工大助手外部推送服务

把工大助手 App 中**当前学期的本地课表**推到 Dot. Quote/0 墨水屏的常驻服务。

Quote/0 是 2.66 吋、296×152、黑白双色的电子墨水屏，内容由 Dot 云端下发，设备只负责渲染一张静态卡片。
它没有定时器、没有脚本、没有局域网接口，所以**「每天准点变一次」这件事必须由外部完成**。手机端做这件事有两个硬伤：
鸿蒙后台定时按应用活跃度限频（2h～48h，甚至禁止），而卡片内容要精确到「今天第几周、距考试几天、距放假几天」。
这个服务就是为了把这件事从手机搬到一台 7×24 的机器上。

服务端**不再登录教务、不保存学校账号密码**：App 在「我的 → 外部推送」通过 HTTPS 或本地私有网络 HTTP 上传当前学期表（手动课程、
单周停课/调课/补课、考试），服务端保存快照后按计划渲染并推送到 Dot。

```
工大助手 App ──HTTPS / 本地 HTTP PUT /v1/timetable──► dotd ──► state/cache.json
                                              │
                    每天 07:00 / 17:00 推送 ──┴──► 卡片渲染 ──► Dot 云端 ──► Quote/0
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

- 接收 App 上传的当前学期表并**全量原子替换**本地快照（单用户、单学期），旧快照在请求无效时不会损坏；
- 保留整学期课程（周次/单双周/节次/教室）与考试安排；手动课程、停课/调课/补课和考试以 App 上传为准；
- 每天按 `schedule.times` 推送，内容不变时自动跳过（省电、避免刷屏）；
- 学期表有变化时立刻重渲染，指纹不变则不动屏幕；变化推送失败会落盘待发送状态，后续 tick 或重启后补偿；
- 寒暑假起点来自「学期最后一个安排」（如 1/15 高数考完即放寒假），法定节假日写在 `holidays.yaml`，两者取最近的；
- 三套字体预设（`card.font`）：`hybrid`（标题粗黑 + 其余点阵，默认）、`pixel`、`sans`；
- `render --html` 可以在浏览器里先看 296×152 的效果，`push --dry-run` 只打印请求体；
- 单文件静态二进制（约 8MB），树莓派 / NAS / 国内 VPS 都能跑；容器里不需要装 tzdata。

## 上传接口

App 只使用一个接口上传当前学期表：

```http
PUT /v1/timetable
Authorization: Bearer <upload.token>
Content-Type: application/json

{"term":"202601","term_label":"2026-2027 第一学期","start_date":"2026-09-07","total_weeks":20,"lessons":[],"exams":[]}
```

- 单用户**全量原子替换**：请求体是完整的一个学期；请求体最大 **2 MiB**，`Content-Type` 必须是 `application/json`；
- 鉴权失败、格式无效或超限返回非 200，保留旧快照；只接受下表列出的字段（未知字段、末尾多余内容拒绝）；
- 成功返回 `200 {"changed": boolean}`（内容是否相对之前变化，相同返回 `false`）；
- 内容变化后交给调度器按卡片内容指纹去重，定时推送（`schedule.times`）与失败补偿保持不变。

请求 JSON 字段：

| 字段 | 约束 |
|---|---|
| `term` | 非空白字符串，学期代码（如 `202601`；末两位 `02` 按暑假命名，否则按寒假命名） |
| `term_label` | 字符串，学期显示名 |
| `start_date` | 有效的 `YYYY-MM-DD`；可非周一，按所在周周一作为第 1 周锚点 |
| `total_weeks` | 整数，`1..53` |
| `lessons` | 必须存在（不能为 `null`），可为空数组；每项见下 |
| `exams` | 必须存在（不能为 `null`），可为空数组；每项见下 |

`lessons[]`：

| 字段 | 约束 |
|---|---|
| `id` | 非空字符串，在 `lessons` 内唯一 |
| `name` | 非空字符串 |
| `room` | 字符串（可为空） |
| `weekday` | 整数，`1..7`（周一为 1） |
| `start_period` | 整数，`1..12` |
| `end_period` | 整数，`1..12`，且不小于 `start_period` |
| `weeks` | 非空数组，元素为 `1..total_weeks` 的整数且不重复 |

`exams[]`：

| 字段 | 约束 |
|---|---|
| `id` | 非空字符串，在 `exams` 内唯一 |
| `course` | 非空字符串 |
| `room` | 字符串（可为空） |
| `start` | RFC3339 时间 |
| `end` | RFC3339 时间，且晚于 `start` |

示例：

```json
{
  "term": "202601",
  "term_label": "2026-2027 第一学期",
  "start_date": "2026-09-07",
  "total_weeks": 20,
  "lessons": [
    {
      "id": "manual-1",
      "name": "高等数学",
      "room": "教3-201",
      "weekday": 1,
      "start_period": 1,
      "end_period": 2,
      "weeks": [1, 2, 3, 4, 5, 6, 7, 8]
    }
  ],
  "exams": [
    {
      "id": "exam-1",
      "course": "大学物理",
      "room": "教2-101",
      "start": "2026-12-16T09:00:00+08:00",
      "end": "2026-12-16T11:00:00+08:00"
    }
  ]
}
```

本地验证（服务只监听回环地址时）：

```bash
curl -sS -X PUT http://127.0.0.1:8787/v1/timetable \
  -H "Authorization: Bearer $(cat secrets/upload.token)" \
  -H "Content-Type: application/json" \
  --data-binary @timetable.json
```

### 令牌与访问地址

- `upload.token` / `upload.token_file`（或环境变量 `DOTD_UPLOAD_TOKEN`）至少 **16 位可见 ASCII 字符，且不能包含空白**；
  建议直接用 `openssl rand -hex 32` 生成 64 位十六进制令牌；
- 令牌只通过 `Authorization: Bearer` 发送，不要放进 URL、日志或仓库；文件权限建议 `0600`；
- `upload.listen` 默认 `127.0.0.1:8787`（可用 `DOTD_UPLOAD_LISTEN` 覆盖），默认只监听回环，由同机 HTTPS 反向代理转发。
  **不要把 8787 直接暴露到公网**；
- 手机经私有组网直连时，把 `upload.listen` 或 `DOTD_UPLOAD_LISTEN` 改为本机在该组网的**具体地址**，例如
  `10.144.144.5:8787`，只绑定该地址而不是 `0.0.0.0`；App 根地址相应填 `http://10.144.144.5:8787`（按实际地址替换）。
  宿主机需确实拥有该地址，并用防火墙仅允许可信私有网络访问 8787；HTTP 为明文传输，令牌和课表可能被同网络他人截获，
  仅限可信私有网络使用，否则请走 HTTPS 反向代理；
- App 根地址支持 HTTPS，也支持仅限本机/私有网络的本地 HTTP：`http://` 的主机只能是 `localhost`、`127.0.0.0/8`、`[::1]`
  或 RFC1918 私有 IPv4（`10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16`，含 `10.144.144.x`），公网地址仍强制 HTTPS。
  地址可带路径，末尾斜杠自动忽略；不能含账号、查询串或片段，也不要直接写 `/v1/timetable`；令牌同样必填；
- 公网 HTTPS 反向代理示例（Caddy 自动 HTTPS）：

```caddy
dot.example.com {
    reverse_proxy 127.0.0.1:8787
}
```

Nginx 示例（证书路径按实际替换）：

```nginx
server {
    listen 443 ssl;
    server_name dot.example.com;
    ssl_certificate     /etc/letsencrypt/live/dot.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/dot.example.com/privkey.pem;
    client_max_body_size 2m;

    location / {
        proxy_pass http://127.0.0.1:8787;
        proxy_set_header Host $host;
        proxy_set_header Authorization $http_authorization;
    }
}
```

公网 HTTPS 部署只需放行 443（反向代理），8787 保持在 `127.0.0.1`；仅私有网络直连时按上文只绑定指定组网地址，仍不要向公网开放 8787。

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
printf '%s' "$(openssl rand -hex 32)" > secrets/upload.token
printf '%s' 'Dot API 密钥' > secrets/dot.key
chmod 600 config.yaml secrets/upload.token secrets/dot.key
```

`config.yaml` 中至少填 `dot.device_id`，并配置上传令牌（`upload.listen` 默认即 `127.0.0.1:8787`）：

```yaml
upload:
  listen: "127.0.0.1:8787"          # 也可用 DOTD_UPLOAD_LISTEN
  token: ""                         # 也可用 DOTD_UPLOAD_TOKEN；建议留空改用 token_file
  token_file: "./secrets/upload.token"

dot:
  device_id: "QT0-XXXXXXXX"
  api_key_file: "./secrets/dot.key"
```

`upload.token` 与 `upload.token_file` 二选一（文件末尾换行会被去掉）；`DOTD_UPLOAD_TOKEN` 会覆盖配置里的
`upload.token` 并忽略 `token_file`。`holidays.yaml` 只放法定节假日，寒暑假按上传的学期表自动推算
（改完配置需重启服务）。默认只监听回环；手机经私有组网直连时按「令牌与访问地址」改为指定组网地址（不要写 `0.0.0.0`）。**新版不再有 `jxfw` 配置块，也不要再配置 `GDUT_USERNAME` / `GDUT_PASSWORD`。**

### 3. 启动并上传验证

先在终端 A 启动常驻进程（监听 `upload.listen`，默认 `127.0.0.1:8787`）：

```bash
go run ./cmd/dotd -config config.yaml run
```

再在终端 B 上传学期表（App「我的 → 外部推送」填服务根地址和令牌后开启保存，或本地用上面的 `curl`），然后验证：

```bash
go run ./cmd/dotd -config config.yaml check                  # 检查配置、缓存与上次推送状态
go run ./cmd/dotd -config config.yaml render --html card.html  # 看 296×152 布局
go run ./cmd/dotd -config config.yaml push --dry-run         # 只渲染，不打扰设备
go run ./cmd/dotd -config config.yaml push                   # 真的推到屏幕（也可加 --force）
```

> `run` 运行期间上传内容有变化时，调度器会按内容去重并**可能立即推送到真机**；只想先看布局时先用
> `render`/`push --dry-run`。`render --html` 的 HTML 宽度是 296px，不是设备渲染器但足够检查溢出与主次。
> `push` 只用本地缓存（不再同步教务），`--dry-run` 不请求 Dot、不改状态，`--force` 忽略指纹强制推送。

### 4. 常驻

`run` 即常驻入口：同时启动上传 HTTP 服务（`upload.listen`，默认 `127.0.0.1:8787`）和调度循环；上传变化只触发按内容去重的检查/推送，不改动 `schedule.times` 的定时计划，细节见「推送行为」。按 `Ctrl+C` 退出。

## 部署

### 树莓派 / NAS（systemd）

在开发机上交叉编译，拷过去即可（不需要在 Pi 上装 Go）：

```bash
make build-arm64          # 生成 bin/dotd-linux-arm64
scp bin/dotd-linux-arm64 pi@raspberry:/tmp/dotd
ssh pi@raspberry 'sudo install -m 755 /tmp/dotd /opt/gdutdot/dotd'
```

然后创建运行用户、目录与凭据（`state` 必须归 `dotd` 可写；配置文件归 `dotd` 可读），再启动：

```bash
id dotd >/dev/null 2>&1 || sudo useradd --system --home-dir /opt/gdutdot --shell /usr/sbin/nologin dotd
sudo install -d -o root -g dotd -m 750 /opt/gdutdot /opt/gdutdot/secrets
sudo install -d -o dotd -g dotd -m 700 /opt/gdutdot/state
sudo install -d -o root -g root -m 700 /etc/dotd
sudo install -o root -g dotd -m 640 config.example.yaml /opt/gdutdot/config.yaml
sudo install -o root -g dotd -m 644 holidays.yaml /opt/gdutdot/holidays.yaml
sudo sh -c 'umask 077; printf "%s" "$(openssl rand -hex 32)" > /etc/dotd/upload.token'
sudo install -m 600 /dev/null /etc/dotd/dot.key && sudo editor /etc/dotd/dot.key
sudo cp deploy/dotd.service /etc/systemd/system/
```

编辑 `/opt/gdutdot/config.yaml`（`sudo -e` 保留 `root:dotd 640`），填好 `dot.device_id` 并把凭据路径指向
systemd 凭据目录（`deploy/dotd.service` 已用 `LoadCredential` 挂载）：

```ini
LoadCredential=upload.token:/etc/dotd/upload.token
LoadCredential=dot.key:/etc/dotd/dot.key
```

```yaml
upload:
  token_file: "/run/credentials/dotd.service/upload.token"
dot:
  api_key_file: "/run/credentials/dotd.service/dot.key"
```

确认用户、目录权限、`state` 可写且凭据文件存在后再启动：

```bash
sudo systemctl daemon-reload && sudo systemctl enable --now dotd
journalctl -u dotd -f
```

同机反向代理负责 HTTPS（见上文），`upload.listen` 保持默认 `127.0.0.1:8787` 即可；手机直连私有组网时见「令牌与访问地址」。迁移时保留旧
`state/` 并确认仍归 `dotd:dotd` 可写。

### 无 sudo 的用户级部署

如果机器上已经开了 `loginctl enable-linger $USER`，可以用用户级 systemd，全程不需要 sudo。以下是首次部署步骤；升级时保留现有配置、凭据和状态。

在本机仓库的 `server/` 目录执行，将 `pi@raspberry` 换成树莓派的实际 SSH 地址：

```bash
make build-arm64
ssh pi@raspberry 'mkdir -p ~/gdutdot'
scp bin/dotd-linux-arm64 pi@raspberry:~/gdutdot/dotd
scp config.example.yaml holidays.yaml deploy/dotd.user.service pi@raspberry:~/gdutdot/
ssh pi@raspberry
```

接下来在树莓派上执行，不需要在树莓派上克隆仓库：

```bash
cd ~/gdutdot
mkdir -p state secrets ~/.config/systemd/user
chmod 700 state secrets
install -m 600 config.example.yaml config.yaml
install -m 644 dotd.user.service ~/.config/systemd/user/dotd.service
(umask 077; openssl rand -hex 32 > secrets/upload.token)
install -m 600 /dev/null secrets/dot.key
editor secrets/dot.key   # 填入 Dot App 的 API 密钥
editor config.yaml      # 填入 dot.device_id，保留模板中的相对凭据路径
```

配置完成后先检查，确认通过再启动服务：

```bash
~/gdutdot/dotd -config ~/gdutdot/config.yaml check &&
  systemctl --user daemon-reload &&
  systemctl --user enable --now dotd &&
  systemctl --user status dotd
```

配置里的 `upload.token_file` / `dot.api_key_file` 用绝对路径（或用相对配置文件目录的 `./secrets/...`）。
没有 linger 时服务只在你登录期间运行。用户级单元把 stdout/stderr 同时写进 `~/gdutdot/dotd.log`
（普通用户读不到自己的 journal）：

```bash
tail -f ~/gdutdot/dotd.log
```

### VPS（Docker）

镜像以 distroless nonroot 运行；按普通用户准备文件，并让容器使用宿主机 UID/GID，避免挂载的 `0600` 配置读不到或 `state` 写不进：

```bash
cd server
cp config.example.yaml config.yaml   # 填 dot.device_id 与 upload.token_file: "./secrets/upload.token"
mkdir -p secrets state
printf '%s' "$(openssl rand -hex 32)" > secrets/upload.token
printf '%s' 'Dot 密钥' > secrets/dot.key
chmod 600 config.yaml secrets/upload.token secrets/dot.key
chmod 700 secrets state

# 普通用户执行，不要 sudo；--user 保证容器 UID/GID 与宿主机目录属主一致
docker build -f deploy/Dockerfile -t gdutdot .
docker run -d --name dotd --restart=always \
  --user "$(id -u):$(id -g)" \
  -p 127.0.0.1:8787:8787 \
  -e DOTD_UPLOAD_LISTEN=0.0.0.0:8787 \
  -v "$PWD/config.yaml:/app/config.yaml:ro" \
  -v "$PWD/holidays.yaml:/app/holidays.yaml:ro" \
  -v "$PWD/secrets:/app/secrets:ro" \
  -v "$PWD/state:/app/state" \
  gdutdot -config /app/config.yaml run
```

默认的 `-p 127.0.0.1:8787:8787` 只把端口发布到宿主机回环，供同机反向代理访问，手机无法直连。若手机经私有组网直连，只改宿主机侧映射地址（按实际组网 IP 替换），容器内监听保持不变：

```diff
-  -p 127.0.0.1:8787:8787 \
+  -p 10.144.144.5:8787:8787 \
   -e DOTD_UPLOAD_LISTEN=0.0.0.0:8787 \
```

仅绑定该组网地址并用防火墙限制可信私有网络访问；App 根地址填 `http://10.144.144.5:8787`，地址规则与明文风险见「令牌与访问地址」。

若文件/目录已由 root 创建，先 `sudo chown -R "$(id -u):$(id -g)" config.yaml holidays.yaml secrets state`。

- **公网 HTTPS 反代部署只向宿主机回环暴露端口**：`-p 127.0.0.1:8787:8787`，不要写成 `-p 8787:8787`；公网只暴露反代的 443；手机直连私有组网时按上面的示例仅映射指定组网 IP；
- 容器内必须显式监听 `0.0.0.0:8787`（示例已用 `DOTD_UPLOAD_LISTEN=0.0.0.0:8787`，或写进 `upload.listen`），
  否则默认的 `127.0.0.1` 在容器内无法被端口映射访问；宿主机侧只绑定 `127.0.0.1` 或指定组网 IP，不要向公网开放 8787；
- 密钥优先用只读挂载的 `./secrets/upload.token`（`config.yaml` 写 `upload.token_file: "./secrets/upload.token"`）；
  若使用 `DOTD_UPLOAD_TOKEN` 请走 `--env-file`，不要留在 shell 历史里；
- 镜像基于 `distroless/static`，时区数据编译进二进制（`time/tzdata`），容器里不需要额外安装；
- 出站需能访问 `dot.mindreset.tech` 的 TCP 443（另需 DNS 解析），不需要再访问学校域名；公网 HTTPS 反代部署时宿主机入站只需对公网开放 443，8787 仅绑定 `127.0.0.1`；私有组网直连时只绑定指定组网 IP，不要向公网开放。

> 服务**不读** `HTTP(S)_PROXY` 环境变量，默认直连。需要代理时在配置里显式写 `network.proxy`。

### 从旧版（服务端登录教务）迁移

旧版会在服务器保存教务账号密码并定时登录 jxfw。升级到本版本后服务端不再访问教务，迁移时清理旧凭据即可：

1. 停止服务：`sudo systemctl stop dotd`（用户级为 `systemctl --user stop dotd`）；
2. 删除旧教务凭据与配置：
   - 删除 `/etc/dotd/jxfw.pass`、`/opt/gdutdot/secrets/jxfw.pass`（或旧版 `secrets/jxfw.pass`）；
   - 从 `config.yaml` 删除整个 `jxfw:` 配置块（`username`、`password`、`password_file`、`term`、`start_date`、`refresh_hours`）；
   - 删除环境/单元里的 `GDUT_USERNAME`、`GDUT_PASSWORD`、`GDUT_TERM`；
   - 用户级部署删除 `~/gdutdot/secrets/jxfw.pass` 并清理同样的 `jxfw:` 配置/环境变量；
3. 修改 systemd 单元（`/etc/systemd/system/dotd.service`）：

   ```diff
   -LoadCredential=jxfw.pass:/etc/dotd/jxfw.pass
   +LoadCredential=upload.token:/etc/dotd/upload.token
    LoadCredential=dot.key:/etc/dotd/dot.key
   ```

   按上文生成 `/etc/dotd/upload.token`（`0600`，无空白）并确认 `/opt/gdutdot/state` 仍归 `dotd:dotd` 可写：
   `sudo chown -R dotd:dotd /opt/gdutdot/state`。

   在 `config.yaml` 增加 `upload` 块（`listen` 默认 `127.0.0.1:8787`，systemd 下用
   `token_file: "/run/credentials/dotd.service/upload.token"`），`dot`/`card`/`schedule`/`holidays`/`state`/`network`
   配置可原样保留；
4. **沿用旧 `state/cache.json`**：新版本可在磁盘上兼容读取旧快照，无需删除；旧缓存可继续用于 `render`/`push`，等 App 上传后再原子替换。
   旧版缓存 JSON **不能原样作为 `PUT /v1/timetable` 请求体**（旧字段/未知字段会被拒绝），需由 App 或按本页格式重新生成后上传。
   `state/state.json` 中的指纹、时段和待发送状态也可保留，避免重复推送；
5. 启动并检查：

   ```bash
   sudo systemctl daemon-reload
   sudo systemctl start dotd
   journalctl -u dotd -f
   /opt/gdutdot/dotd -config /opt/gdutdot/config.yaml check
   ```

   然后在 App「我的 → 外部推送」填写新的服务根地址（HTTPS 或本地私有 HTTP）与上面的令牌，开启并保存（立即上传一次）。
   Docker 旧部署同理：删除 secrets 里的 `jxfw.pass`，更新挂载的 `config.yaml`（去掉 `jxfw`，加 `upload`），
   保留 `state/` 卷，并按上面的端口映射重新启动容器（公网反代用 `127.0.0.1`，私有组网直连用指定组网 IP）；旧命令里的 `GDUT_*` 环境变量一并移除。

## 数据来源与规则

| 数据 | 规则 |
|---|---|
| 课表 | 按 `weekday`、`start_period..end_period`、`weeks` 展开当日课程；节次时间与 App 默认一致（1–12 节） |
| 学期 | 第 1 周按 `start_date` 所在周的周一计算；`total_weeks` 判定「第 N 周 / 学期结束」 |
| 考试 | 取最近一场未结束的考试，`exams` 可为空 |
| 假期 | 寒暑假按「最后一个安排」推算：最后一场考试结束日（没有考试时用最后一次课）；`term` 末两位 `02` 叫暑假，否则叫寒假。法定节假日写在 `holidays.yaml` 里，和推算结果比谁先到 |

请求是单用户全量学期表，服务端不做合并/增量推断。

### 墨水屏排版

- Go 端生成 `windowData`，设备显示静态快照。倒计时按推送时刻计算，页眉保留日期（`12/11 周五`），左下角显示推送时间，便于识别过期内容。
- 296×152 画布的 `layoutFull` 使用 `p-0`，只在根节点设置内边距。外层内边距与根节点 `h-full` 叠加会导致底部文字溢出。
- 默认 `hybrid` 用 16px 粗体突出课程名，小字用 `pixel-12-zpix`。大号中文点阵用 `pixel-16-unifont`，避免 `text-pixel-16` 的中文字形问题。小字号用空格分隔，防止中点糊成黑块。

## 推送行为

- **调度**：每天 `schedule.times` 各推一次；进程在时间段之后启动会补推（`catch_up`）；
  设置 `catch_up: false` 时只跳过启动时已过的时段，同进程后续 tick 不会再把它们当成到期任务，未来时段和次日时段照常，运行中失败的时段仍会重试；
  同一时段只推一次，跨天自动清理旧记录；上传变化不会取消或打乱定时推送；
- **变化补偿**：学期表变化触发的推送会先持久化待发送标记；推送到设备成功或内容指纹未变跳过后清除，失败则保留并在后续 tick、缓存命中或进程重启后补偿；
- **状态落盘**：远端推送成功但状态文件写盘失败会返回/暴露错误，进程内仍记住已确认指纹与时段并优先补写，避免重复推送；DryRun 不请求远端也不改写状态；
- **去重**：内容指纹（日期/周次/课程/考试/假期，不含「更新时间」）不变就不发请求；
  指纹还包含 `canvas.LayoutVersion`，改了版面记得把它 +1，否则老屏幕不会自动重绘（或手动 `push --force`）；
- **刷新**：`task_type: loop` 时带 `refreshNow`，设备在线会立刻刷新；固定列表按设备的固定排程显示；
- **限速**：命中 429 会按 `Retry-After` 等待后重试（最多 `max_attempts` 次）；
- **失败**：401/404 立即停止并写入 `state.last_error`，不会无用重试；上传校验失败保留旧学期表，缓存继续可用。

## 安全

- 服务只接收上传的课表并**写**一张 Dot 卡片，不登录教务、不写回 App、不改设备设置；
- 不保存学校密码；只需保管上传令牌与 Dot API 密钥（0600 文件 / 环境变量 / systemd `LoadCredential`），日志不打印；
- 上传接口默认只监听 `127.0.0.1:8787`，通过 HTTPS 反向代理供 App 访问；手机经私有组网直连时可只绑定指定组网地址（见「令牌与访问地址」），不要把 8787 暴露到公网；
- 建议为该服务单独创建具备画板写入权限的 Dot API 密钥，泄露时可在 App 里一键删除；仅单用户自托管，不要做多用户托管。

## 故障排查

| 现象 | 原因 / 处理 |
|---|---|
| 启动报 `缺少 upload token` / `至少需要 16 个...` | 配置 `upload.token` / `upload.token_file` / `DOTD_UPLOAD_TOKEN`，按「令牌与访问地址」检查长度与字符 |
| 上传返回 `401` | 令牌不匹配或缺少 `Authorization: Bearer <token>`；检查 App 里填的令牌与服务端文件/环境变量一致 |
| 上传返回非 200 | 对照「上传接口」检查 `PUT /v1/timetable`、`Content-Type: application/json`、≤2MiB、必填数组与字段约束 |
| 连接被拒绝 / 反代 502 | 服务未启动，或反代指向的 `127.0.0.1:8787` 与 `upload.listen` 不一致；手机直连时需按「令牌与访问地址」绑定指定组网地址，并检查宿主机端口映射（Docker 示例见「VPS（Docker）」）与防火墙；容器内需监听 `0.0.0.0:8787` |
| App 提示服务地址无效 | 本地 HTTP 仅允许本机/私有网络地址，公网地址必须用 HTTPS（规则见「令牌与访问地址」）；检查是否含账号、查询串、片段或直接写了 `/v1/timetable` |
| `dotd check` 显示「尚未上传学期表」 | 尚未配置/启用 App 的外部推送；在 App 开启保存，或本地用 curl 上传一份合法学期表 |
| 上传成功但屏幕不更新 | 先看 `dotd check` 的「上次推送」与「上次错误」；可能内容指纹未变（真的没变化），或用 `--force` 仅重推当前缓存 |
| `401`（推送到 Dot） | Dot 密钥被删除或文件带多余空白；重新生成并更新 `dot.api_key_file` |
| `404`（推送到 Dot） | 设备序列号不对，或设备列表里还没有「画板 API」内容 |
| 字迹发糊 | 1-bit 屏上描边字体在 10–12px 会糊；确认 `card.font` 为 `hybrid` 或 `pixel`，改完 `push --force` |
| 时间差 8 小时 | 容器时区问题；已内置 tzdata，确认 `timezone: Asia/Shanghai` 且配置被读到 |
| 电池供电时更新慢 | 设备睡眠时内容先存云端，醒来才取；属正常行为，见 Dot 文档「时间机制」 |

## 与 App 的关系

- **App 是唯一数据源**：登录、成绩、图书馆、选课、停课/调课、手写课程都还在 App 里；
  服务端只保存 App 上传的**当前学期**表，内容包含手动课程、停课/调课/补课与考试，
  **不包含**其它普通日程、备注、教务账号密码/Cookie/Token；
- **客户端入口与触发**：「我的 → 外部推送」默认关闭；填写服务根地址和令牌（令牌独立保存于系统 Asset Store）；根地址支持 HTTPS 及本地私有网络 HTTP，规则与明文风险见「令牌与访问地址」；
  启用并保存时立即上传一次，支持手动重传；App 启动、本地课表变化、后台同步后会自动去重上传本地当前学期；
  相同内容不重复传输，失败不破坏服务端旧缓存；关闭开关或清除配置只停止手机上传，服务端仍会按已存表定时推送；
- 服务端不会改写 App 的数据，两边互不影响；
- 服务端无法主动读取教务；教务课表变动需要 App 先同步到本地，再由 App 上传到服务端；
- 如果只想「手机开着就顺手更新一下」，App 内置的卡片快照（`WidgetSnapshotService`）已经覆盖了那个场景。

## 已知限制

- 服务端不登录教务、**不会主动抓取**学校课表；App 未上传或上传失败时保留上一份快照（旧 `cache.json` 仅可在磁盘沿用）；
- 只支持单用户、单 token；没有多用户、数据库和 Web 界面；
- 卡片是静态快照，倒计时都是推送那一刻的值；固定列表（`task_type: fixed`）多条同类型内容时只更新第一条；
- 服务默认 HTTP 仅监听回环；手机经私有组网直连时改为仅绑定指定组网地址（不要用 `0.0.0.0`），公网访问必须自行配置 HTTPS 反向代理，客户端对公网地址仍强制 HTTPS；地址规则与明文风险见「令牌与访问地址」；

## 目录结构

```
server/
├── cmd/dotd/               # CLI：run / push / render / devices / check
├── internal/config/        # YAML + 环境变量，upload token 校验、路径解析
├── internal/engine/        # 周次、当日课程、下一场考试、学期结束
├── internal/holiday/       # 校历假期表
├── internal/card/          # 快照 → 卡片视图（截断、倒计时、空状态）
├── internal/canvas/        # 296×152 的 Canvas API 载荷与指纹
├── internal/dot/           # Dot OpenAPI 客户端（429/401/404 分类）
├── internal/service/       # 调度、去重、重试、状态与上传接口
├── internal/store/         # 缓存与状态文件（原子写）
├── internal/preview/       # HTML 预览
├── deploy/                 # systemd unit、Dockerfile
├── config.example.yaml
└── holidays.yaml
```

## 离线检查

```bash
cd server
go test ./...                # 配置/令牌、推送状态与调度测试，不访问真实教务或 Dot
go test -count=1 -race ./...
go vet ./...
gofmt -l .                   # 应无输出
```

另见 [App 离线测试](../entry/src/test/readme.md)和[发版验收](../agent.md#发版验收)。

开发：

```bash
make test    # go test ./...
make lint    # go vet ./...
make build   # 本机二进制
```
