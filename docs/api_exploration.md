# 广工校园接口探索记录

状态：2026-11 整理。记录本项目已经接入或验证过的学校系统接口，供后续维护和适配使用。账号、密码、Cookie、ticket、令牌及真实记录、数量或样本值不写入本文档。

参考：

- Goke jxfw 接口调研：`https://github.com/xihale/goke/blob/main/docs/jxfw-gdut-api.md`
- Goke 空教室实现：`app/src/main/java/app/goke/jxfw/JwcwxClient.kt`、`core/src/main/kotlin/app/goke/core/jxfw/JwcwxClassroom.kt`
- 本项目的客户端、解析器与业务逻辑位于 [services/](../entry/src/main/ets/services/)。另见[门户与新闻](portal_data.md)、[图书馆](library_api.md)、[电费](electricity.md)和[隐私说明](privacy.md)。

## 1. 统一认证 CAS

入口：

```text
https://authserver.gdut.edu.cn/authserver/login?service=<URL 编码后的业务系统地址>
```

所有业务系统共用同一套金智 CAS，差别只在 `service`：

| 系统 | service |
|---|---|
| 教务 jxfw | `https://jxfw.gdut.edu.cn/new/ssoLogin` |
| 教室查询 jwcwx | `http://jwcwx.gdut.edu.cn/login/cas` |
| 体测 tzcs | 独立 ASP.NET 登录，不走 CAS |

流程：

1. GET 登录页，解析：
   - `pwdEncryptSalt`：本次登录的 AES key（16 字符）；
   - `execution`：表单动态值；
   - `captchaSwitch` / `checkNeedCaptcha`：是否需要验证码。
2. 密码加密：
   - 明文 = `randomString(64) + password`；
   - `AES-128-CBC/PKCS7`，key = salt 的 UTF-8 字节，IV = `randomString(16)`；
   - Base64 输出。
3. POST 登录页，字段：
   `username`、`password`（密文）、`captcha`、`_eventId=submit`、`lt`、`cllt=userNameLogin`、`dllt=generalLogin`、`execution`。
4. 成功返回 302，`Location` 为业务系统带 ticket 的地址；手动跟随重定向，直到业务域下发 `JSESSIONID`。

实现注意：

- `@ohos.net.http` 的 POST body 必须放 `extraData`；
- `maxRedirects: 0` 遇到 302 可能抛 `2300047`，用 `headersReceive` 捕获 `Location` / `Set-Cookie` 后手动跟随；
- `response.cookies` 是 Netscape cookie-file 格式（制表符分隔），不是 `Set-Cookie` 文本；
- 手动跟随重定向时，遇到 `http://jwcwx.gdut.edu.cn` 要立即升级为 `https://`，否则在模拟器上会连接超时。
- `loginForService()` 会在进入目标域后继续跟随一次 `/login/cas`，用于绑定服务端 CAS 上下文；提前停止会得到“已登录但接口返回 -403”。

## 2. 教务 jxfw

基址：`https://jxfw.gdut.edu.cn`，认证 Cookie：`JSESSIONID`。

模拟器只读联调中，成绩查询不带 Cookie 时实际返回 HTTP 200 登录页，其中也有短信验证码文案。客户端先识别完整登录页，再判断独立的短信验证提示。收到登录页、HTTP 401 或官方 CAS 登录跳转后，教务和教评共用一次进行中的登录，同账号恢复时保留页面状态。只读查询可以原参数重试一次，选课与教评提交不自动重发。

通用请求头：

```text
X-Requested-With: XMLHttpRequest
Accept: application/json, text/javascript, */*; q=0.01
Referer: <对应列表页>
```

### 2.1 课表

| 功能 | 方法 | 端点 | 说明 |
|---|---|---|---|
| 全学期课表 | GET | `/xsgrkbcx!xsAllKbList.action?xnxqdm=202601` | HTML 内嵌 `var kbxx = [...]` |
| 按周课表 | GET | `/xsgrkbcx!getKbRq.action?xnxqdm=202601&zc=13` | JSON `[[课程], [日期]]` |
| 考试安排 | POST | `/xsksap!getDataList.action` | `xnxqdm,page,rows,sort=zc,xq,jcdm2,order=asc` |
| 成绩 | POST | `/xskccjxx!getDataList.action` | `xnxqdm,page,rows=100,sort=xnxqdm,order=asc` |

字段与坑：

- `zcs`、`jcdm2` 是乱序逗号串，需要 split → 数字排序；兼容 `01-04` 区间写法。
- 全学期用 `jxcdmcs`（多教室逗号分隔），按周用 `jxcdmc`。
- `teaxms` 可能带 `[主讲]` / `[辅讲]` 后缀。
- 按周行没有 `kcrwdm`，跨周同步只能按（课程名、星期、节次）匹配。
- `tkbz` 不能作为调课标记。
- 开学日取按周接口 `data[1]` 中 `xqmc === "1"` 的 `rq`。
- 成绩 `rows` 中 `xf`、`zcj`、`cjjd` 可能是数字或字符串；缓考、未出分、被替代占位需要排除。

### 2.2 成绩

```text
POST /xskccjxx!getDataList.action
Content-Type: application/x-www-form-urlencoded; charset=UTF-8
xnxqdm=<term>&jhlxdm=&page=1&rows=100&sort=xnxqdm&order=asc
```

`GradeService` 最多拉 10 页并按 `term|code|name` 去重；GPA 只统计有绩点且通过（绩点 > 0 或分数 ≥ 60）的课程。

### 2.3 办事大厅成绩单（InfoPlus / e.gdut）

办事大厅服务目录中的“全日制本科生中文成绩单申请”（应用代码 `BKSZWCJD`）。成绩页优先查询教务；教务失败、无成绩或存在缺失单科成绩时，自动经完整 CAS/办事大厅会话访问官方申请流程 `GET https://e.gdut.edu.cn/infoplus/form/BKSZWCJD/start`，从加载壳页动态取得本次表单 render 地址，再读取成绩表；**不固定或猜测表单编号**。每次真正执行申请流程可能在学校生成一条未提交草稿，故客户端以缺失签名 `transcriptCheckedKey` 对同一缺失状态去重：普通加载首次自动尝试后复用结果，用户右上角原生刷新才允许重新尝试；仍无法补齐时提示“暂时无法查询成绩/部分课程成绩暂时无法查询”，页面不提供手动“成绩单直查”入口，也不自动填写或提交申请。

验证记录（不保存原始页面、个人记录或会话值）：

- 旧实现曾误把 `/start` 的 HTTP 200 加载壳页当作拒绝页：该壳页内嵌通用错误字典含 `ACCESS_DENIED`，但并没有表单编号；曾使用的固定数字仅是单账号曾打开的某个流程表单编号，不能证明通用，已从正式代码与文档中移除，不再持久记录。
- 真实流程已用模拟器已有系统凭据只读联调确认：`GET /infoplus/form/BKSZWCJD/start` 返回 200 HTML 加载壳页（含 CSRF meta、hidden `idc=BKSZWCJD`、`release`、脚本 `/infoplus/interface/start` 提交流程）；按壳页脚本提交一次 `POST /infoplus/interface/start` 得到 `errno:0` 和本次动态 render URL；随后 `GET` 该 render 页并由单次只读 `POST /infoplus/interface/render` 返回 `errno:0` 并解析出真实成绩行。未填写或提交表单，未记录真实表单编号/页面/会话值。

认证链路（e.gdut 使用独立 SSO OAuth + 学校 CAS，办事大厅与成绩单共用同一 e.gdut 服务会话）：

```text
GET  /taskcenter/workflow/index                 → 302 /infoplus/oauth2/authorize?...
GET  /infoplus/oauth2/authorize?...             → 302 /infoplus/login?...
GET  /infoplus/login?...                         → 303 /sso/oauth2/authorize
GET  /sso/oauth2/authorize                       → 303 /sso/login?x_started=true&redirect_uri=...
GET  /sso/login?x_started=true                   → 303 authserver.gdut.edu.cn/authserver/login?service=</sso/login?...&x_client=cas>
POST authserver 登录表单                         → 302 /sso/login?...&ticket=ST-...
GET  /sso/login?...&ticket=...                   → 302 /sso/oauth2/authorize?...&code=...
GET  /sso/oauth2/authorize?...&code=...          → 302 /infoplus/login?...&code=...
GET  /infoplus/login?...&code=...                → 302 /infoplus/oauth2/authorize?...
GET  /infoplus/oauth2/authorize?...              → 302 /taskcenter/wall/endpoint
GET  /taskcenter/wall/endpoint                    → 302（客户端不跟随该跳转）
GET  /taskcenter/api/me/apps                      → 200 JSON，errno=0 且包含 BKSZWCJD
```

注意事项：

- 预登录 `GET /infoplus/login?...` 下发的临时 `SESSION` 只保留在本次登录的内存里，仅向同域 `/infoplus/login?...&code=...` 回调带回，不发送给 CAS 的 ticket 请求或 `/sso/`。模拟器测试确认：丢弃临时会话后回调返回 403，即使响应带 Cookie 也不能判定成功；回调可原地认证临时会话，也可下发新 `SESSION`，只在确认回调返回 `code` 且 302 到预期官方 HTTPS 授权路径后接受。真实 taskcenter 回跳 `/infoplus/oauth2/authorize?...` 不带 `code` 查询参数，校验路径与 host 即可，不要求二次 code。
- 办事大厅授权入口、OAuth 授权页、bootstrap 与回调跳转均验证官方 HTTPS host/path；不跟随未知路由。表单使用的 `SESSION` 与同域路由用 `INGRESSCOOKIE` 仅保存在本次办事大厅内存会话内，不跨到教务、教评、二课、图书馆或门户；不保存或记录任何会话、票据或认证参数。
- 每次触发成绩单自动兜底前，先用系统已有账号密码建立全新办事大厅会话，并确认应用目录中有 `BKSZWCJD`。客户端只允许官方 HTTPS 下列路径：GET `/infoplus/form/BKSZWCJD/start`（精确，无 query）、GET `/infoplus/form/<正整数>/render`（可带查询参数，来自 `/start` 响应）、POST `/infoplus/interface/start`、POST `/infoplus/interface/render`。请求 `maxRedirects: 0`、关闭缓存；外部/非官方/异常路径/额外路由/多级渲染路径在发请求前拒绝。
- `/start` 加载壳页不执行页面脚本；解析其 CSRF meta、hidden `idc`（必须为 `BKSZWCJD`）、`release` 与 `/infoplus/interface/start` 标记，构造与页面一致的 `formData`（`_VAR_URL` 为 start URL、`_VAR_URL_Attr` 为 `{}`）后仅提交一次 `/infoplus/interface/start`。从响应 `entities[0]` 取动态 render 地址；`errno=0` 或 `ecode=INSTANCE_START_EXCEEDED` 且地址为合法官方 render URL 时使用，其余错误/非法地址失败关闭且不回显原始错误。
- 表单 render GET 或只读 render POST 若遇 401、明确官方登录跳转、登录页 HTML 或 `USER_LOGIN_REQUIRED`，可在尚未用完重试时重新完整登录一次并重读**同一个**动态 render 地址及新 CSRF；重新登录后绝不再次访问 `/start` 或重放 `/infoplus/interface/start`。`/infoplus/interface/start` 本身一旦执行且遇会话失效，抛出 `START_REPLAY_STOPPED_MESSAGE` 并停止，不自动重试，避免重复建草稿。
- 403、`ACCESS_DENIED` 与业务拒绝不触发重登。表单业务拒绝、已有草稿、缺 CSRF/步骤、步骤冲突、空白等返回固定安全提示，不把原始页面、错误文本或校验值带到界面。

数据接口：

```text
GET  /infoplus/form/BKSZWCJD/start
     → 200 加载壳页 HTML：CSRF meta、hidden idc=BKSZWCJD / release、接口标记
（若服务端 302 到同域合法 /infoplus/form/<正整数>/render，客户端接受该目标）
POST /infoplus/interface/start
Content-Type: application/x-www-form-urlencoded; charset=UTF-8
X-Requested-With: XMLHttpRequest
Referer: https://e.gdut.edu.cn/infoplus/form/BKSZWCJD/start
Origin: https://e.gdut.edu.cn

idc=BKSZWCJD&release=&csrfToken=<壳页 token>&formData=<JSON:{"_VAR_URL":"<start URL>","_VAR_URL_Attr":"{}"}>

→ JSON {errno:0, entities:["/infoplus/form/<动态编号>/render"]}（INSTANCE_START_EXCEEDED 时也复用已有合法地址）

GET  /infoplus/form/<动态编号>/render
     → 200 表单壳页 HTML：meta itemprop="csrfToken" 与 JS `formStepId`
GET 请求带办事大厅会话；不跟随 302；解析步骤与 URL 中编号必须一致
POST /infoplus/interface/render
Content-Type: application/x-www-form-urlencoded; charset=UTF-8
X-Requested-With: XMLHttpRequest
Referer: <动态 render URL>

stepId=<动态编号>&instanceId=&admin=false&rand=<随机数>&width=900&lang=zh_CN&csrfToken=<表单 token>
```

壳页解析兼容真实结构的单双引号/受限步骤声明、`csrfToken` meta 属性顺序、隐藏 input 与显式冲突拒绝；`formStepId=0` 仅在 URL 所指正数字步骤可验证时回退。

返回信封：

```json
{
  "errno": 0,
  "ecode": "SUCCEED",
  "error": "Succeed.",
  "entities": [{
    "data": {
      "fieldCJXXXQ": ["2026秋季"],
      "fieldCJXXKCBH": ["TMP0001"],
      "fieldCJXXKCMC": ["专业导论"],
      "fieldCJXXKCXZ": ["专业基础课"],
      "fieldCJXXCJ": ["76"],
      "fieldCJXXXF": ["1"],
      "fieldCJXXCJJD": ["2.6"],
      "fieldCJXXCJFS": ["百分制"],
      "fieldCJXXKSXZ": ["正常考试"]
    }
  }]
}
```

字段与坑：

- 成绩表格按列返回并行数组（`fieldCJXX*`），下标即行号；另有 `fieldZXF`（总学分）、`fieldPJJD`（平均绩点）等汇总标量，解析时不需要读取表单中的学号/姓名/学院等个人信息；
- 学期标签需要归一化：`2026秋季` → `202601`（当年 `YYYY01`），`2026春季` → `202502`（上一年度 `(YYYY-1)02`），`YYYY-YYYY学年第一/二学期` 同理；
- CSRF 校验失败返回 HTTP 200 + `{errno:10091, ecode:"SAFETY_PROTECTION_CSRF", entities:["<新 token>"]}`，同一只读 POST 用新 token 重试一次；`ecode` 为 `USER_LOGIN_REQUIRED` 表示会话失效；`ACCESS_DENIED` 归业务拒绝；
- 与 jxfw 成绩合并：按 `term + code` 匹配，编号为空时回退 `term + name`；已存在课程的 `category/studyMode/examType` 保留，成绩单的 `score/gpa/credit` 覆盖空值/旧值；刷新 jxfw 时保留成绩单已补齐的隐藏成绩与仅成绩单存在的课程；
- 当前实现：`services/taskcenter/EgudutTranscriptClient.ets`、`EgudutTranscriptParser.ets`、`EgudutSession.ets`、`services/jxfw/CasLoginService.ets`（`loginForTaskCenterTranscript`）、`services/grades/GradeMerge.ets`、`GradeService.syncTranscript`。实际只读联调只验证了记录时的账号与页面；正式安装包未再次直查，回归结果为离线测试加模拟器真实只读诊断。

### 2.4 选课（xsxklist）

| 功能 | 方法 | 端点 | 说明 |
|---|---|---|---|
| 可选课程 | POST | `/xsxklist!getDataList.action` | `sort=kcrwdm&order=asc&page=1&rows=20`，可选 `searchKey=kcmc&searchValue=<kw>`；返回 `{ rows: [] }` |
| 节次详情 | GET | `/xsxklist!getJxrlDataList.action?kcrwdm=<id>` | 返回数组，字段 `jxbmc/xnxqmc/zc/xq/jcdm2/zdjxcdmc/zdgnqmc/teaxms/jxhjmc` |
| 提交选课 | POST | `/xsxklist!getAdd.action` | `kcrwdm=<id>&kcmc=<name>`；成功返回纯文本 `1`，失败返回中文原因 |

本科公选课复用 `JxfwClient` 的教务会话。协议调研参考 [GDUTMeow/gdut-course-grabber](https://github.com/GDUTMeow/gdut-course-grabber)（AGPL-3.0）。入口在「校园 → 更多服务 → 选课助手」。

- 课程行用 `kcrwdm` 去重和提交，`kcmc`、`teaxm`、`kcflmc` 表示名称、教师和分类，`jxbrs`、`pkrs` 表示已选人数和容量。非开放时段可能返回空列表。
- 列表与提交的 `Referer` 为 `/xsxklist!xsmhxsxk.action`，详情为 `/xsxklist!viewJxrl.action?kcrwdm=<id>`。详情按星期、节次和地点合并周次，再用 `expandWeek` 预检本地课表冲突。
- 未登录时三个端点都可能返回 **200 + 登录页 HTML**。检查「使用统一认证中心登录」等页面特征。提交时会话失效应停止任务，避免自动重登后重放写请求。

#### 提交结果与执行限制

[SelectionParser](../entry/src/main/ets/services/selection/SelectionParser.ets) 负责分类，[SelectionEngine](../entry/src/main/ets/services/selection/SelectionEngine.ets) 按结果更新队列。

| 返回或异常 | 处理 |
|---|---|
| `1`、`您已经选了该门课程` | 记为成功，移出待处理队列并通知，可在任务结束后同步课表 |
| `选课人数超出` | 标记满员，保留在待处理队列 |
| `上课时间有冲突` | 停止该门，继续其余课程 |
| `超出选课要求门数`、会话失效 | 停止整个任务 |
| `当前不是选课时间`、网络错误 | 对应计数达到 20 次、8 次时停止任务 |
| 未知返回 | 关闭自动重试时标记该门错误，开启时连续 6 次未知结果停止任务 |

`SelectionClock` 对响应头 `Date` 采样 3 次，取往返耗时最短的样本校准时间。`SelectionWait` 用可取消的定时器分段等待，到点前复核时间。单账号顺序提交，优先模式只处理队首，普通模式逐轮遍历。轮间隔可设 300–3000 ms，每轮开始前检查 30 分钟和 2400 次请求的运行上限。

运行时请保持应用在前台。引擎可保持屏幕常亮，退后台只能申请短时延迟挂起（单次最多约 3 分钟），无法保证锁屏后准时执行。进程重启后，`SelectionRepository.markInterrupted` 将遗留的 `ARMED`、`RUNNING` 任务标为 `STOPPED`，由用户决定是否重启。请遵守学校选课规则，勿绕过验证或频率限制。

**待验证**　非选课时段只确认了连通性。仍需在开放时段核对批次参数、列表、提交结果、二次验证与错误文案，并在真机验证弱网、前后台切换和进程中断。专业选修、体育与研究生系统的适用性尚未确认。

## 3. 空教室 jwcwx

基址：`https://jwcwx.gdut.edu.cn`。认证与 jxfw 共用 CAS，但需要单独建立 jwcwx 的 `JSESSIONID`。

### 3.1 登录链路

```text
GET  https://authserver.gdut.edu.cn/authserver/login?service=http%3A%2F%2Fjwcwx.gdut.edu.cn%2Flogin%2Fcas
POST 同一地址（加密表单）
302  http://jwcwx.gdut.edu.cn/login/cas?ticket=ST-...
     ↑ 必须立即改成 https:// 再请求
302  /login/cas
     ↑ 再请求一次，绑定 LoginController 的服务端用户上下文
GET  /free-class-room/buildingData?jwCode=
     ↑ code=0 视为登录成功
```

关键点：

- 只跟随到 ticket 回调就停止，接口会返回 `{"code":-403,"message":"您无权请求该资源，请先登录"}`；
- 必须完成 `/login/cas` 的后续请求（即使该请求返回 500 页面，只要已拿到 `JSESSIONID` 即可）；
- `buildingData` 请求需要 `X-Requested-With: XMLHttpRequest`，否则可能拿到登录 HTML。

### 3.2 教学楼

```text
GET /free-class-room/buildingData?jwCode=
X-Requested-With: XMLHttpRequest
```

返回：

```json
{
  "code": 0,
  "message": "成功",
  "data": [
    {
      "jzwbh": "05",
      "jzwdm": "0005",
      "jzwmc": "教学三号楼(城)",
      "szxqdm": "1",
      "xqmc": "大学城校区"
    }
  ]
}
```

| 字段 | 含义 |
|---|---|
| `jzwdm` | 教学楼代码，后续接口使用 |
| `jzwbh` | 楼栋编号 |
| `jzwmc` | 楼名 |
| `szxqdm` / `xqmc` | 校区代码 / 校区名 |

### 3.3 教室列表

```text
GET /free-class-room/classroom/{jzwdm}?jwCode=
Accept: text/html
```

返回 HTML 表格，解析规则：

- 每行 `<tr>`；
- 教室名在 `<th class="js">...</th>`；
- 教室代码在任意 `<td>` 的 `class="qk-{roomCode}-..."`；
- 容量在 `data-rnrs="223"`；
- 同一教室可能在多个节次单元格重复出现，按 `roomCode` 去重。

输出：`{ code, name, capacity }`。

### 3.4 当天占用

```text
GET /free-class-room/classroomUsedData?jwCode=&jzwdm=0005&rq=2026-11-24
X-Requested-With: XMLHttpRequest
```

返回：

```json
{
  "code": 0,
  "data": [
    {
      "dm": "3404218",
      "jcdm": "020304",
      "jcdm2": "02,03,04",
      "jxcddm": "011030201",
      "jxcdmc": "教3-201",
      "kcmc": "电影与深层心理学",
      "teaxms": "田老师",
      "jxbmc": "教学班482",
      "sknrjj": "五、好莱坞电影的批判性读解",
      "xq": "1",
      "zc": "8",
      "sytype": "1",
      "rs": 108
    }
  ]
}
```

| 字段 | 含义 |
|---|---|
| `dm` | 占用记录 ID |
| `jxcddm` | 教室代码，必须与教室列表的 `qk-` 代码对应 |
| `jxcdmc` | 教室名（借用/考试时可能为空） |
| `jcdm2` | 节次列表，优先使用，如 `02,03,04` |
| `jcdm` | 节次原始串，回退时按两位切分 |
| `kcmc` | 课程名（借用/考试可能为空） |
| `sknrjj` | 授课内容 / 借用原因 |
| `teaxms` | 教师 / 借用人 / 监考 |
| `rs` | 人数 |
| `sytype` | 1 课程、2 借用、3 锁定、4 考试、其他未知 |

解析后得到 `periods: number[]`，页面据此计算每间教室 1–12 节的空闲状态。

### 3.5 错误与会话

- `-403 您无权请求该资源，请先登录`：CAS 登录未完成上下文绑定，重新执行完整 ticket + `/login/cas` 链路；
- 302 到 `/login` 或 `authserver`：会话失效，需要重新 CAS；
- 其他 `code != 0`：接口层错误，按返回 `message` 展示；
- 建议 `登录 → 拉数据`，不长期保活；多端登录会互相踢掉 `JSESSIONID`。

## 4. 体测 tzcs

基址：`http://tzcs.gdut.edu.cn`，独立 ASP.NET 平台，不使用 CAS。

### 4.1 登录页

```text
GET /Src/PlatForm/user/Login_m.aspx?Mode=2&SchoolCode=84223B2F7B9F3A91A2F9913135761855
```

表单隐藏字段：

- `__VIEWSTATE`
- `__EVENTVALIDATION`
- `hidSchoolNo=13010`
- `hidCode=...`
- `hidRole=2`
- `drpRole=2`

可见字段：`username`、`password`、`vercode`、`BtnSubmit=登 入`。

密码加密：

- key = `SHA256(hidSchoolNo)` 前 16 字节；
- IV = `hidCode` 前 16 字节；
- `AES-128-CBC/PKCS7` → Base64。

验证码：

```text
GET /Src/PlatForm/user/GetCheckCode.aspx
```

返回 GIF 图片。验证码与登录 POST 必须使用同一个 `ASP.NET_SessionId`。

成功跳转：

```js
location.href = '../Personal/Index.aspx'
```

### 4.2 成绩页

| 功能 | 端点 |
|---|---|
| 当前学年 | `/Src/PlatForm/PHTest/PHTest_StudentScore.aspx` |
| 历史学年 | `/Src/PlatForm/PHTest/PHTest_StudentScore_H.aspx?DataYear=<year>` |

页面按测试项目表格输出：项目名、实测值、得分、等级、分值；解析时排除空项、性别不适用项（男生 1000 米/引体向上，女生 800 米/仰卧起坐/往返跑）和“标准分”等汇总行。

### 4.3 当前实现选择

App 内使用 WebView 打开官方登录页，用户手动完成验证码；登录成功跳转 `Personal` 后读取 Cookie，再用原生 HTTP 拉取成绩页。这样避免 ASP.NET 验证码会话不一致，也兼容页面改版。

## 5. HarmonyOS 适配要点

- 所有 POST 表单 body 使用 `extraData`；
- 302 需要 `headersReceive` 捕获，不能依赖 `maxRedirects` 自动跟随；
- `response.cookies` 需要同时兼容 Netscape cookie-file 与 `Set-Cookie`；
- 请求业务域前把 `http://jwcwx.gdut.edu.cn` 升级成 `https://`；
- CAS 登录后必须继续完成服务端的 ticket 回调，不能只拿 cookie 就返回；
- 会话失效时，允许自动恢复的只读请求最多重新登录并重试一次。提交类请求及已启动的办事大厅流程不得自动重放。
- 不要把密码、Cookie、ticket 写入日志或仓库。

## 6. 第二课堂（erke）

基址：`https://erke.gdut.edu.cn`。以下结论来自 HarmonyOS 模拟器真实只读联调，不包含写入操作。

### 6.1 登录与令牌

- CAS `service` 为 `https://erke.gdut.edu.cn/cgi/cas-login`；
- 回调 `/cgi/cas-login` 先返回 302，随后进入 200 页面；
- 页面以 `var token` 和 `localStorage.setItem('student-token',token)` 形式提供令牌；令牌格式为数字前缀与字母数字后缀用竖线 `|` 分隔；
- 后续接口携带 `Authorization: Bearer <token>`。

### 6.2 已联调只读接口

以下请求均返回 HTTP 200，响应信封为 `{status, result}`：

| 端点 | 已确认字段/结构 |
|---|---|
| `dashboard/index` | 概览中 `index.periods` |
| `course` | `course.items[].periods` 为数组 |
| `period` | `result` 为分组数组，每组内的 `items` 才是明细 |
| `activity/my` | 活动列表 |
| `activity` | `result.data` 为 Laravel 分页结构 |
| `activity/{id}` | 活动详情 |

补充：

- 活动分页实际 `pageSize` 未必被服务器采纳，分页解析不能假设固定页大小；
- 已联调的是只读查询；真实 401/会话失效、报名写请求与所有筛选条件均未验证，报名仍默认不发送写请求。

## 7. 教师评价（jxfw）

以下结论来自 HarmonyOS 模拟器真实只读联调，未进行提交。

### 7.1 名单与已评状态

- 入口页面：`/xswjxx!teaList.action`；
- 名单接口：`/xswjxx!getTeaDataList.action`；
- `teaList.action` 页面脚本中 `var finished = [{pdm:...}]` 与名单接口返回的 `rows` 按 `pdm` 匹配用于识别个人已评状态；
- `pjrs` 为总体统计字段，不能作为个人已评依据。

### 7.2 问卷读取

- 真实问卷 GET 请求：`/xswjxx!pjTea.action?` 后接 `encodeURI($.param(row))`；
- 响应可解析问卷 `wt` 及选项；
- 已评状态识别与已评课问卷解析均已有真实验证；真实待评数据与提交响应（包括 `savePj`）未验证，未发送任何评教提交。

## 8. 勤工俭学与排班导入

### 8.1 勤工俭学

- 当前实现以本地手动排班为主：`shift:` 前缀且 `source=MANUAL` 的手动课程计入，支持按本地停课/调课例外展开、月度工时与薪酬统计（1 节课按 1 小时可配置，默认时薪 23.7）；
- 设置存于 Preferences `workstudy_settings`，云端月度核对缓存存于 `workstudy_cache`（最多 24 个月，仅本机）；
- `WorkStudyCloudAdapter` 仅包含逻辑路由名（`api.student.base.info`、`api.student.work-study.job.apply`、`api.student.work-study.timesheet.items`、`api.student.work-study.timesheet.edit`）与注入式传输契约；真实学工系统登录取证、物理接口与写入未确认，运行时默认使用 `UnavailableWorkStudyAdapter`，不发起真实云端请求。后续接入仍须用户确认、仅补报缺失日期、不删除或覆盖远端既有记录。

### 8.2 排班导入

- 支持剪贴板/文本粘贴 CSV/TSV，以及系统文件选择器选择 `.csv`/`.tsv`/`.xlsx`；CSV/TSV 文本上限 500 行、200000 字符（文件 5MB），解析后先预览冲突，再在单个数据库事务中新增 `shift:` 前缀、`source=MANUAL` 课程，失败整批回滚，不覆盖已有课程；
- XLSX 复用共享 `XlsxParser`，仅支持单工作表表头列表；不支持原始矩阵、合并单元格跨节展开、多工作表人员匹配等复杂矩阵导入；
- 离线套件：`workstudy.cjs`、`shift-import.cjs`；均只使用本地替身与内存 Preferences/仓储，不验证真实设备文件选择器或真实学工系统。
