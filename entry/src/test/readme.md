# 离线回归与脱敏样例

[运行测试](#运行测试) · [覆盖范围](#覆盖范围) · [主机微基准](#主机微基准) · [脱敏样例](#脱敏样例)

## 运行测试

在仓库根目录使用 Node.js **≥ 22.13**（需要 `node:sqlite`）和 DevEco Studio 自带的 TypeScript 或本机可加载的 `typescript` 模块。安装位置不在默认目录时，用 `DEVECO_HOME` 指定 DevEco Studio 应用目录或其上级目录。

```bash
TZ=Asia/Shanghai node entry/src/test/offline/run.cjs
TZ=UTC node entry/src/test/offline/run.cjs
node entry/src/test/offline/run.cjs 同步 CalDAV
DEVECO_HOME=/path/to/DevEco-Studio.app node entry/src/test/offline/run.cjs 事务
```

[run.cjs](offline/run.cjs) 按名称片段筛选用例，匹配任一片段即运行。未设置 `TZ` 时默认使用 `Asia/Shanghai`。单例超时默认 5000 ms，可设置 `OFFLINE_TEST_TIMEOUT_MS`。超时记为失败，后续用例继续执行。[CI](../../../.github/workflows/build-unsigned.yml) 使用 Node.js 22.13 分别在两个时区跑全套，构建阶段切回 Node.js 20。

新增套件需导出 `{ tests }` 并登记到 `run.cjs` 的 `SUITES`。入口遇到文件缺失或无有效 `tests` 数组会报错。通过数量以本次执行输出为准。

## 覆盖范围

[harness.cjs](offline/harness.cjs) 转译 [ArkTS 源码](../main/ets/)，用内存替身隔离网络、凭据、文件、系统能力、定时器与部分仓储。事务套件在 `node:sqlite` 的 `:memory:` 库执行 SQL。转译仅移除独立的 `@Concurrent` 行，`taskpool.execute` 在同一进程运行函数或 `Task`。测试不启动 hvigor 或应用，不联网，不使用真实账号，也不写入应用沙箱。

| 套件（[offline/](offline/) 下的 `.cjs` 文件） | 主要检查 |
|---|---|
| `regression`、`transactions` | 异常快照保护、按周授课内容、备份兼容与校验、CalDAV 索引和失败重试、迁移、批量写入回滚、恢复与清空后的独立重试 |
| `agenda`、`today`、`widget` | 学期外事件、日期标记与列表一致性、今日空状态、卡片快照并发与原子替换 |
| `calendar`、`reminder`、`settings`、`term-selection` | 增量更新、旧映射接管、权限与开关回滚、自动同步、握姿订阅、学期选择 |
| `classroom`、`library-portal-auth` | 占用索引与乱序响应、区分缺缓存与空列表、服务独立认证、可信跳转与重试 |
| `xlsx`、`fileio` | 工作表、共享字符串、稀疏列与周次，文件大小与解压限制，短读写和资源清理 |
| `selection`、`dot` | 选课时钟校准、等待与取消、亮屏资源释放，外部推送地址和令牌、快照字段、上传去重与失败重试 |
| `transcript`、`transcript-shell` | 办事大厅 OAuth 与临时会话隔离、动态表单与 CSRF 校验、避免重复启动流程、成绩合并与补齐 |
| `erke`、`erke-cas`、`erke-progress` | 令牌提取、账号隔离、缓存与刷新、模块进度、活动分页、报名限制和本地日程去重 |
| `evaluation`、`evaluation-form` | 名单与已评状态、问卷、十进制计分、提交字段与逐门错误处理、写入不自动重试 |
| `workstudy`、`shift-import` | 工时与薪酬、请假撤销、云端适配器替身、CSV/TSV 排班解析、冲突预览和事务写入 |

真实 RDB 文件与迁移、ZIP 解压、文件选择器、任务池调度、权限弹窗、ArkUI 渲染、生命周期及网络联调需另行验收。校园服务的只读联调结果和未验证项见[校园接口](../../../docs/api_exploration.md)及[发版验收](../../../agent.md#发版验收)。Go 服务有[独立检查](../../../server/readme.md#离线检查)。

## 主机微基准

[performance.cjs](offline/performance.cjs) 独立运行，不加入 `SUITES`。

```bash
TZ=Asia/Shanghai node entry/src/test/offline/performance.cjs
TZ=UTC node entry/src/test/offline/performance.cjs
```

默认预热 5 轮，采样 25 轮，可用 `PERF_WARMUP`、`PERF_SAMPLES` 调整。每轮包含索引构建，检查结果一致性并报告 P50、P95 和主机环境。日程基准对 100 门课程、100 条例外和 2000 条事件逐日查询 140 天，空教室基准使用 100 间教室和 1000 条占用。仅断言计算结果，不设耗时阈值。需在真机另测帧耗时与耗电。

## 脱敏样例

以下文件均位于 [fixtures/](fixtures/)。解析器应能脱离 UI、网络与数据库直接读取样例并断言领域对象。协议变化时先更新样例和测试，再修改解析器。

| 文件 | 来源端点/页面 | 用途 |
| --- | --- | --- |
| `jxfw-all-kb.sample.html` | `GET /xsgrkbcx!xsAllKbList.action` | 全学期课表 `kbxx` 解析；覆盖乱序周次、多教室、教师后缀 |
| `jxfw-week.sample.json` | `GET /xsgrkbcx!getKbRq.action?xnxqdm=...&zc=...` | 按周课表 `[[课程],[日期]]` 解析与开学日推导 |
| `jxfw-exams.sample.json` | `POST /xsksap!getDataList.action` | 考试安排解析与稳定 ID |
| `jxfw-grades.sample.json` | `POST /xskccjxx!getDataList.action` | 成绩解析及 GPA 排除规则（缓考、未出分） |
| `tzcs-score.sample.html` | 师生云体测学年成绩页 | 体测 HTML 表格、BMI 合并行、总分/等级解析 |
| `backup-v2-schema4.json` | 1.1.0 (`7f05c6b`) 备份格式 | 历史 v2 / schema 4 空表默认设置备份，SHA-256 校验正文不含选课字段 |
| `backup-v1.json` | 旧版 `version: 1` 备份格式 | 兼容回归用空表默认设置备份，仍使用旧校验正文 |
| `jwcwx-buildings.sample.json` | `GET /free-class-room/buildingData` | 教学楼列表 |
| `jwcwx-rooms.sample.html` | `GET /free-class-room/classroom/{code}` | 教室列表与容量 |
| `jwcwx-occupancy.sample.json` | `GET /free-class-room/classroomUsedData` | 教室占用、节次与占用类型 |

## 脱敏规则

- 姓名统一改为“张老师/李老师/测试学生”等虚构值；
- 学号统一为 `3124000000` 一类虚构值；
- 不包含真实 Cookie、JSESSIONID、CASTGC、密码、验证码或请求头；
- 课程、成绩、教室和考试数据均为构造值，只保留真实接口的字段结构和边界情况；
- 新增 fixture 时必须确认不含个人身份信息，并在本文件登记来源与覆盖场景。

## 备份兼容样例

两份备份 json 均为离线构造的空数据样例，内容只有默认设置、空表和固定的 `exportedAt`，不含任何用户数据。`backup-v2-schema4.json` 对应 `7f05c6b` 的导出正文（`format/version/schemaVersion/exportedAt/semesters/periods/courses/exceptions/events/tombstones/grades/tzcs/settings`，不含 `selectionTask/selectionQueue`）；`backup-v1.json` 沿用同一旧正文但 `version` 为 1。校验和按该正文的 UTF-8 JSON 计算 SHA-256 后 Base64 编码；篡改与缺校验和/无校验和 v1 等场景在测试运行时基于这两份样例生成，不额外落盘。

## 办事大厅成绩单样例

| 文件 | 来源端点/页面 | 用途 |
| --- | --- | --- |
| `egudut-transcript.sample.json` | `POST https://e.gdut.edu.cn/infoplus/interface/render`（虚构成绩值） | 中文成绩单字段解析：学期标签归一化、成绩/学分/绩点数组、空绩点五级制作业 |
| `egudut-transcript-shell.sample.html` | 按 InfoPlus 渲染壳页字段构造的脱敏 HTML（不是真实页面） | 提取 `formStepId` 与 CSRF token；测试按场景在内存中生成动态步骤编号与 CSRF，不复用真实表单编号 |

样例中的课程、成绩、学号和 stepId 均为虚构值，不包含真实账号、Cookie、真实表单编号或流程实例数据。正式只读验证只记录字段形态与结果计数，未将真实页面、个人数据或会话写入 fixture。

## 第二课堂样例

| 文件 | 来源端点/页面 | 用途 |
| --- | --- | --- |
| `erke-overview.sample.json` | `GET https://erke.gdut.edu.cn/api/student/dashboard/index`（按公开协议线索构造） | 二课个人概览与累计学时解析 |
| `erke-modules.sample.json` | `GET https://erke.gdut.edu.cn/api/student/dashboard/course`、`GET https://erke.gdut.edu.cn/api/student/dashboard/period`（按公开协议线索构造） | 五大模块进度、学时分账与学时明细解析 |
| `erke-activities.sample.json` | `GET https://erke.gdut.edu.cn/api/student/activity`、`GET https://erke.gdut.edu.cn/api/student/activity/my`（按公开协议线索构造） | 活动分页、三种时间字段、校区/状态/报名字段解析 |
| `erke-detail.sample.json` | `GET https://erke.gdut.edu.cn/api/student/activity/{id}`（按公开协议线索构造） | 活动详情、正文、院系与参与记录解析 |

姓名、学院、活动、社团、地点和编号均为虚构值。禁止保存真实 `student-token`、Bearer 令牌或 ticket。构造样例只用于离线回归，真实只读接口的验证范围见[校园接口](../../../docs/api_exploration.md)。
