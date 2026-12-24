# 工大助手开发与发版

[构建与签名](readme.md#构建与签名) · [接口文档](readme.md#开发文档) · [设计规范](docs/design.md) · [隐私说明](docs/privacy.md) · [离线测试](entry/src/test/readme.md) · [发版验收](#发版验收)

应用包名为 `com.gduthelper.app`，版本由 [AppScope/app.json5](AppScope/app.json5) 管理，兼容版本见 [build-profile.json5](build-profile.json5)。应用以本地数据为准。网络异常时保留已有记录，导入前先预览，确认后再写库。测试账号、样例和演示数据不得进入正式包。

## 工程结构

客户端使用 ArkTS、ArkUI 和 HDS，主要代码位于 [entry/src/main/ets/](entry/src/main/ets/)。

| 目录 | 职责 |
|---|---|
| `ability/`、`auto/`、`card/` | `EntryAbility` 恢复主题与前台状态，`AutoSyncAbility` 执行 WorkScheduler 任务，卡片扩展读取快照 |
| `pages/`、`components/`、`common/` | `Index` 管理导航与五个 Tab，组件和公共工具维护主题、标题栏、渲染键和标识符校验 |
| `data/`、`domain/` | `Database` 管理 RDB，`TimetableRepository` 读写课表，`TimetableEngine` 展开周次与冲突，`AgendaEngine` 汇总日程 |
| `services/` | 按业务拆分网络客户端、解析器、同步、导入导出、通知与系统集成。页面通过服务访问外部接口 |
| `state/` | 课表与选课状态、外观和显示设置，通过 AppStorage 等机制驱动刷新 |
| [resources/](entry/src/main/resources/) | 本地化文案、图标、卡片配置 |
| [server/](server/readme.md) | 可选的 Go 常驻服务，接收手机上传的当前学期表、定时生成并推送 Dot 卡片 |

## 数据与事务

[Database.ets](entry/src/main/ets/data/Database.ets) 管理 `gdut_helper.db`，当前 schema 为 v5。

| 表 | 约束 |
|---|---|
| `semesters`、`periods` | 学期代码、开学日、总周数、当前学期与每学期 1–12 节时间 |
| `courses` | 来源为手动 `MANUAL`、教务 `IMPORT` 或文件 `XLSX`。教务 ID 用 `jxfw:<term>:<kcrwdm>-<weekday>-<start>-<end>`，保留时段以区分同一任务的多次上课 |
| `course_exceptions`、`course_tombstones` | 单周停调课区分 `MANUAL` 和 `SYNC`。用户删除导入课程后写墓碑，避免同步时复活 |
| `events` | 日程与考试按 `external_id` 去重 |
| `selection_task`、`selection_queue`、`selection_logs` | 单行任务 `id=1`，队列按 `kcrwdm` 去重，数据库保留最近 600 条日志 |

- 打开数据库失败后清除 `opening` Promise，允许进程内重试。迁移先查 `PRAGMA table_info` 再补列，建表用 `IF NOT EXISTS`。新增迁移应同步提升 RDB 与备份 schema，并保留旧版本读取路径。
- 网络请求、预览和差异计算放在事务外。批量写入用 `Database.transaction`，所有仓储方法共享同一个 `tx`，失败整批回滚并保留原始错误。`ensureSemesterForTerm`、`createSemester`、`setCurrentSemester` 单独调用时自行开启事务。
- 提交后才更新偏好、缓存、系统日历、提醒、卡片及远端镜像。附属步骤失败时保留已提交数据。恢复和清空通过 `committed/complete/failures` 返回进度，只重试失败步骤。

## 教务与课表

### 登录与同步

原生 CAS 使用系统 Asset Store 中的 `gdut_helper_jxfw_account`。姓名从 `xjkpxx` 或欢迎页读取，失败时可手动编辑。只读请求在会话失效时最多恢复一次，写请求不得因重新登录而自动重放。端点、认证跳转、成绩单兜底和选课执行规则见[校园接口](docs/api_exploration.md)。

| 操作 | 必须保留的行为 |
|---|---|
| 全量同步 | `preview` 不写库。课表缺少 `kbxx`、关键字段无效或有效课程为零时中止。`apply` 在同一事务内创建或切换学期、复核学期代码、更新课程和考试、写入开学日及总周数。重复同步应幂等 |
| 考试更新 | 仅完整快照允许清理当前学期 `jxfw-exam:<term>:` 记录。合法空表可清理，错误信封、分页不全、重复项或时间无效时保留旧考试并警告。保护手动、ICS 和其他学期记录 |
| 按周同步 | 按课程名、星期和节次匹配，在同一事务内重建该周 `SYNC` 例外并更新授课内容，保留手动停调课 |
| 授课内容 | 全量同步读取第 1 周开学日和实际有课周。`sknrjj` 优先精确匹配，可回退到节次重叠或唯一同名课程。教务课程在 `content` 中按周隔离，编辑只改当周，缺失时显示「教务未提供」。旧版无周次的值建议全量重取。手动与 XLSX 课程继续使用课程级内容 |

### 日历与界面刷新

- 展示名可去掉末尾班级序号，存储名保持原样，确保同步匹配稳定。课程颜色按名称排序分配 12 色。
- 日历用 `AgendaIndex.forCalendarDate`，课程限教学周，考试与普通事件按 UTC 业务日期显示，学期外仍可见。系统日历、提醒和 ICS 导出沿用 `forDate` 的学期范围。
- 快照更新时递增 `markerRevision`，使索引和选中日缓存失效。月视图、周视图的 `ForEach` 键包含修订号、日期及选中状态，确保同条数更新和换日后标记与列表一致。课程和日程列表使用 `RenderKey.contentSignature()` 跟踪名称、地点、教师、节次、颜色及结束状态。
- 异步指标用独立组件的 `@Prop` 更新。多参数 `@Builder` 按值传递，可能一直显示 `--`。HDS 标题栏每次下发 `menu`，无操作时传空数组，防止扫码按钮残留到其他 Tab。控件放在标题栏菜单槽内，避免材质覆盖。

## 数据迁移

### JSON 备份与清空

1. 先校验原始正文，再迁移补默认值。v2 必须有 SHA-256 校验和，仅接受 schema 4、5。v1 可无校验和。v1 和 v2/schema 4 使用不含选课字段的旧正文，若携带选课字段应拒绝。v2/schema 5 将任务和队列纳入校验。参见[兼容样例](entry/src/test/readme.md#备份兼容样例)。
2. 恢复前预览。恢复或清空在同一事务内处理课表、异常、事件、墓碑及选课数据。事务失败时不执行附属步骤。
3. 恢复后应用偏好与成绩、体测缓存，空值也覆盖旧缓存。按开关重新同步系统日历与提醒。清空时清理成绩、体测、空教室缓存、卡片快照及已写入的事件与提醒，保留登录账号、外观、显示偏好和权限状态。

### ICS 与 XLSX

预览时做批内去重。确认后在单一事务内复核学期、检查批内与库内重复，再写入全部记录。

- **ICS** 按 UID 去重，跳过 `STATUS:CANCELLED`，支持折行、`DURATION` 和全天事件。嵌套组件不得覆盖外层字段。浮动时间与上海时区保留墙钟时间，UTC 和已知 TZID 转为上海时间，未知 TZID 跳过并警告。新记录标记为 `ICS`，历史 `IMPORT` 记录保持原样。导出展开当前学期的课程、考试与日程，使用 `Asia/Shanghai` 和 `VALARM`。
- **XLSX** 解压后解析共享字符串与工作表，识别课程名、星期、节次、周次、教室和教师，处理单双周、区间与连续节次。限制源文件 15 MB、解压 XML 20 MB、5000 行。无效周次跳过并警告。普通课程来源为 `XLSX`，独立于教务清理。勤工俭学排班另存为 `shift:` 前缀的手动课程。

## 系统集成

### 日历、提醒与桌面卡片

系统日历与代理提醒按业务键、内容指纹和系统 ID 增量更新，启用、刷新和清空串行执行。无变化时不写系统，内容变化时原地更新。映射读取失败或损坏时停止操作，失败项保留旧映射供下次重试。

- **系统日历** 写入未来 21 天、最多 80 条事件。课程键用课程 ID 与周次，避免 `exceptionId` 重建造成重复。日程用事件 ID。备注包含 `地点 · 教师 · GDUT Helper`。仅接管或删除带应用标记的事件，先补新增再删旧。`filesDir/calendar_sync_state.json` 采用临时文件替换，旧 `calendar_event_ids` 按 `legacy:<id>` 与指纹接管，保存成功后再清旧键。
- **代理提醒** 课程提前 10 分钟，考试提前 30 分钟，最多 24 条。`reminder_map` v2 保存业务键哈希、系统 ID、指纹和触发时间，兼容旧 `reminder_ids`。先取消过期项，再发布新增项。30 秒内触发且无有效旧提醒时跳过。`1700003` 表示提醒已消失，可补发。权限失败时回滚开关并提示改用系统日历。即时通知由 `LocalNotificationService` 独立处理。
- **桌面卡片** 今日课程、下一节课和本周课表通过 `filesDir/widget_today.json` 跨进程共享快照。卡片使用 `@LocalStorageProp`，`TodayCardAbility.onUpdateForm` 重新生成快照。

### 校园服务与外部同步

- 空教室查询按请求序号丢弃迟到响应。没有该日占用缓存且网络失败时显示「占用数据不可用」，禁止把未加载的教室列为空闲。
- 「我的」扫码调用 `scanBarcode.startScanForResult()`，无需相机权限。`Identifiers.ets` 识别 URL 和 ISBN-10/13，分别打开浏览器或[馆藏检索](docs/library_api.md)。其他文本需用户选择复制、搜索或取消。
- [门户卡片](docs/portal_data.md)与[电费查询](docs/electricity.md)的余额只在内存中展示。凭据、会话和验证码不得写入日志或备份。各类缓存的保存位置、账号隔离与清除条件见[隐私说明](docs/privacy.md)。
- [CalDAV](docs/caldav.md) 由用户手动推送或全量同步成功后触发。可选的 [dotd](server/readme.md) 只接收手机上传的当前学期表，部署、令牌和服务端补偿机制由服务端文档维护。

## 发版验收

以下是 `1.2.3 / 1002003` 的历史记录。复测时先运行 [App 双时区离线套件](entry/src/test/readme.md)和 [Go 离线检查](server/readme.md#离线检查)，再按[构建与签名](readme.md#构建与签名)验证产物。历史通过记录不能替代当前版本的测试结果。

### 已完成

- [x] 应用名、版本、Logo、关于页、QQ群 `1103357499`、AGPL-3.0 与隐私说明已核对，移除演示课程、自检页和测试文案。已构建 Debug，发布未签名 HAP 与 Linux 服务端二进制。
- [x] 双时区离线回归通过。Mate 80 Pro Max 模拟器验证基础页面、日历标记、ICS 导入、JSON 导出与恢复、清空数据。
- [x] SGT-AL10 真机验证登录、全量同步、重复同步零变更、重启后登录、课表、空教室、系统日历与今日卡片。
- [x] 真机验证扫码分流、馆藏检索与书目详情、电费开关与跨校区回退、校园数据刷新、Radicale 单事件增删改与清空。

### 待验证

- [ ] 真机验证迁移中断后重试、切换学期、按周同步、异常快照保护、空教室缓存未命中，以及导入、恢复和清空的事务回滚。
- [ ] 验证 v1、v2/schema 4、5 备份校验、空缓存覆盖、附属步骤单独重试、ICS 时区、真实 XLSX 和系统文件选择器。
- [ ] 验证系统日历与提醒增量刷新、旧映射接管、外部删除、非本应用事件保护、部分失败重试、通知权限及 `1700002`。
- [ ] 在实际选课时段核对列表和提交。单独验证二课 401、报名协议及筛选，教评待评数据与真实提交，勤工俭学云端接入。只读联调不能证明写入成功。
- [ ] 验证 CalDAV 索引迁移、断网时保留旧资源、首推耗时及其他服务端兼容性，复测电表号无效时的超时提示。
- [ ] 联调手机、dotd 与真实 Dot 设备。覆盖默认关闭、令牌存储、自动去重与手动重传、HTTPS 反代和私网 HTTP、端口绑定、上传校验与原子替换、旧缓存迁移、失败补偿、状态补写和 `catch_up: false` 跨日调度。
- [ ] 真机全量回归通知、横竖屏、生命周期、卡片尺寸和日历视觉效果。
