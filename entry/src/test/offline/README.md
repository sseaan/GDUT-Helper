# 离线回归测试

仅使用 Node 内置模块与 DevEco Studio 自带 TypeScript，转译并执行 `entry/src/main/ets` 的真实源码；不启动 hvigor、不联网、不访问真实账号/课表/日历，也不写入应用沙箱。所有替身与 mock 都只存在于本地测试进程内：平台能力（Ability、Preferences、文件选择、Crypto、网络客户端、taskpool）、仓储边界、选课定时器与设置开关依赖由 `harness.cjs` 或各套件提供内存替身/假时钟。事务套件使用 Node 内置 `node:sqlite` 的真实 `:memory:` SQLite，仅适配 `RdbPredicates`、`ResultSet` 与 `transaction` API；样例位于 `entry/src/test/fixtures/`，新增备份样例说明见该目录的 `README.md`。`performance.cjs` 是独立的主机微基准，不被 `run.cjs` 强制加载：它同样转译真实 ArkTS 源码，但只统计纯计算耗时中位数/P95，仅做结果断言、不设时间阈值，也不代表设备帧耗时。

## 测试边界

- 真实执行范围：`entry/src/main/ets` 下被测服务、领域逻辑与解析器的真实源码，而非在测试中重写业务实现；`harness.cjs` 只负责转译、加载、提供平台替身与记录内存状态。
- 文档中引用的二课/教评 HarmonyOS 模拟器只读联调结论来自单独的只读联调，不由本目录离线套件执行，也不改变离线测试不启动应用、不联网、不访问真实账号或学校服务的边界。
- 本地 mock 边界：系统日历、代理提醒、通知、Preferences、文件系统与文件选择器、Crypto、网络客户端、`taskpool`、后台任务调度、选课客户端与定时器等均由测试进程内的本地 mock/内存替身替代；测试结论仅反映真实业务源码在这些本地替身下的行为，不验证平台本身、权限弹窗、真实持久化介质或真实网络协议传输；没有任何 mock 会连接外部服务或写入应用沙箱。
- 转译兼容：真实 `.ets` 转译支持 ArkTS 顶层 `@Concurrent` 注解（仅剥离独立的 `@Concurrent` 行）；`@kit.ArkTS` 的 `taskpool.execute` 为同进程直接执行替身，支持函数加参数以及 `Task` 实例，不模拟线程池、调度优先级或并发隔离。
- 事务套件仅以 `node:sqlite` 内存库验证 SQL、迁移与事务提交/回滚语义，不等同于设备上的 RDB 文件行为。
- 测试不启动应用 UI、Ability 生命周期、卡片渲染或构建流程，不校验包体、真机性能与 5 项中非 ICS 的日程匹配细节。独立 `performance.cjs` 只测 Node 进程内的索引构建/查询微基准，不测数据库、完整 ICS 编码、网络或 ArkUI 渲染。

## 环境要求

- Node.js **>= 22.13**（事务测试依赖内置 `node:sqlite`，离线测试不引入第三方依赖）。CI 的离线测试步骤使用 Node.js **22.13**，同一工作流中用于 HarmonyOS 构建的步骤使用 Node.js **20**。
- 离线测试按双时区验证：CI 依次以 `TZ=Asia/Shanghai` 与 `TZ=UTC` 执行同一个 `run.cjs` 入口；本地未设置 `TZ` 时入口与各套件默认使用 `Asia/Shanghai`，已设置时沿用。
- 需要本机 DevEco Studio 自带的 TypeScript，或可用的 `typescript` 模块；安装位置不是默认值时可指定 `DEVECO_HOME`（支持应用目录或其上级目录）：
  ```bash
  DEVECO_HOME=/path/to/DevEco-Studio.app node entry/src/test/offline/run.cjs
  ```

## 运行

离线回归唯一入口为 `run.cjs`，已接入全部离线回归套件；双时区复跑使用同一入口与相同过滤参数：

```bash
node entry/src/test/offline/run.cjs
TZ=UTC node entry/src/test/offline/run.cjs
```

- 只跑部分用例：在命令后追加名称片段，例如 `node entry/src/test/offline/run.cjs 同步 CalDAV` 或 `node entry/src/test/offline/run.cjs 事务`；多个片段按“任一名称包含即选中”过滤，双时区复跑时过滤语义不变。
- 单个用例超时默认 5000ms，可用 `OFFLINE_TEST_TIMEOUT_MS` 调整；超时会记为失败并继续后续用例。
- 时区默认 `Asia/Shanghai`，如已设置 `TZ` 则沿用；CI 按 `Asia/Shanghai`、`UTC` 双时区分别执行。
- 套件文件：`regression.cjs`（一期回归）、`transactions.cjs`（事务与恢复）、`calendar.cjs`（系统日历）、`reminder.cjs`（代理提醒）、`classroom.cjs`（空教室）、`agenda.cjs`（统一日程）、`today.cjs`（今日页空状态）、`widget.cjs`（桌面组件快照）、`xlsx.cjs`（XLSX 解析与导入）、`fileio.cjs`（文件读写与导入导出）、`selection.cjs`（选课引擎与选课时钟）、`settings.cjs`（设置与开关）、`term-selection.cjs`（学期选择）、`dot.cjs`（外部推送课表上传）、`transcript.cjs`（办事大厅成绩单动态申请壳页、解析、合并与认证恢复）、`transcript-shell.cjs`（Infoplus 壳页解析与安全提示）、`erke.cjs`（二课逻辑、解析、客户端门面、入口路由与本地日程）、`erke-cas.cjs`（二课 CAS 回调与令牌提取）、`evaluation.cjs`（教评逻辑、解析、HTTP 与批量提交）、`workstudy.cjs`（勤工俭学本地排班统计、请假撤销与适配器契约）、`shift-import.cjs`（CSV/TSV 排班导入预览与事务写入），均导出 `{ tests }`。入口必须加载全部必需套件，任一缺失或缺少 `tests` 会直接报错，不会跳过。`performance.cjs` 不在此列表，不是强制回归套件。

### 独立主机微基准

`performance.cjs` 独立运行，不接入 `run.cjs`，默认 `warmup=5`、`samples=25`（可用 `PERF_WARMUP`、`PERF_SAMPLES` 覆盖），每轮样本都包含建索引成本；预热不计入统计，报告中位数（P50）与线性插值 P95，并输出当前 Node 版本、`TZ`、平台与 CPU 型号。它只做结果断言（不按耗时阈值判定通过/失败）：

```bash
TZ=Asia/Shanghai node entry/src/test/offline/performance.cjs
TZ=UTC node entry/src/test/offline/performance.cjs
```

- 日程基准：合成 100 门课、100 条例外、2,000 条事件（含教学周前后考试），对连续 140 天逐日调用当前日历页实际使用的 `AgendaIndex.forCalendarDate`；断言校内 140 天与 `forDate` 深比较等价，学期外前后考试可显示且不含课程，并校验每次采样结果摘要一致。
- 空教室基准：合成 100 间教室、1,000 条占用，调用真实 `ClassroomOccupancyIndex.build` 后遍历查询；断言房间条数、空闲节次/摘要一致性、缺失房间默认视图与重复采样摘要一致。
- 这是无设备时的 Node 主机纯计算微基准，不是 ArkUI 帧耗时或真机性能结论；本次验收在 Node.js v26.13.1（macOS darwin arm64）下双时区实际采样，日志作为临时验收产物保留在 `/tmp/gdut-phase5-acceptance/`。

## 覆盖范围

统一认证恢复测试使用本地 HTTP 与系统凭据替身。`erke-cas.cjs`、`evaluation.cjs` 和 `evaluation-form.cjs` 检查教务和教评共用会话、登录页与短信验证区分、并发续期、换号和提交不重放。`library-portal-auth.cjs`、`classroom.cjs` 与 `erke.cjs` 检查各服务独立认证、可信跳转和重试次数。`transcript.cjs` 和 `transcript-shell.cjs` 覆盖临时会话仅随 InfoPlus 回调发送、回调原地续用或替换会话、办事大厅多步 OAuth 与回调无二次 code 路径、`/start` 加载壳页解析、`/infoplus/interface/start` 单次动态取得 render URL、动态表单步骤/CSRF 与 URL 一致性、只读 render POST、CSRF 刷新一次、仅安全只读阶段允许的登录失效重登一次、`/interface/start` 已发生后的会话失效停止不重放、业务拒绝/异常跳转/伪造步骤/冲突字段失败关闭。

1. **教务全量同步保护**：正常同步保留新/旧 ICS 与其它学期考试；合法空考试列表清理旧教务考试；错误信封、截断 JSON、分页不完整、缺少字段的考试响应保留旧考试并记录警告；缺 `zcs` 课表拒绝应用且不清空已有课程。
2. **备份兼容与校验**：当前 v2/schema5 导出回读；历史 v2/schema4 与 v1 兼容；篡改字段、v2 缺校验和拒绝；v1 无校验和可读取。
3. **CalDAV 失败与重试**：PUT 全失败暂停 DELETE；部分 PUT 失败保留成功项与旧索引；已有 UID 重传失败保留旧映射；DELETE 失败保留旧映射并可重试；成功后无变化零 PUT/DELETE 请求，并校验按 URL/用户访问索引。
4. **事务与恢复**：真实 `Database.transaction` 通过 `createTransaction` 提交/回滚；首次开库失败后进程内可重试；迁移中断后已加列可重复迁移；手动切换学期并全量同步、按周重建均在同一事务内提交，中途失败回滚并保留原学期、旧课程、手动调整与旧周调整；ICS/XLSX 批内与库内去重，生成数据第 50 条失败（含真实仓储 `insert` 返回 `-1`）整批回滚且已有项不变；备份恢复与清空在事务内执行，失败整批回滚；空成绩/体测缓存会覆盖旧值；附属步骤失败返回 `committed/complete/failures`，按返回的失败步骤动态重试且不改动已提交数据。
5. **仅 ICS 语义**：浮动时间、`TZID`、UTC、`DURATION`、全天事件日期、`STATUS:CANCELLED` 跳过，以及导入事件使用独立 `ICS` 来源。
6. **空教室乱序**：切日、换楼、同键并发和旧请求失败时，晚到响应不覆盖当前列表或缓存；区分缺缓存与合法空缓存回读。
7. **系统日历**：后台开关读取、业务键与指纹去重、无变化零增删改、内容变化原地 `updateEvent`、失败保留旧指纹/ID 重试、外部删除重建与非本应用事件保护、旧映射接管、禁用清理与权限拒绝一致性、损坏存储 fail-closed。
8. **代理提醒**：无变化刷新保留系统提醒、例外 ID 变化不重发、跨日增量和过期/触发状态处理、临近触发保护、权限与调度失败开关一致性、部分发布/取消失败保留映射重试、`clearScheduled` 清理重试、旧 `reminder_ids` 兼容与存储损坏中止。
9. **空教室索引**（`classroom.cjs`）：单趟索引与旧逐项扫描结果等价、重复读取不重建；同楼同日刷新更新 key 且只重建一次；切日、换楼旧响应与离线无缓存/空列表隔离；周课表复用当天索引。
10. **统一日程索引与日历视图回归**（`agenda.cjs`）：逐日与 `agendaForDate`/`expandWeek` 等价，保留首条异常、停课、补课与顺序；事件按 UTC 日期分组且不跨实例缓存。新增日历视图回归：`forDate` 保持学期外空结果，日历页调用的 `forCalendarDate` 课程仍限教学周，学期前后及结束后考试/普通事件按 UTC 业务日期显示，红点与选中日列表一致；同日多场考试与普通事件全部显示、全天优先且按开始时间排序；`CalendarPage` 加载/同条数更新/换日刷新后标记与选中日缓存保持同步。整学期 ICS/CalDAV 导出保持 UID、排序、时区与稳定指纹。
11. **桌面组件快照**（`widget.cjs`）：周日字段、周课表与下一节、预载复用今日页数据零查库；并发写入合并为一次查库与原子落盘；临时文件替换失败保留旧快照并清理；新结果不被旧请求覆盖、清空后不复活。
12. **XLSX 解析**（`xlsx.cjs`）：共享字符串、稀疏列、列引用、自闭合单元格与 sheet2 选择；单双周/超大周次与相邻节次合并规则；行数/解压 XML 大小/源文件大小限制及任务池失败后的临时目录与句柄清理。
13. **文件 IO**（`fileio.cjs`）：JSON 备份按最终 UTF-8 字节数限制读写且超限不截断旧文件；短读写循环完整落盘、异常路径关闭句柄；ICS 解析任务只传字符串并保持原导入结果。
14. **选课引擎与选课时钟**（`selection.cjs`）：末段异步等待不早发、提前唤醒复查边界与可取消清理；长等待分段调度且不轮询；按服务器时间与提前量边界发射；末段/收尾等待可停止，取消与异常路径释放亮屏和后台延时且迟到回调不覆盖终态。
15. **设置与开关**（`settings.cjs`）：自动同步按 7 天周期注册与持久化、冷启动读回，启动/停止/持久化/读取失败时回滚并保持开关与任务一致；提醒授权拒绝不写入启用，关闭先撤销追踪提醒，取消失败或持久化失败保留映射/回滚开关并保持 AppStorage 与 Preferences 一致；同步页文案与失败恢复；系统握姿/操作手订阅（有效单手握持优先、操作手兜底、最近操作手仅初始化、未知/不支持回退右侧、关闭重开与订阅/注销异常及销毁清理）。
16. **学期选择**（`term-selection.cjs`）：保持相邻学期顺序并补入本地有效学期；合法旧选择保留并与本地学期匹配；失效选择回退到当前学期或日期学期；空数据与日期参数；过滤非法当前学期与本地学期。
17. **外部推送课表上传**（`dot.cjs`）：本地 HTTP（本机/私有网段，含 `10.144.144.x`）与 HTTPS 地址规则（公网强制 HTTPS）及令牌校验、令牌仅存 Asset Store 且与地址绑定、禁用/清空设置；事务快照读取当前学期课程（含手动）与 EXAM 考试，按周应用取消/调课/补课且仅传课程与考试字段；确定性 JSON、显式空数组、2 MiB 限制；PUT 路径/头部/禁重定向/响应校验；同内容跳过、失败重试、自动并发合并与手动强制上传。
18. **课程内容按周隔离**（`regression.cjs`）：利用现有 `content` 字段按实际周次存储，空周/缺周不借用其它周；全量同步逐周匹配并抓取第 1 周及实际有课周，重复同步保留已获取其它周且不重复请求，单周 `zc` 不一致时不串用；按周同步与编辑只改所选周，补课生成手动课程继承该周纯文本内容，旧版无周次值不再展示且保存不丢失；手动与 XLSX 课程保持原样。
19. **办事大厅成绩单**（`transcript.cjs`、`transcript-shell.cjs`）：Infoplus 成绩表 JSON 与动态表单壳页解析、学期标签归一化、CSRF 错误 token 提取、拒绝提示优先与安全固定文案；`parseStartForm`（隐藏 `idc`/`release`、CSRF meta、安全固定 idc 与脚本标记）和 `parseStartResult`（动态官方 render URL、`INSTANCE_START_EXCEEDED`、非法/外域地址拒绝）；与教务成绩按 `term+code`（回退课程名）合并、空值保留、隐藏成绩回填与刷新保留；`GradeService.syncTranscript` 由成绩页在教务失败/缺失时自动兜底且按缺失签名 `transcriptCheckedKey` 去重，原生标题栏刷新可重新尝试，页面无手动成绩单入口；办事大厅多步 OAuth 与真实无 second-code 回调、临时 OAuth SESSION 隔离、info/task 会话分离与必要的 SESSION/INGRESSCOOKIE 传递；`GET /infoplus/form/BKSZWCJD/start` 加载壳页 → 单次 `POST /infoplus/interface/start` 按壳页字段构造 `formData` 获取本次动态 render URL → 动态 GET 表单并单次只读 `POST /infoplus/interface/render`；允许路径与动态 URL 严格校验、CSRF 刷新一次、仅只读阶段登录失效重登一次且不重放 start、403/ACCESS_DENIED/业务拒绝不重登/不 POST、并发合并与账号世代隔离。使用本地 HTTP/CAS 替身，不连接真实服务；真实只读联调范围见 `docs/API_EXPLORATION.md`。
20. **第二课堂**（`erke.cjs`）：基于脱敏 fixture 的概览/模块/学时/活动/详情解析与错误/会话识别；时间解析、校区筛选、活动状态与报名门禁等纯逻辑；内存令牌、401 刷新与顶部刷新、账号隔离、内存缓存释放；活动广场首屏最多四页与分页合并；未核实报名请求体时不发送 POST 并保留禁用提示（无官网跳转）；加入本地日程的确定性 ID、去重、跨天/超 3 小时全天规则与课表修订；静态检查服务不写日志/不持久化令牌、模块进度卡为紧凑布局且保持 40vp 触达、页面中间栏为「学时明细」，并核对校园页二课与体测卡片交换及 `Index` 路由注入。使用本地 HTTP、CAS 与仓储替身，不连接真实服务；模拟器只读联调另行确认了 CAS 回调令牌格式、Bearer 只读接口与响应字段（见 `docs/API_EXPLORATION.md`），真实 401、报名与全部筛选仍未验证。
21. **二课 CAS**（`erke-cas.cjs`）：非官方/非 HTTPS/带端口或用户信息地址拒绝；可信回调 URL、JSON、HTML `localStorage.setItem`、静态重定向和多跳同源回调的令牌提取；Erke 回调 Cookie 与 CAS 会话隔离；外部域跳转、缺失/动态令牌、服务端错误与空凭据拒绝；日志不含 token/密码/ticket；保留既有教务 CAS 登录行为。使用模拟 CAS 响应；真实二课 CAS 回调格式（`var token` / `localStorage.setItem('student-token',token)`，数字前缀与字母数字后缀以 `|` 分隔）已在模拟器只读联调确认，套件本身仍不连接真实服务，真实 401/会话过期未验证。
22. **教师评价**（`evaluation.cjs`）：精确十进制 HALF_UP 计分、预设选项平局规则、评分说明阈值、提交字段与成绩课程匹配；`getTeaDataList` 名单解析、50 条分页去重与异常信封；问卷 `wt/wtxm` 双引号字符串/直接数组两种格式；页面路径线索与提交结果不臆测成功；HTTP 表单/Referer/Cookie、读取会话失效重登一次；单门校验、批量逐门失败不中断、低分说明、写入不重试；`savePj` 字段正确性与结果不确定不视为成功；成绩 `wpj` 未评教联动。本地替身之外，模拟器只读联调已确认真实已评状态（`teaList.action` 的 `var finished` 与 `getTeaDataList.action` rows 匹配）和已评课问卷解析（`xswjxx!pjTea.action?` + `encodeURI($.param(row))` 解析 `wt` 与选项）；`pjrs` 为总体统计不可作为个人已评依据；未提交，也未验证真实待评数据。
23. **勤工俭学**（`workstudy.cjs`）：只统计当前学期手动排班及其停调课例外；已上工/预计工时与薪酬、1 节课 1 小时对称扩充且同日不重叠并限制在 00:00–23:59；同日多段合并与日期过滤；快照 diff 与切学期保护；严格单调闸门、云端对比口径、仅补报缺失日期且不删除；周次解析与手工核对文本；设置默认值/保存与 24 个月缓存裁剪及脏数据清理；本地添加排班、请假/撤销（含恢复原调整与陈旧撤销拒绝）；协议适配器包装器解析与无 `id` 无删除的新增载荷；默认不可用适配器、岗位解析与假适配器下的刷新/预览/确认/失败回退；页面静态安全边界。云端实现仅使用注入替身与逻辑路由，未验证真实学工系统。
24. **排班导入**（`shift-import.cjs`）：仅 CSV/TSV 文本解析：分隔符识别、BOM/引号与未闭合引号错误、表头别名、星期/节次/周次与 ISO 日期推导（与 `TimetableEngine` 周次锚点一致）；错误输入、行数列数与周次范围校验；预览期与已有课程/批次内冲突阻止确认；确认阶段在单一事务内复核当前学期/开学日期/总周次；只新增 `shift:` 前缀 `MANUAL` 课程、不覆盖已有课程、中途失败整批回滚；页面接线与安全写入边界。**不包含 XLSX 文件、合并单元格、多工作表或多周复杂矩阵导入**。
25. **今日页空状态**（`today.cjs`）：已有学期课表但当天无课（含周末/当天课程筛选为空）时显示「今天没有课程」，不再显示「还没有课表」或手动添加课程；真正未抓取到课表且无课程时仍保留手动添加引导；无下一节课时按是否已有课表显示对应提示。

## 当前结果与未覆盖项

当前源码通过/失败数量请以最新执行 `node entry/src/test/offline/run.cjs` 的输出为准。

主机侧纯计算微基准由独立 `performance.cjs` 覆盖（不等同设备帧耗时、启动耗时或内存/耗电）；未覆盖：包体与真实 ArkUI 渲染与真机帧率、真实 CalDAV 服务器/HTTP 客户端、真实 RDB 文件与迁移（事务套件仅用 `node:sqlite` 内存库验证 SQL/事务行为）、真实系统日历/提醒/文件选择器/任务池平台能力、真实 ZIP 解压与设备文件系统、Go 外部推送服务。二课/教评/勤工俭学/排班导入套件同样只验证真实源码在本地 HTTP、CAS、仓储、Preferences 与适配器替身下的行为。二课与教评的 HarmonyOS 模拟器只读联调另行确认了部分协议（二课 CAS 回调令牌格式与 Bearer 只读接口、教评已评状态与已评课问卷解析），但未验证真实二课 401/会话失效、报名请求体与全部筛选，未进行教评提交或真实待评数据验证，也未验证勤工俭学云端学工系统（默认适配器不可用，正另行核实）、CSV/TSV 粘贴页面的设备剪贴板与真实 RDB 事务，也不包含 XLSX 复杂矩阵导入；详情见 `docs/API_EXPLORATION.md`。CI 的离线测试步骤使用 Node.js **22.13** 在 `Asia/Shanghai` 与 `UTC` 两个时区复跑 `run.cjs`；通过/失败条数以实际执行输出为准，本文不硬编码条数。
