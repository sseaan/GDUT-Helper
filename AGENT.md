# 工大助手（GDUT Helper）开发记录

> 本文合并了原 `PLAN.md` 与 M0–M6 阶段性文档，作为后续开发、发版和长期维护的统一入口。
> 应用名：**工大助手**；包名：`com.gduthelper.app`；当前版本：**1.2.3**。
> 最低兼容：API 26（HarmonyOS SDK 26.0.0）；当前测试环境：Mate 80 Pro Max 模拟器 / SGT-AL10 真机（API 26）。

## 1. 项目目标

工大助手是广东工业大学学生的本地优先校园助手：

- 原生登录教务，导入课表、考试和开学日期；
- 本地保存课表、日程、提醒和系统日历；
- 查询成绩/GPA、体测成绩和空教室；
- 支持 JSON 备份恢复、ICS 导出、ICS/XLSX 导入；
- 核心功能不依赖自建服务端，不在线同步账号数据；可选外部推送仅把当前学期表上传到用户自建的 `server/`。

核心原则：

1. 本地数据优先，网络失败不破坏已有数据；
2. 账号密码只进入系统安全存储；
3. 教务/体测/空教室接口与页面解耦；
4. 导入先预览、再确认，失败可回滚；
5. 测试数据和演示数据不进入正式版本。

## 2. 里程碑摘要

| 阶段 | 状态 | 主要结果 |
|---|---|---|
| M0 环境验证 | 完成 | Stage 工程、HDS、RDB、卡片、文件选择器、构建与签名基线 |
| M1 本地课表 | 完成 | 学期/课程/异常 RDB、周次引擎、课程编辑、五 Tab UI |
| M2 教务同步 | 完成 | 原生 CAS、自动重登、全量/按周同步、考试、墓碑、幂等 |
| M3 日历/提醒/卡片 | 核心完成 | Agenda、手动日程、系统日历、三张卡片、AutoSync |
| M4 校园服务 | 完成 | 成绩/GPA、体测 WebView 登录、空教室真实数据与缓存 |
| M5 数据迁移 | 完成 | JSON 备份恢复、ICS/XLSX 导入、数据与备份页面 |
| M6 维护/发版 | 1.1.0 发布准备 | 主题色/材质档位、本地通知、ICS 导出、unsigned CI、发版文档 |
| M7 选课助手 | 功能完成，待真实选课时段验证 | 课程查询、冲突预检、抢课队列、定时提交、运行日志 |
| M8 校园服务增强 | 真机验收通过 | 扫码入口、馆藏检索与书目详情、电费查询（Beta）、CalDAV 课表镜像、校园数据卡片改版 |
| M9 外部推送服务 | 改造进行中，待真机/联调验收 | 客户端上传当前学期表（手动课程/调停课/考试）到独立 Go 服务，服务端定时推送 296×152 画板卡片、内容去重与失败补偿 |

### 当前发版状态

> `1.2.3 / 1002003`：新增第二课堂、教师评价、勤工俭学、排班导入、成绩单自动兜底与统一登录恢复；全量离线回归双时区 301 项通过，Debug 构建与模拟器验证完成。二课真实 401/报名、教评真实提交与待评数据、勤工俭学云端、真实 RDB/文件选择器等真机验收仍待进行。

已完成：

- 应用名称、Logo、关于页、Q 群、AGPL-3.0 信息；
- 版本 `1.2.3`
- 本次更新包括第二课堂、教师评价、勤工俭学与排班导入、成绩单自动兜底与单科补齐修复、统一登录自动恢复、今日页空状态修复，以及二课/教评/成绩页视觉与原生刷新调整。
- Debug/Release unsigned HAP 构建；
- 模拟器完整功能回归；
- 真机登录、全量同步、课表、空教室、系统日历、今日卡片验证。

仍受外部条件阻塞：

- 真机签名需要切换到 **Sseaan** 的华为开发者账号/Profile；
- 代理提醒需要 Profile 开通 `reminder_capability`，当前真机返回 `1700002`；
- 真实 XLSX 文件尚未做端到端验证；
- 真机全量回归（通知、横竖屏、生命周期、卡片尺寸）仍需设备。

## 3. 工程结构

```text
entry/src/main/ets/
├── ability/EntryAbility.ets          # 主 Ability、前台刷新、主题恢复
├── auto/AutoSyncAbility.ets          # WorkScheduler 自动同步
├── card/                             # 卡片 ExtensionAbility 与三张卡片
├── common/                           # 主题、标题栏、调色板、导航回调、ISBN/URL 识别
├── components/                       # 课程 Sheet、底栏图标、圆形按钮
├── data/
│   ├── Database.ets                  # RDB v5
│   └── TimetableRepository.ets       # 学期/课程/异常/事件/墓碑
├── domain/
│   ├── agenda/AgendaEngine.ets       # 统一 Agenda
│   ├── model/                        # 数据模型、节次、SyncPlan
│   └── timetable/TimetableEngine.ets # 周次、展开、冲突
├── pages/                            # 五个 Tab 与二级页面
├── services/
│   ├── backup/                       # JSON v2 备份/恢复/清空（schema v5）
│   ├── importexport/                 # ICS/XLSX
│   ├── jxfw/                         # CAS、课表、成绩
│   ├── jwcwx/                        # 空教室
│   ├── caldav/                       # 课表镜像到自建 CalDAV（Radicale 等）
│   ├── electric/                     # 电精灵电表查询（Beta，第三方接口）
│   ├── library/                      # OPAC：借阅、馆藏检索
│   ├── scan/                         # 系统扫码器封装与结果分类
│   ├── tzcs/                         # 体测
│   ├── reminder/                     # ReminderAgent
│   ├── calendar/                     # 系统日历
│   ├── selection/                    # 选课：客户端、解析、时钟、引擎、持久化
│   ├── sync/                         # 同步策略与设置
│   ├── dot/                          # 外部推送：上传当前学期表到自建服务
│   └── widget/                       # 卡片快照
├── state/                            # TimetableState、SelectionState、外观、显示设置
└── resources/                        # 中文文案、图标、卡片配置
```

## 4. 数据层

RDB 名称：`gdut_helper.db`，当前 schema v5。

表：

- `semesters`：学期、开学日、总周数、教务学期代码、当前学期；
- `periods`：每学期 1–12 节时间；
- `courses`：课程、星期、节次、周次、颜色、授课内容、来源；
- `course_exceptions`：单周停课/调课，`source=MANUAL/SYNC`；
- `events`：日程/考试，`external_id` 去重；
- `course_tombstones`：用户删除的导入课程，防止同步复活；
- `selection_task`：选课任务（单行，id=1）：开始时间、间隔、优先模式、自动重试、成功后同步；
- `selection_queue`：抢课队列，`kcrwdm` 唯一，保存位置、状态、尝试次数；
- `selection_logs`：运行日志，保留最近 600 条。

课程来源：

- `MANUAL`：手动课程；
- `IMPORT`：教务同步课程；
- `XLSX`：文件导入课程。

确定性课程 ID：

```text
jxfw:<term>:<kcrwdm>-<weekday>-<start>-<end>
```

必须包含时段，否则同一课程任务的多时段会被合并。

事务与迁移边界：

- 批量写入统一走 `Database.transaction`（`createTransaction / commit / rollback`），失败保留原始错误；
  打开数据库失败会清除 `opening` Promise，允许进程内重试；
- 迁移先查 `PRAGMA table_info` 再补列，建表用 `IF NOT EXISTS`，版本推进可重入，中断后重跑不会重复加列；
- 仓储/选课仓储方法接受可选 `tx`，同一批操作共享同一事务；未传 `tx` 的单条操作按原路径执行，
  `ensureSemesterForTerm / createSemester / setCurrentSemester` 未传 `tx` 时自行包事务；
- 事务边界：全量同步=学期创建/切换+课程增改删+考试+开学日/总周数；按周同步=该周 `SYNC` 例外重建+授课内容/调课；
  ICS/XLSX 导入=学期复核+批内/库内去重+写入；备份恢复/清空=课表与选课相关表；网络请求、预览和差异计算都在事务外；
- 提交后的偏好、缓存、系统日历、提醒、卡片刷新与 CalDAV 推送不在数据库事务内，失败不回滚已提交数据；
  恢复/清空附属步骤逐项执行并返回失败列表，可只重试失败步骤。

## 5. 功能实现

### 5.1 教务登录与同步

- 原生 CAS 登录，不使用 WebView；
- 密码 AES-128-CBC/PKCS7 加密；
- 账号密码存 Asset Store（`gdut_helper_jxfw_account`）；
- 登录后从 `xjkpxx`/欢迎页抓取学生姓名，失败时可在“我的”手动编辑；
- 同步页直接选择当前学期及前后各一学期，预览后自动创建/切换本地学期，无需先手动建学期；
- 会话失效自动登录并重试；
- 全量同步分 `preview` / `apply`，预览不写库；异常响应不折叠为空列表：
  课表缺少 `kbxx`、字段/节次/周次/星期无效或有效课程为 0 时取消同步，不清理已有课程；
  考试响应异常（`error`、`success` 非真、`total/rows` 不完整、重复或时间无效）时本次不更新并保留旧考试，给出警告；
- 只有确认完整有效的教务考试快照才清理旧考试，且只删当前学期 `jxfw-exam:<term>:` 前缀的教务记录，
  不影响 ICS/手动/其它学期；无效/异常快照不触发清理；
- 二次同步幂等；用户删除的导入课程写墓碑；
- 全量 `apply` 与学期创建/切换在同一事务内，事务内再核对学期代码；任一步失败整批回滚，保留原学期、旧课程和手动调整；
  提交后的偏好刷新与 CalDAV 镜像失败不影响同步结果；
- 按周同步按“课程名 + 星期 + 节次”匹配，保留手动停课/调课；抓取在事务外，例外重建与授课内容更新在事务内；
- 课程内容 `sknrjj` 可选显示；授课内容按课程名+星期+节次（可退让到重叠/同名唯一）逐周匹配，
  按实际周次隔离存入现有 `content` 字段（无 RDB 迁移）；全量同步获取第 1 周开学日期和实际有课周，各自按周写入；
  按周同步与编辑只更新该周；读取时无对应周不借用其它周；旧版多周共用的导入值无可靠周次，不再展示，建议升级后全量同步；
  手动和 XLSX 课程保持原样（课程级 `content`）；
- 课程详情 Sheet 始终显示「授课内容」字段，教务没给内容时显示“教务未提供”；
- 颜色按课程名排序分配 12 色。

### 5.2 课表/日历

- 周一至周日网格，1–12 节；
- 周切换按钮 30×30，内容整体下移；
- 已结束课程淡灰显示（课表、今日、日历统一判断）；
- 课程展示名去掉末尾的 `（1）` 等班级序号，存储名保持不变以稳定同步匹配；
- 课程 Sheet：X 关闭、编辑、停课、调课、补课；
- 日历月/周视图，月视图课程蓝点、考试红点，红点与选中日列表统一走 `AgendaIndex`；
- 教学周外考试与普通日程可见：`CalendarPage` 调用 `AgendaIndex.forCalendarDate`，课程仍限教学周，
  考试/普通事件按 UTC 业务日期显示；`forDate` 保持原范围（学期外返回空），供系统日历/提醒/ICS 导出等沿用；
- `CalendarPage` 快照更新时递增 `markerRevision` 并使 `AgendaIndex`/选中日缓存失效，月/周视图 `ForEach` key
  含 `markerRevision`（及月份/日期/选中日），加载、同条数更新、换日后红点与选中日列表保持同步；
- Agenda 统一课程、考试、日程。
- 验收截图：[`docs/PHASE5_CALENDAR.jpg`](docs/PHASE5_CALENDAR.jpg)（左月视图、右周视图，合成数据）。

### 5.3 成绩、体测、空教室

- 成绩：分页拉取、学期/类别筛选、GPA 汇总、缓存；
- 成绩单兜底：成绩页先查教务成绩（`GradeService.sync`）；教务失败、为空或存在缺失单科成绩时自动经完整 CAS/办事大厅登录访问官方 `/infoplus/form/BKSZWCJD/start` 加载壳页并由 `/infoplus/interface/start` 动态取得当前用户表单的 render 地址，再读取表单成绩表补齐。**不写死表单编号**，不填写/提交申请（每次启动流程可能生成一条未提交草稿）；按缺失签名 `transcriptCheckedKey` 对同一缺失状态去重，原生标题栏手动刷新才重新尝试，仍缺失则提示暂时无法查询；刷新教务成绩时保留成绩单补齐的隐藏成绩与仅成绩单存在的课程；页面无手动“成绩单直查”入口；
- 体测：WebView 官方登录 + 抓取 Cookie + 原生成绩页；
- 空教室：
  - 校区/教学楼搜索与选择；
  - 周次/日期/节次筛选；
  - 教学楼、教室、占用缓存；
  - 点击教室打开周课表 Sheet；
  - 灰色空闲、淡蓝课程、红色个人占用；
  - 番禺/揭阳校区可见；
  - 占用缓存未命中不等于空闲：网络失败且无该日占用缓存时标记未就绪并提示“占用数据不可用”，
    不生成“可选”列表；晚到/过期响应按请求序号丢弃；
  - jwcwx 字段 null-safe。

### 5.4 校园页
- 校园页只保留校园新闻与服务卡片：成绩、体测、空教室、更多服务（2×2）；
- 「更多服务」页：顶部为校园数据卡片，下面是选课助手、图书馆卡片（与成绩/空教室同一 `serviceCard` 样式）；
- 选课入口受功能设置里的「选课助手」开关控制（`selectionEnabled`，默认开）；
- 原生校园数据卡片：校园卡余额、图书借阅、校园网余额/状态，读取 ehall `CUS_CARD_MYDATA`；
- 校园新闻默认读取通知简讯网 `OA最新简讯`，完整页提供最新简讯/校内通知/公示公告/招标公告；
- 通知简讯列表接口不返回封面图，按需抓取 OAS 详情页正文首图做缩略图/大图；
- 校园数据卡片：三列数字（校园卡/图书借阅/校园网），一层卡片底 + 两条细分隔线，
  标题行坐在页面背景上（可点刷新/登录）；数值用正文色、占位值用三级色，不用装饰色条；
- 新闻详情使用 App 内 WebView，详情页提供“在浏览器打开”原生按钮。

### 5.4.1 选课助手

- 入口：校园页 →「更多服务」→「选课助手」，两个页面：选课列表（`selection`）、抢课任务（`selection-task`）；
- 列表：`xsxklist!getDataList.action` 分页 + 课程名搜索，显示容量/已选/余量；
- 详情 Sheet：`xsxklist!getJxrlDataList.action` 按（星期, 节次, 地点）归并周次，并用 `expandWeek` 与本地课表做冲突预检；
- 队列：去重、排序、移除；`kcrwdm` 为提交键；
- 抢课引擎（`SelectionEngine`）：静态单例 + AppStorage 快照，页面退出不影响运行；
  - 用响应头 `Date` 做服务器时钟校准（3 次采样取最小 RTT），按服务器时间到点触发；
  - 分段异步定时休眠（长等待分段、临近目标重查边界，`SelectionWait` 可取消），末段也用定时器、无忙等，避免早发与漂移；
  - 单线程顺序提交，间隔下限 300ms；按返回文案分类：满员继续、冲突/超限终止该门、已选视为成功、
    连续 20 次“不是选课时间”终止、连续 8 次网络失败终止、连续 6 次未知结果终止；
  - 硬上限：单次 30 分钟 / 2400 次请求；
  - 运行中保持屏幕常亮（`setWindowKeepScreenOn`），退后台申请短时任务（单次 ≤3 分钟）；
  - 成功后本地通知，可选自动 `TimetableSyncService.fullSync`；
  - 进程被杀后由 `SelectionRepository.markInterrupted` 把 ARMED/RUNNING 收敛为 STOPPED。
- 不实现：后台/锁屏静默抢课（HarmonyOS 无合法的精确定时长任务）、多账号、并发请求。

### 5.4.2 图书馆与扫码

图书馆：

- `LibraryPage`（`library`）：顶部常驻搜索栏（书名/作者/ISBN）+ 当前借阅与可借额度；
  借阅部分走 CAS → `jwt` 会话，搜索栏走匿名公开目录，不登录也能用；
- 搜索栏输入后点「检索」（或回车）→ `library-search` 带关键字入栈，进去直接出结果；
- `LibrarySearchPage`（`library-search`）：馆藏检索，五字段切换（全部/书名/作者/索书号/ISBN）+ 排序菜单 + 无限滚动 + 最近检索；
- `LibraryBookPage`（`library-book`）：题录 + 摘要 + 按馆藏地分组的册信息；书目对象由路由参数传入，不再重拉；
- 检索与册信息走 OPAC 公开目录（`/find/unify/search`、`/find/physical/groupitems`），
  **不需要统一认证会话**，所以不登录也能查书；借阅列表仍需登录；
- 检索请求体的 `docCode` 必须是 `[null]`，`["2"]` 会返回 0 条；字段集不完整会被服务端当作会话问题（`errCode 9999`）；
- 排序只用 `relevance` / `title_sort` / `publishYear`：`publishTime` 直接返 0 条，`onlyOnShelf` 传布尔值也返 0 条；
- 检索结果在 `LibraryClient` 里做 5 分钟内存缓存（最多 8 条），不落盘。

扫码：

- 入口：「我的」tab 标题栏右侧的扫码图标（`sys.symbol.barcode_viewfinder`），由 `Index.rootTitleBar()` 在 `currentTab === 4` 时注入；
- **不能把控件画在标题栏高度范围内**：HDS 标题栏是带系统材质 + 渐变模糊的覆盖层，内容放进去会被糊掉；
  也不能画在紧贴标题栏的内容区，会变成孤立悬浮块；只能进 HDS 的 `menu` 槽位；
- **`menu` 必须每次下发**（`common/TitleBarOptions.immersiveTitleBar`）：HDS 对 titleBar 选项做增量应用，
  不下发 `menu` 时会保留上一个 tab 的动作，导致图标漏到其他页面并遮住内容；空数组也会清掉；
- `ScanService` 调 `scanBarcode.startScanForResult()` 系统默认 UI：**不申请 `CAMERA` 权限**，应用不接触摄像头帧；
- `ScanDispatcher` 分三类：`http(s)`/`www.` → 系统浏览器；校验位通过的 ISBN-10/13 → `library-search`；
  其余 → 弹窗提供「复制 / 在浏览器搜索 / 取消」；
- ISBN 校验、URL 识别集中在 `common/Identifiers.ets`，无 UI 依赖，可直接用 node 跑用例；
- 模拟器无相机，扫码只能在真机验证；无 ScanBarcode syscap 时返回「当前设备不支持扫码」。

### 5.4.3 电费查询（Beta）

- 数据源是电表服务商站点 `bd.bdfairy.cn`（电精灵）；Beta 阶段，接口可能随时调整，读数仅供参考；
- 开关 `electricityEnabled` 默认关闭，在「功能设置 → 校园」里开启，开启前弹免责声明，取消则回滚开关；
- 卡片在「更多服务」第二位，带 Beta 角标，受开关控制；页面 Beta 标记与校区标签同行右对齐
  （标题栏是材质覆盖层，放进去会被糊掉，所以不进标题栏）；
- 链路全部走免登录会话（`connect.sid`）：

```text
POST /selectarea          # 选校，同时下发 connect.sid；band="1" 或 data=selectmeter 表示会话已绑房
POST /phonejcbd           # 已绑房时先解绑，否则 /selectmeter 常回错误页
POST /selectmeter         # {comAddress, hidType:"电表"} → {url:"/meter_main"}
GET  /meter_main          # 读数页（HTML），读 const yffye = ref('17.07')
GET  /electricbill        # 月账单（可选），读 billData 里的 ydl/ydje
```

- 三个校区 areaId：`54` 大学城/东风路/龙洞、`136` 番禺、`128` 揭阳；
- **校区选错不会报错，而是 `/meter_main` 直接挂住**（实测同一表号：136 约 2s 返回，54 二十余秒零字节）。
  因此 `PowerPage` 先按当前校区查，超时/失败后自动回退其余校区，命中后把校区一起记住并提示已切换；
- 表号在**发起请求前**就落盘，查询失败也不会丢；读数解析对真实页面验证过（`yffye/zye/bzdye/zydl/dbzt/cbsj`）；
- 月账单页的 `billData` 要定位到 `billData = ref({...})` 赋值语句，模板里还有 `{{ billData.qcdl }}`；
  站点给的是上一个结算月（11 月查到的 `month` 是 `2026-10`），所以卡片标题用「月账单」而不是「本月用电」；
- **不要先访问 `GET /?id=`**：那一步 302 到微信 OAuth，`maxRedirects: 0` 在设备上可能直接抛
  `2300047`，跟随又会卡在微信域名；实测 `POST /selectarea` 自己就下发 `connect.sid`，入口请求整段省略；
- Cookie 手写维护：项目最低兼容 API 26（已支持 `HttpRequest.enableAutoCookie()`），仍手写 cookie jar；
  `response.cookies` 是 Netscape 格式，为空时退回 `Set-Cookie` 响应头，按 domain 过滤后自己拼 `Cookie` 头；
  没有 Cookie 时 `/meter_main` 返回 HTTP 500 + `errorApp`，所以这一步不能省；
- 读数是服务端渲染的 Vue 模板，没有 JSON 接口，`ElectricParser` 只抽 `ref('...')` 与 `billData` 的键值对；
  站点改模板就会解析失败，页面给「没读到读数」而不是静默显示空值；
- **无效表号在该站点上通常表现为无响应**，所以超时压到 6s/12s、只重试一次，文案提示「表号可能有误」；
- 明文 HTTP：`networkSecurity.isCleartextPermitted()` 默认允许，项目已有 tzcs 走 `http://` 的先例；
- 隐私：只在本机记上次的校区与表号（`electric_settings`），**余额不落盘、不进备份**。

### 5.4.4 CalDAV 日历同步

- 单向镜像：把当前学期课表推到用户自己的 CalDAV 集合（Radicale / Nextcloud），入口在「数据与备份」；
- **一个事件一个资源**：Radicale 要求「一个资源一个组件」，整学期一个 ICS（多 VEVENT）会被 **400** 拒掉；
- 资源名 `gdut-<stableHash(uid)>.ics`，UID 后缀用 `@gdut-helper-caldav`，
  与 ICS 导出的 `@gdut-helper` 区分开——否则用户把导出的 ICS 导入同一日历时，UID 冲突会让每次 PUT 都 409；
- 本地索引按「规范化集合地址 + 用户名」隔离为 `filesDir/caldav_index_<stableHash>.json`
  （`uid / name / hash`，先写临时文件再替换）：
  - 只推新增和内容变化的，没变化的一次请求都不发；
  - 已消失的事件按索引逐条 DELETE，换学期/删课自然收敛；
  - 旧版单个 `caldav_index.json` 无法确认目标，保留不动、不自动接管；升级后首次推送按当前目标重建索引，
    旧集合中已不在当前课表的资源不会被自动清理，可能需人工检查；
- 指纹 `common/StableHash` 基于去掉 `DTSTAMP` 的正文，否则每次构建都会判定为「变了」而全量重推；
- 并发 3 个 PUT；**先上传后删除**；只要本轮有任何 PUT 失败，就暂缓全部旧资源删除并保留旧索引
  （失败项旧映射与待删项都不丢），下次推送重试，中途失败时宁可短暂重复，也不要把远端日历删空；
- 推送与清空串行执行，清空前核对已保存地址与账号，避免切换目标后误删旧集合；
- 平台限制：`http.RequestMethod` 没有 `PROPFIND / REPORT / MKCALENDAR`，所以不做发现、不建日历，
  地址由用户从日历客户端复制；写入侧只需要 `PUT / DELETE / HEAD`，够用；
- 触发：设置页「立即推送」+ 教务全量同步成功后自动（`CalDavSyncService.pushIfEnabled`，失败静默）；
- 隐私：集合地址/用户名/开关进 Preferences，密码只进 Asset Store，推送到哪由用户自己填。

### 5.5 提醒、系统日历、卡片

- ReminderAgent 课程提前 10 分钟、考试提前 30 分钟，最多 24 条；
- 失败回滚开关并提示改用系统日历；
- 即时本地通知：`LocalNotificationService` 使用 `notificationManager`，同步完成时推送，不依赖代理提醒能力；
- 系统日历写入未来 21 天事件，最多 80 条，ID 去重；标题为课程/日程名，备注为 `地点 · 教师 · GDUT Helper`；
- 系统日历/提醒均按「业务键 + 内容指纹 + 系统 ID」映射做增量更新，刷新、启用、清空串行执行：
  - 无变化不新增/更新/删除；内容变化原地 `updateEvent` / `updateReminder`；失败保留旧映射下次重试；
  - 系统日历映射存 `filesDir/calendar_sync_state.json`（临时文件原子替换），旧 `calendar_event_ids` 转为
    `legacy:<id>` 并按应用标记+指纹接管，保存后清理旧键；只接管/删除带 `GDUT Helper` 标记的事件，
    先补新增后删旧，新增失败保留旧版映射，外部已删/非本应用事件不误删；业务键课程用 `课程 ID + 周次`
    （不含会随例外重建变化的 `exceptionId`），日程用事件 ID；
  - 提醒映射存 `reminder_map` v2（业务键哈希、系统 ID、指纹、触发时间），兼容旧 `reminder_ids` 数组并按请求签名接管；
    近 30 秒内将触发且无有效旧提醒时跳过；先取消过期项再发布新增，`1700003` / 提醒不存在视为已消失并可补发；
    部分发布/取消失败保留映射与错误供重试；禁用/清空部分失败不丢映射；
  - 两者映射读取/损坏均 fail-closed，不将损坏或读取失败当作空映射；清空/禁用清理失败抛出或记录待重试错误，
    供备份附属步骤独立重试；
- 三张卡片：今日课程、下一节课、本周课表；
- 卡片进程读取 `filesDir/widget_today.json`；
- 卡片必须使用 `@LocalStorageProp`；
- `TodayCardAbility.onUpdateForm` 重新生成快照，解决日期/数据不更新。

### 5.5 数据迁移

JSON v2：

- SHA-256 checksum（v2 必须提供）；校验先于迁移：v1 与 v2/schema 4 按不含选课任务/队列的旧正文核对，
  v2/schema 5 按含选课字段的正文核对；v1 或 v2/schema 4 携带选课字段按损坏拒绝；
  v2 仅接受 schema 4/5，其它 schema 拒绝，通过后再迁移补默认值；
- v1 兼容；
- 包含学期、节次、课程、异常、事件、墓碑、成绩/体测缓存、偏好；
- 不含密码、Cookie、Token、验证码、系统日历映射；
- 恢复前预览；恢复/清空先提交 RDB 事务（含选课任务/队列），事务失败整批回滚且不执行附属步骤；
- 提交后偏好、成绩/体测缓存（空值也覆盖旧缓存）、系统日历与提醒逐项协调/清理，返回 `committed/complete/failures`；
  单项失败不回滚已提交数据，页面可仅重试失败步骤，不重复恢复/清空；
- 恢复时系统日历/提醒按恢复后的数据与当前开关重新同步；清空时移除已写入事件/提醒；

ICS：

- VEVENT、折行、DTSTART/DTEND、LOCATION、DESCRIPTION、UID；
- `STATUS:CANCELLED` 跳过；`DURATION` 支持；嵌套组件属性不覆盖事件字段；
- 时间按墙钟语义保存：浮动/Asia/Shanghai 保留原墙钟，UTC（`Z`）与可识别 TZID 换算为 Asia/Shanghai；
  未知 TZID 跳过并给出警告，不猜测时区；全天事件保持日期语义；
- UID 去重；新导入事件 `source=ICS`，历史上已导入的 `source=IMPORT` 记录不改写、不迁移；
- 提交在单事务内复核学期、做批内/库内去重后写入，任一失败整批回滚；预览也做批内去重；
- 导出：当前学期展开为 ICS，含课程/考试/日程，Asia/Shanghai，VALARM；

XLSX：

- zlib 解压；
- sharedStrings + sheet 解析；
- 课程名/星期/节次/周次/教室/教师表头；
- 单双周、区间、连续节次合并；
- 15MB/5000 行保护；
- 导入课程 `source=XLSX`，不参与教务同步清理；
- 提交在单事务内复核学期、清洗周次并做批内/库内去重，任一失败整批回滚；预览跳过无效周次并警告。

清空本地数据：

- RDB 事务内删除学期、课程、异常、事件、墓碑及选课任务/队列/日志；
- 附属步骤清理成绩/体测/空教室缓存、卡片快照、系统日历和提醒，失败可独立重试；
- 保留登录账号、外观/显示偏好和权限状态。

### 5.6 外观与关于

- 功能设置：课表授课内容、本地通知、测试通知、校园数据、校园新闻、选课助手；
- 主题模式：跟随系统/浅色/深色；
- 主题色：鸿蒙蓝 / 广工红 / Goke绿（`#CDEBE3`，浅色表面自动使用深色前景）；
- 沉浸光感、光感强度（跟随系统/精致/柔和/流畅）、智感握姿开关；
- 关于页：Logo、版本、项目主页、QQ 群 `1103357499`、AGPL-3.0、致谢；
- 应用名统一为“工大助手”，根目录 `logo.png` 同步应用图标和关于页。

## 6. 接口与网络适配

详细端点、字段和样例见 [`docs/API_EXPLORATION.md`](docs/API_EXPLORATION.md)。
融合门户/校园新闻的卡片接口调研见 [`docs/PORTAL_DATA.md`](docs/PORTAL_DATA.md)。
图书馆 OPAC 的接口调研见 [`docs/LIBRARY_API.md`](docs/LIBRARY_API.md)。
电精灵电表查询的链路与坑见 [`docs/ELECTRICITY.md`](docs/ELECTRICITY.md)。
CalDAV / Radicale 的实测矩阵与实现约定见 [`docs/CALDAV.md`](docs/CALDAV.md)。
界面/图标/沉浸光感的设计基线见 [`docs/DESIGN.md`](docs/DESIGN.md)。
二课、教评、勤工俭学与排班导入的接口及实现边界见 [`docs/API_EXPLORATION.md`](docs/API_EXPLORATION.md)；临时调研与实现记录已汇总清理。

关键适配：

- POST body 必须放 `extraData`；
- 302 用 `headersReceive` 捕获后手动跟随；
- `response.cookies` 为 Netscape cookie-file 格式；
- jwcwx 的 `http://` ticket 回调必须升级为 `https://`；
- CAS ticket 后还要请求 `/login/cas` 绑定服务端上下文，否则 `-403`；
- 统一错误分类：NETWORK/CREDENTIALS/CAPTCHA/SESSION/PROTOCOL；
- 选课接口未登录同样返回 200 + 登录页，需按页面内容判定会话失效；
- 第三方站点可能只支持明文 `http://`（电精灵），默认允许，但要在隐私声明里写明；
- CalDAV 写入只依赖 `PUT`/`DELETE`/`HEAD`：`PROPFIND`/`REPORT`/`MKCALENDAR` 平台没有；
- Radicale 一个资源只允许一个组件、集合内 UID 唯一，整学期一个 ICS 会被 400 拒掉；
- 门户一次会话要 4 跳（列表 + 3 张详情卡），详情卡并发取，首屏先用缓存铺一屏。

## 7. 测试记录

### 模拟器

- 学期、课表、日历、空教室、成绩、体测、备份页面；
- `Life.ics`：2 个事件预览并成功导入；
- JSON 导出、v1 恢复、v2 校验；
- 12 月日历日期/星期、考试红点；
- 番禺校区 19 间教室；
- 清空数据成功；
- 课程卡 X 关闭、周切换、已结束课程淡灰。

### 真机 SGT-AL10

- 全新安装、创建学期；
- 教务登录成功；
- 全量同步 25 门课程、4 场考试；
- 二次同步 `+0 / 更新 0 / 移除 0`；
- 今日/课表/空教室真实数据；
- 系统日历写入 `[GDUT]` 事件；
- 今日卡片添加到桌面；
- 进程重启后首次同步自动登录。

### M8 回归（真机验收通过）

- 我的页标题栏扫码：URL → 浏览器、ISBN → 馆藏检索、其它文本 → 复制/搜索弹窗；
- 馆藏检索：五个字段、排序菜单、无限滚动、最近检索、书目详情按馆藏地分组；
- 电费查询：番禺校区 `areaId 136` 真实表号查询成功，余额/账单/抄表时间解析正确，
  跨校区自动回退与表号记忆正常；
- CalDAV：Radicale 单事件资源建/改/删、增量推送、清空远端；
- 校园数据卡片：三列数字随数据刷新（不再卡在首帧 `--`）。

### 离线回归

```bash
node entry/src/test/offline/run.cjs            # App 离线套件，Node >= 22.13
node entry/src/test/offline/run.cjs 事务        # 按名称片段筛选
DEVECO_HOME=/path/to/DevEco-Studio.app node entry/src/test/offline/run.cjs

cd server
go test ./...
go test -count=1 -race ./...
go vet ./...
gofmt -l .
```

- App 离线套件直接转译 `entry/src/main/ets` 源码，用内存替身隔离网络/Preferences/系统能力；事务套件用
  `node:sqlite` 内存库验证 SQL/事务行为，不启动 hvigor、不联网、不访问真实账号/课表/日历/沙箱；
  套件清单、双时区运行方式与覆盖限制见 [`entry/src/test/offline/README.md`](entry/src/test/offline/README.md)；
- 仅使用 Node 内置模块与 DevEco 自带 TypeScript；`DEVECO_HOME` 指定 DevEco 位置，`OFFLINE_TEST_TIMEOUT_MS` 调超时；
  历史备份样例在 `entry/src/test/fixtures/`；
- 离线未覆盖真实 RDB 文件/迁移、ArkUI 渲染、真实系统日历/提醒与 Dot/CalDAV 网络，需真机/联调验收；
- Go 测试覆盖配置/token 校验、推送状态/补偿与调度边界，不访问教务或 Dot 远端。

### 已知阻塞

- **第二阶段真机验收**：RDB 事务/迁移重试、恢复/清空附属重试、系统日历/提醒增量更新仅在离线替身验证，
  尚未真机复测；外部推送客户端上传、本地 HTTP/HTTPS 接入与反代、旧 `cache.json` 迁移与 Go 服务状态边界待真机和真实 Dot/部署联调。
- **签名**：发版产物是 **unsigned HAP**，不再切换签名证书；本地签名使用 DevEco 自动生成的调试证书，仅用于侧载调试，
  不随发布包分发，详见 [`docs/SIGNING.md`](docs/SIGNING.md)。
- **代理提醒**：当前 Debug Profile 未开通代理提醒权益，`publishReminder` 返回 `1700002` / `notification not allowed`；系统日历提醒可用。
- **真实 XLSX**：解析器已实现，缺少真实文件端到端验证。
- **真机全量回归**：通知、横竖屏、生命周期、卡片尺寸、文件选择器仍需真机。

### GitHub Actions

- `.github/workflows/build-unsigned.yml`：push/PR/手动触发；
- 使用 `ErBWs/setup-ohos@v2` 安装 HarmonyOS SDK；
- CI 中移除 `signingConfig`，构建 unsigned HAP 并上传 Artifact；
- 不注入证书/密码；ArtiFact 为 unsigned HAP，侧载前需用本地 DevEco/自动签名重新签名，直接 `hdc install` 会报 `9568332`。

## 8. 发版检查清单

- [x] 应用名“工大助手”
- [x] 版本 `1.2.3`
- [x] 根目录 Logo 同步
- [x] 关于页/QQ 群/协议
- [x] 移除演示课程、自检页和测试文案
- [x] Debug HAP 构建
- [x] Release unsigned HAP 构建
- [x] 模拟器功能回归
- [x] 真机基础回归（登录/同步/课表/空教室/系统日历/卡片）
- [ ] 真机通知权益/代理提醒复测
- [ ] 真实 XLSX 导入验证
- [ ] 真实选课时段验证选课列表 / 提交 / 错误文案（当前仅在非选课时间验证过连通性）
- [x] 真机验证扫码：系统扫码 UI、我的页标题栏图标位置、其他 tab 不再出现图标、ISBN→馆藏、URL→浏览器、其他→弹窗
- [x] 真机验证馆藏检索：字段切换、排序菜单、无限滚动、最近检索、书目详情分组、在浏览器打开
- [x] 真机验证电费查询：开关免责弹窗、卡片显隐、真实表号读数解析、跨校区回退
- [x] 真机验证 CalDAV：增量推送、清空远端、错误文案
- [ ] CalDAV 首推 ~388 个事件的耗时（并发 3）与 Nextcloud/Baikal 兼容性
- [ ] 第一阶段修复真机回归（尚未验收）：CalDAV 索引迁移与失败保留、v1/v2/schema4/5 备份校验、ICS 时区、同步异常清理、空教室缓存未命中
- [ ] 第二阶段真机验收：真实 RDB 迁移中断重试与事务回滚（全量切换学期/按周同步/ICS/XLSX 导入/恢复/清空）
- [ ] 第二阶段真机验收：恢复/清空已提交后附属步骤失败提示与仅重试失败步骤，空成绩/体测缓存覆盖，系统日历/提醒清理
- [ ] 第二阶段真机验收：系统日历/提醒增量刷新（无变化零增删改、原地更新、旧映射接管、外部删除/非本应用事件保护、部分失败重试、权限拒绝/1700002）
- [ ] 外部推送客户端验收：默认关闭、令牌独立进 Asset Store、启用立即上传、手动重传、启动/本地变更/后台同步自动去重上传（仅当前学期表）
- [ ] 服务端/Dot 联调验收：`PUT /v1/timetable` 鉴权/2MiB 与字段校验/原子替换、旧 `cache.json` 仅磁盘沿用、变化推送 `push_pending` 补偿、状态落盘失败补写、`catch_up:false` 启动跳过与次日触发、本地 HTTP/HTTPS 接入与反代、容器端口按场景仅绑定回环或指定组网地址
- [ ] 电费查询的无效表号超时体验（当前 3 校区回退约 24s）
- [ ] 真机横竖屏/生命周期/文件选择器全量回归
- [x] 更新隐私说明并发布 unsigned HAP 与 Linux 服务端二进制（1.2.3）
- [ ] 真实 Dot 服务联调、日历真机视觉验收与完整真机回归

构建命令：

```bash
./scripts/build-debug.sh          # Debug
./scripts/build-debug.sh release  # Release
```

产物：`entry/build/default/outputs/default/entry-default-signed.hap`。

## 9. 隐私与安全

- 密码只存系统 Asset Store；
- 密码、Cookie、Token、验证码不进入日志、RDB、Preferences 或备份；
- 外部推送默认关闭，令牌独立保存在系统 Asset Store（`gdut_helper_dot_token`，页面不回显）；根地址、开关和状态保存在 Preferences（`dot_sync_settings`）；开启后仅向用户填写的服务上传当前学期表（手动课程、调停课、考试和学期信息，不含其它日程、备注和教务凭据）；地址支持 HTTPS 及仅限本机/私有网络的本地 HTTP，公网仍强制 HTTPS，地址规则与明文风险见 `server/README.md`；关闭/清除只停止手机上传，服务端仍按已存表定时推送；
- 文件通过系统选择器访问，不申请宽泛存储权限；
- 备份不含系统日历映射和登录凭据；
- 详细说明见 [`docs/PRIVACY.md`](docs/PRIVACY.md)。

## 10. 维护约定

- 外部接口变化只改 `services/{jxfw,jwcwx,tzcs,selection}`，页面不直接拼请求；
- 新 UI 遵循 `common/Theme.ets` 语义色和 4vp 网格；
- 列表 `ForEach` key 必须包含影响内容的状态，避免跨月/跨日复用旧节点；
- 课程/日程列表用 `common/RenderKey.contentSignature()` 把名称、地点、教师、节次、颜色、已结束状态拼进 key，
  否则编辑课程后列表沿用旧节点不刷新；
- 卡片数据通过快照文件传递，不使用主应用内存；
- 导入/恢复先预览，失败不污染数据库；
- 批量写库必须通过 `Database.transaction` 共享同一 `tx`，网络请求/预览/差异计算放在事务外；
  已提交的同步/导入/恢复/清空不得被后续偏好、缓存、系统日历/提醒或 CalDAV 失败回滚；附属步骤按项返回失败并支持独立重试；
- 系统日历/提醒映射必须保存业务键、指纹和系统 ID，按变化增量更新、失败保留旧映射、损坏 fail-closed；
  不要用 `exceptionId` 作为课程业务键，避免例外重建导致重复；
- 新增迁移必须提升 RDB/备份 schema 版本并保留旧版本读取路径；
- **多参数 `@Builder` 是按值传递**，参数变化不会触发重绘：异步到达的数据一律用独立组件的 `@Prop`，
  否则界面会卡在首帧的占位值（`--`）；
- HDS 标题栏对 `titleBar` 选项做增量应用：**`menu` 每次都要下发**（空数组即清空），
  否则上一个 tab 的动作会漏到其它页面；标题栏是带材质的覆盖层，别把控件画进它的高度范围；
- 镜像类数据（余额、电表读数、邮件类内容）不落盘、不进备份；只允许保存「地址/账号/上次状态」，
  密码统一进 Asset Store；
- 外部接口变化只改 `services/{jxfw,jwcwx,tzcs,selection,library,portal,electric,caldav,taskcenter}`。

## 11. 外部推送服务（`server/`）

Quote/0（Dot.）是 296×152 黑白墨水屏，内容由 Dot 云端下发，设备端没有定时器和脚本；
鸿蒙的延迟任务按应用活跃度限频（2h～48h，甚至禁止），撑不起「每天准点更新」。
因此提供用户自建的常驻服务 `server/`：手机端上传当前学期表，服务端定时渲染并推送到 Dot。

边界与取舍：

- **客户端是唯一数据源**：App 在「我的 → 外部推送」上传本地当前学期表（手动课程、单周停课/调课/补课、考试），
  不包含其它日程、备注和教务账号密码/Cookie/Token；服务端不再登录教务、不保存学校凭据；
- **接口与存储**：`PUT /v1/timetable`（HTTPS 反向代理或本地私有 HTTP + Bearer token，`Content-Type: application/json`，≤2MiB）单用户全量原子替换
  `state/cache.json`，成功返回 `200 {changed:boolean}`；字段非法/鉴权失败/超限保留旧缓存；旧版 `cache.json` 只能在磁盘沿用，不可直接作为 PUT 请求体；
- **不移植 RDB**：服务端用 `state/cache.json` 存学期表，`state/state.json` 存推送指纹、时段、待发送与错误状态；
- **卡片在服务端拼装**：`windowData` 由 Go 直接生成，不使用设备端 `$for`/`$ifAny`，避免模板语义歧义；
- **静态化设计**：卡片是推送那一刻的快照，倒计时只在推送时计算，页眉始终写完整日期便于识别过期；
- **凭证风险**：只保留上传令牌与 Dot 密钥，支持 0600 文件 / 环境变量 / systemd `LoadCredential`；
  只支持单用户自托管，不保存学校密码；
- **客户端触发**：个人页「外部推送」默认关闭；填服务根地址和令牌（令牌独立进系统 Asset Store，页面不回显）；根地址支持 HTTPS 及本地私有网络 HTTP（地址规则与明文风险见 `server/README.md`「令牌与访问地址」）；
  启用保存立即上传，支持手动重传；启动/本地课表变化/后台同步后自动去重上传当前学期，失败不影响本地流程。

工程约定：

- 服务端只接收学期表与推送卡片：不再包含 jxfw/CAS、`sync`、`debug-login` 命令或 `--no-sync` 参数；
- 上传接口：`PUT /v1/timetable`，Bearer token + `Content-Type: application/json` + ≤2MiB；单用户全量原子替换，
  `lessons`/`exams` 必填可空（不可为 null），同类 id 非空且唯一、名称非空、周次合法且不重复（`start_date` 可非周一、按所在周周一作第 1 周锚点），完整字段校验以 [`server/README.md`](server/README.md) 为准；
  内容变化才返回 `changed:true` 并触发调度，按内容指纹去重；
- `upload.listen` 默认 `127.0.0.1:8787`（`DOTD_UPLOAD_LISTEN`）；token 配置见 `server/README.md`；
  手机经私有组网直连时把监听改为仅绑定该组网地址（不要用 `0.0.0.0`），App 根地址与之一致（见 `server/README.md`）；公网仍通过 HTTPS 反向代理接入；容器默认只向宿主机 `127.0.0.1` 暴露端口，手机直连时改为仅映射指定组网 IP，容器内仍监听 `0.0.0.0:8787`；
- 推送失败分类处理：401/404 立即停（密钥或设备问题），429 按 `Retry-After`，5xx 指数退避；
- 推送状态边界：变化触发先持久化 `push_pending`，推送成功或指纹未变跳过时清除，失败保留并在后续 tick（节流）或重启后补偿；
  远端成功但状态落盘失败会返回错误，同时进程内保留已确认状态并优先补写，`dotd check` 暴露补写失败；
  DryRun 不请求远端也不改状态；`catch_up:false` 仅跳过启动时已过时段，后续 tick 不补推这些时段，
  未来时段/次日及运行中失败时段仍正常触发/重试；
- 内容指纹不包含「更新时间」，保持同一时段重复执行幂等；定时推送仍按 `schedule.times` 执行，上传变化不打乱计划；
- 时区固定 `Asia/Shanghai`，二进制内嵌 `time/tzdata`，容器里不需要额外安装；
- **设备端 padding 与 `h-full` 不能叠加**：`layoutFull` 再给根节点 `h-full` 会让内容比 296×152 高 10px，
  底部文字压行；padding 只放在根节点，`layoutFull` 用 `p-0`；
- 1-bit 屏上描边字体在 10–12px 会糊：默认用 `card.font: hybrid`（课程名保留 16px 粗黑作锚点，
  其余换点阵字体）；`text-pixel-16` 的中文字形是坏的，点阵大字用 `pixel-16-unifont`，
  小字用 `pixel-12-zpix`；`·` 中点会糊成黑块，用空格分隔；
- 寒暑假不从「教学周最后一天」算，而是取学期最后一个安排（最后一场考试结束日，否则最后一次课），
  `term` 末两位决定寒假/暑假；`holidays.yaml` 只放法定节假日，两者取更近的那个；

详见 [`server/README.md`](server/README.md)。
