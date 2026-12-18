<div align="center">

<img src="logo.png" width="112" alt="工大助手 Logo">

# 工大助手

**广东工业大学 · HarmonyOS NEXT 校园助手**

课表 · 日历 · 校园服务 · 图书馆 · 成绩 · 空教室 · 选课

[![HarmonyOS NEXT](https://img.shields.io/badge/HarmonyOS-NEXT-0A59F7?logo=harmonyos&logoColor=white)](https://developer.huawei.com/consumer/cn/harmonyos/)
[![API](https://img.shields.io/badge/API-26%2B-2FB89A)](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/)
[![Version](https://img.shields.io/badge/version-1.2.3-black)](https://github.com/sseaan/GDUT-Helper/releases)
[![License](https://img.shields.io/badge/license-AGPL--3.0-blue)](LICENSE)
[![Build unsigned HAP](https://github.com/sseaan/GDUT-Helper/actions/workflows/build-unsigned.yml/badge.svg)](https://github.com/sseaan/GDUT-Helper/actions/workflows/build-unsigned.yml)

[功能](#功能) · [截图](#截图) · [快速开始](#快速开始) · [构建](#构建) · [文档](#文档) · [隐私](#隐私与安全)

</div>

## 简介

工大助手是面向广东工业大学学生的原生 HarmonyOS NEXT 校园助手，围绕“本地优先、少打扰、可离线查看”设计：

- 原生统一认证登录教务，同步课表、考试、成绩和学期；
- 课表、今日、日历、空教室联动，支持单周停课/调课；
- 校园新闻、校园卡、图书借阅、校园网余额集中查看；
- 选课助手：查可选课程、课表冲突预检、定时抢课与结果通知；
- 内置图书馆 OPAC，可查看当前借阅和可借额度，并按书名/作者/索书号/ISBN 检索馆藏；
- 核心功能不依赖自建服务端，账号密码只保存在系统安全存储；可选外部推送需自建 `server/`。

> 当前版本：`1.2.3`<br>
> 最低兼容：API 26（HarmonyOS SDK 26.0.0）<br>
> 开发/测试环境：API 26 / Mate 80 Pro Max 模拟器 / SGT-AL10

## 功能

| 模块 | 主要能力 |
|---|---|
| **今日** | 今日课程、下一节课、本周课程概览、跨天自动刷新 |
| **课表** | 周课表、单周停课/调课、手动课程、考试/日程、课程详情 |
| **日历** | 月视图 / 周视图、平面年月滚轮选择、课程与考试标记、日期高亮移动、新建课程/日程 |
| **校园** | 校园新闻、成绩/GPA、体测、空教室、更多服务（校园数据、图书馆 OPAC 与馆藏检索、选课助手、电费查询 Beta） |
| **第二课堂** | CAS 独立令牌、概览与模块进度、学时明细、我的活动、活动广场筛选与分页、活动详情、加入本地日程 |
| **教师评价** | 名单分组、问卷与精确计分、快捷填充、单门/批量确认提交、未评教成绩联动 |
| **勤工俭学** | 本地手动排班、月度工时与薪酬统计、请假与撤销、导入排班、手工核对清单；云端报送默认不可用 |
| **我的** | 姓名/头像、扫码入口、主题模式、三套主题色、沉浸光感强度、本地通知、数据备份、外部推送（默认关闭） |

其他能力：

- 统一认证 CAS 原生登录，支持自动重登；
- 我的页扫码入口：链接用系统浏览器打开、ISBN 直接查馆藏、其他内容可复制或搜索；
- 图书馆 CAS → 超星 passport → `jwt` 原生会话，馆藏检索走 OPAC 公开目录；
- 系统日历同步：标题为课程/日程名，备注为 `地点 · 教师 · GDUT Helper`；
- 本地通知：同步完成等即时提醒，不依赖代理提醒能力；
- 选课助手：课程搜索、节次详情、本地课表冲突预检、抢课队列、定时提交与运行日志；
- 第二课堂：复用统一认证账号换取独立内存令牌，查询概览、五模块学期进度、学时明细、活动广场与活动详情；可将活动加入本地日程；报名请求体未核实，默认禁用且不发送写请求；
- 教师评价：读取名单与问卷，支持三档快捷填充、精确十进制评分、单门/批量二次确认提交；写入不自动重试，结果不确定时提示到官方核对；
- 勤工俭学与排班导入：本地维护手动排班、请假撤销、月度统计与手工核对清单；支持粘贴 CSV/TSV 或选择 CSV/TSV/XLSX 课表并预览冲突、单事务导入为手动课程；
- 成绩单直查：成绩页优先查询教务，失败、无成绩或单科成绩缺失时自动经办事大厅动态读取成绩单补齐；同一缺失状态去重，仅在右上角手动刷新时重新尝试，页面无手动直查入口；
- 统一登录恢复：教务、教评、二课、图书馆、门户与空教室在会话失效时最多自动恢复一次，写操作不自动重放；今日页在已有课表但当天无课时显示“今天没有课程”；
- 数据迁移：JSON 备份/恢复、ICS 导出、ICS/XLSX 导入；
- 日历镜像：把课表单向同步到自建 CalDAV（Radicale / Nextcloud），增量推送、可清空远端；
- 电费查询（Beta）：宿舍电表余额与月账单，接口由电表服务商提供，默认关闭并需确认免责声明；
- 沉浸光感：跟随系统 / 精致 / 柔和 / 流畅；
- 桌面课程卡片与今日卡片；
- 教务同步的授课内容按周次隔离，支持在课程编辑页修改指定周内容；
- 可选外部推送（自建 `server/`）：在「我的 → 外部推送」填写服务根地址和令牌后，客户端上传当前学期表（含手动课程、停课/调课、考试）；Go 服务端定时渲染并推送到 Dot. Quote/0，默认关闭，服务端不保存教务账号密码。根地址支持 HTTPS 及仅限本机/私有网络的本地 HTTP（公网仍强制 HTTPS，HTTP 明文传输仅限可信私有网络），地址规则见 [`server/README.md`](server/README.md)；
- GitHub Actions 构建 unsigned HAP，下载后本地签名再侧载。

## 截图

> 以下仅预留底栏五个页面的截图位置，替换 `docs/screenshots/` 下对应文件即可。

| 今日 | 课表 | 日历 | 校园 | 我的 |
|:---:|:---:|:---:|:---:|:---:|
| <img src="docs/screenshots/01-today.svg" width="150" alt="今日截图位置"> | <img src="docs/screenshots/02-timetable.svg" width="150" alt="课表截图位置"> | <img src="docs/screenshots/03-calendar.svg" width="150" alt="日历截图位置"> | <img src="docs/screenshots/04-campus.svg" width="150" alt="校园截图位置"> | <img src="docs/screenshots/05-profile.svg" width="150" alt="我的截图位置"> |

## 技术栈

| 层级 | 实现 |
|---|---|
| UI | ArkTS / ArkUI / HDS（UIDesignKit） |
| 导航 | `HdsNavigation` + `HdsTabs` 悬浮底栏 |
| 数据 | RDB、Preferences、系统 Asset Store |
| 网络 | `@kit.NetworkKit` + CookieJar，原生 CAS |
| WebView | 校园新闻详情、图书馆统一认证兜底 |
| 系统能力 | CalendarKit、NotificationKit、WorkScheduler、FormKit |
| 构建 | hvigor / DevEco Studio / GitHub Actions |

## 快速开始

### 环境

- DevEco Studio 6.1 或更高版本
- HarmonyOS SDK API 26+（当前开发使用 API 26）
- 已配置 HarmonyOS 模拟器或真机

### 本地构建

```bash
# Debug
./scripts/build-debug.sh

# Release
./scripts/build-debug.sh release
```

产物：

```text
entry/build/default/outputs/default/entry-default-signed.hap
```

### 侧载安装

```bash
hdc install -r entry/build/default/outputs/default/entry-default-signed.hap
```

### 首次使用

1. 打开「我的 → 登录教务系统」完成统一认证；
2. 在同步页选择当前学期，预览后导入课表；
3. 可选开启系统日历同步、本地通知、桌面卡片；
4. 在「我的 → 外观」调整主题色、光感强度和页面动效；
5. 可选：在「我的 → 外部推送」配置自建 `server/` 的服务根地址（HTTPS 或本地私有网络 HTTP）和令牌，启用后自动上传当前学期表；本地 HTTP 地址规则与明文风险见 [`server/README.md`](server/README.md)。

## 构建

### unsigned HAP

仓库内置 [`Build unsigned HAP`](.github/workflows/build-unsigned.yml)：

- push / pull request / 手动触发；
- 使用 `setup-ohos` 安装 HarmonyOS SDK；
- 自动移除本地 `signingConfig`；
- 构建并上传 `gdut-helper-unsigned-hap` Artifact。

这条路径不接触证书和密码，适合构建留档和后续本地签名。  
> 注意：HarmonyOS 安装仍要求 HAP 签名；直接 `hdc install` 安装 unsigned HAP 会报 `9568332 install sign info inconsistent`，请用 DevEco/本地自动签名对下载的 HAP 重新签名后再侧载。

详细签名说明见 [`docs/SIGNING.md`](docs/SIGNING.md)。

### 项目结构

```text
entry/src/main/ets/
├── ability/                 # UIAbility 入口
├── auto/                    # WorkScheduler 自动同步
├── card/                    # 桌面卡片
├── common/                  # 主题、材质、导航、工具
├── components/              # 通用卡片、底栏图标、新闻卡片
├── data/                    # RDB 与仓库层
├── domain/                  # 课表/日程/同步模型与引擎
├── pages/                   # 今日/课表/日历/校园/我的及二级页
├── services/                # 教务、门户、图书馆、备份、通知
└── state/                   # AppStorage 状态与设置
```

更完整的开发记录和接口说明见 [`AGENT.md`](AGENT.md) 与 [`docs/`](docs/)。

## 隐私与安全

- 账号密码仅保存在系统 Asset Store；
- 密码、Cookie、JWT、ticket、验证码不写入日志、Preferences、RDB 或备份；
- 外部推送默认关闭；开启后仅向用户填写的服务上传当前学期表（手动课程、调停课、考试和学期信息，不含其它日程、备注或教务凭据），地址支持 HTTPS 及仅限本机/私有网络的本地 HTTP（公网强制 HTTPS，明文传输仅限可信私有网络，详见 [`docs/PRIVACY.md`](docs/PRIVACY.md)）；令牌独立保存在系统 Asset Store、不进入日志或备份；
- 备份不包含登录凭据、系统日历映射；
- 文件导入/导出通过系统文件选择器，不申请宽泛存储权限；
- 本地通知内容仅在设备本地生成；
- 详细说明：[`docs/PRIVACY.md`](docs/PRIVACY.md)。

## 文档

| 文档 | 内容 |
|---|---|
| [`AGENT.md`](AGENT.md) | 开发记录、架构、发版检查清单 |
| [`docs/DESIGN.md`](docs/DESIGN.md) | 设计基线：底栏、材质、图标、动效 |
| [`docs/PORTAL_DATA.md`](docs/PORTAL_DATA.md) | 融合门户与校园新闻接口 |
| [`docs/LIBRARY_API.md`](docs/LIBRARY_API.md) | 图书馆 OPAC 登录、馆藏检索与册信息接口 |
| [`docs/ELECTRICITY.md`](docs/ELECTRICITY.md) | 电精灵电表查询链路与实测坑位 |
| [`docs/CALDAV.md`](docs/CALDAV.md) | CalDAV / Radicale 实测矩阵与实现约定 |
| [`docs/API_EXPLORATION.md`](docs/API_EXPLORATION.md) | 教务/空教室/体测接口调研 |
| [`docs/SIGNING.md`](docs/SIGNING.md) | 签名与侧载说明 |
| [`server/README.md`](server/README.md) | 外部推送服务：上传接口、部署与迁移 |

## 致谢

- **HarmonyOS / ArkUI / HDS**：系统能力与组件基础；
- **Goke**：教务、空教室接口调研与交互参考；
- **XJAU-Helper**：悬浮底栏、材质与设置页设计参考；
- **Helechron**：沉浸光感、通知、ICS 与 CI 方案参考；
- 所有提供反馈、课表样本和建议的同学。

## License

本项目采用 [GNU Affero General Public License v3.0](LICENSE)。

> 工大助手与广东工业大学官方无隶属关系。校园接口可能随学校系统调整而变化，请以实际服务为准。
