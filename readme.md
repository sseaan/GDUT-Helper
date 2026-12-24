<div align="center">

<img src="logo.png" width="112" alt="工大助手 Logo">

# 工大助手

**广东工业大学 · HarmonyOS NEXT 校园助手**

[![HarmonyOS NEXT](https://img.shields.io/badge/HarmonyOS-NEXT-0A59F7?logo=harmonyos&logoColor=white)](https://developer.huawei.com/consumer/cn/harmonyos/)
[![API](https://img.shields.io/badge/API-26%2B-2FB89A)](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/)
[![Version](https://img.shields.io/badge/version-1.2.4-black)](https://github.com/sseaan/GDUT-Helper/releases)
[![License](https://img.shields.io/badge/license-AGPL--3.0-blue)](LICENSE)
[![Build unsigned HAP](https://github.com/sseaan/GDUT-Helper/actions/workflows/build-unsigned.yml/badge.svg)](https://github.com/sseaan/GDUT-Helper/actions/workflows/build-unsigned.yml)

[功能](#功能) · [截图](#截图) · [快速开始](#快速开始) · [构建与签名](#构建与签名) · [隐私](#隐私与安全) · [开发文档](#开发文档)

</div>

工大助手通过学校统一认证同步课表和考试，导入后可离线查看。核心功能在手机上运行，只有可选的外部推送需要自建服务。成绩、门户与第二课堂的个人数据在进程内按账号隔离缓存 72 小时，支持手动刷新与失败保留旧值。

## 功能

| 模块 | 主要能力 |
|---|---|
| 今日与课表 | 今日、下一节课和本周概览，桌面卡片，手动课程，单周停课、调课、补课与授课内容编辑 |
| 日历与提醒 | 月视图和周视图，考试与日程，系统日历同步，本地通知，单向同步到自建 CalDAV |
| 校园 | 校园新闻、校园卡与校园网余额、空教室、体测、成绩/第二课堂/教评/体测缓存指标、宿舍电费与月账单（Beta，默认关闭） |
| 成绩与教师评价 | 成绩与 GPA，教务查询失败或成绩缺失时自动查办事大厅成绩单，问卷评分、快捷填充、单门或批量确认提交 |
| 第二课堂 | 模块进度网格与学时明细、我的活动、活动广场本地筛选与分页、活动详情、加入本地日程。报名接口待核实，暂不发送报名请求 |
| 图书馆与扫码 | 查看借阅与可借额度，按书名、作者、索书号或 ISBN 查馆藏。在「我的」扫码可查 ISBN、打开链接或复制文本 |
| 选课助手 | 搜索课程、查看节次、预检课表冲突、排队定时提交与结果通知。运行时需保持应用在前台，请遵守学校选课规定 |
| 勤工俭学 | 手动排班、请假与撤销、工时和薪酬统计，导入 CSV、TSV 或 XLSX 排班，生成手工核对清单。云端报送暂未开放 |
| 我的 | 头像、主题色与光感，JSON 备份恢复、ICS 导入导出、XLSX 导入，可选推送课表到 Dot. Quote/0 |

## 截图

下方为五个主页面的占位图，图片放在 [docs/screenshots/](docs/screenshots/)。

| 今日 | 课表 | 日历 | 校园 | 我的 |
|:---:|:---:|:---:|:---:|:---:|
| <img src="docs/screenshots/01-today.svg" width="150" alt="今日截图位置"> | <img src="docs/screenshots/02-timetable.svg" width="150" alt="课表截图位置"> | <img src="docs/screenshots/03-calendar.svg" width="150" alt="日历截图位置"> | <img src="docs/screenshots/04-campus.svg" width="150" alt="校园截图位置"> | <img src="docs/screenshots/05-profile.svg" width="150" alt="我的截图位置"> |

## 快速开始

1. 准备 HarmonyOS API 26 或更高版本的设备或模拟器。下载 [发布包](https://github.com/sseaan/GDUT-Helper/releases) 或从源码构建，按[构建与签名](#构建与签名)安装已签名的 HAP。
2. 在「我的 → 登录教务系统」完成统一认证，在同步页选择学期，预览并确认导入课表。
3. 按需开启系统日历、本地通知和桌面卡片，在「我的 → 外观」调整主题与动效。
4. 如需推送到墨水屏，先[部署 dotd](server/readme.md)，再在「我的 → 外部推送」填写服务根地址和令牌。

## 构建与签名

### 本地签名

使用 DevEco Studio 6.1 或更高版本及 HarmonyOS SDK API 26。首次构建或更换签名账号时，在 DevEco Studio 中完成以下设置。

1. 打开 **File → Project Structure → Signing Configs**，登录目标华为开发者账号。更换账号时先退出原账号。
2. 选择 `default`，勾选 **Automatically generate signature**，确认包名为 `com.gduthelper.app`，选择调试证书和设备。
3. 点击 **Apply/OK** 生成 `.cer`、`.p12`、`.p7b` 并更新 `.sign/sign-config.json5`。切换签名后执行 **Build → Clean Project** 再构建。

证书身份由签名账号和 Profile 决定，修改 `keyAlias`、文件名或 `vendor` 无法切换身份。请勿单独替换 `.p7b`、提交签名材料或在日志中记录账号和证书信息。

### 构建与侧载

在 macOS 仓库根目录执行。若 DevEco Studio 安装在 `/Applications/DevEco-Studio.app` 以外的位置，请先设置 `DEVECO_HOME`。

```bash
./scripts/build-debug.sh          # Debug
./scripts/build-debug.sh release  # Release
hdc install -r entry/build/default/outputs/default/entry-default-signed.hap
```

本地两种构建均使用调试签名，供模拟器或真机侧载。若代理提醒返回 `1700002`，请检查 Profile 是否开通 `reminder_capability`。系统日历提醒和即时本地通知仍可使用。

### CI 未签名包

[Build unsigned HAP](.github/workflows/build-unsigned.yml) 在 `main`、`master`、`dev` 分支的推送、拉取请求或手动触发时运行。工作流安装 SDK，执行双时区离线测试，移除 `signingConfig` 后构建 Release，上传 `gdut-helper-unsigned-hap` 制品。CI 无需证书和密码。

**未签名的 HAP 不能直接安装。** 请先在本地用 DevEco 的签名配置为下载的 `gdut-helper-unsigned.hap` 签名，或安装上面本地构建的已签名包。直接安装未签名包可能报 `9568332 install sign info inconsistent`。

## 隐私与安全

账号密码和外部推送令牌保存在系统 Asset Store。备份不含登录凭据和系统日历映射。文件导入导出使用系统文件选择器。

外部推送默认关闭。启用后，手机会把当前学期的课程、调停课和考试上传到指定服务。公网必须使用 HTTPS，明文 HTTP 仅限可信的本机或私有网络。各功能的联网范围、缓存和删除方式见[隐私说明](docs/privacy.md)。

## 开发文档

| 文档 | 查阅内容 |
|---|---|
| [开发与发版](agent.md) | 工程结构、数据模型、同步与迁移、维护约定、验收清单 |
| [界面设计](docs/design.md) | 主题、材质、图标、组件与动效 |
| [校园接口](docs/api_exploration.md) | 统一认证、教务、选课、空教室、体测、第二课堂、教师评价与勤工俭学 |
| [融合门户与新闻](docs/portal_data.md) | 校园数据卡片、新闻频道与 OAS 详情 |
| [图书馆](docs/library_api.md) | OPAC 登录、借阅与馆藏检索 |
| [电费查询](docs/electricity.md) | 电精灵会话、校区与读数解析 |
| [CalDAV](docs/caldav.md) | Radicale 实测结果、增量同步与失败处理 |
| [离线测试与样例](entry/src/test/readme.md) | 运行命令、测试范围、基准与脱敏规则 |
| [外部推送服务](server/readme.md) | dotd 上传接口、部署、迁移与故障排查 |

## 致谢

感谢 HarmonyOS、ArkUI 与 HDS 提供平台能力，感谢 Goke 的教务和空教室接口调研、XJAU-Helper 的界面设计参考、Helechron 的通知、ICS 与 CI 方案，以及所有提供反馈、课表样本和建议的同学。

## License

本项目采用 [GNU Affero General Public License v3.0](LICENSE)。

> 工大助手与广东工业大学官方无隶属关系。校园接口可能随学校系统调整而变化，请以实际服务为准。
