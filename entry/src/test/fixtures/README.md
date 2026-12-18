# 脱敏 fixture 说明

本目录保存广工教务、体测和空教室接口的**脱敏响应样例**，用于解析器单元测试和协议回归。M0 阶段只固化样例，不包含真实账号、Cookie、成绩或课表。

## 文件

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

## 后续使用

M1 引入本地单元测试框架（hypium）后，解析器测试应直接消费这些文件：

```text
fixture → Parser → 领域对象 → 断言
```

解析器不得依赖 UI、网络或数据库；真实网络响应先经脱敏再进入仓库。后续如果接口字段发生变化，先更新 fixture 和测试，再修改解析器。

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

以上样例用于离线解析器与接口形态回归，沿用本目录脱敏规则：姓名、学院、活动、社团、地点和编号均为虚构值，不包含真实账号、Cookie、`student-token`、Bearer 令牌、ticket 或请求头。样例按公开模型注释中的路径和字段构造，**不代表已与真实二课接口联调**；真实响应字段、分页/筛选参数和报名请求体仍需抓包或账号实测确认，确认后应同步更新样例与本说明。
