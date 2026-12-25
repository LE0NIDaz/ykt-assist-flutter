# 雨课堂助手（Flutter / iOS + Android）

**非官方客户端，与雨课堂官方无关。**

## 快速开始

- **下载安装包**：<https://github.com/LE0NIDaz/ykt-assist-flutter/releases/latest>
  - Android：`ykt-arm64.apk`（多数 64 位手机）或 `ykt-armv7.apk`（32 位老机型）
  - iOS：`ykt-assist-unsigned.ipa`（未签名，需要自签）

> 安装包只在本仓库的 Releases 页面发布；若从其他渠道付费获取，建议先核对来源。
- 首次打开先在 **登录** 页用扫码或 Cookie 登录（账号密码 / 短信登录需要过人机验证）
- 想要云端签到：按下方「构建」里的说明部署 `server/cloudflare` 的 Worker，再在 App 的
  **我的 → 云端签到** 页填 Worker 地址和口令
- 检查更新：「我的 → 设置 → 检查更新」，会打开 GitHub Releases 页面


## 上游项目

本项目的两个上游（感谢原作者）：

- [FirmPluvia/ykt_assistant](https://github.com/FirmPluvia/ykt_assistant)：独立 Android 雨课堂客户端（标准 / 荷塘 / 长江 / 黄河），支持签到入课、位置签到、AI 答题、动态与 PPT、定时签到与多账号同步，GPL-3.0。本项目的 Android 端基础功能与协议细节主要来自它。
- [AneryCoft/course_helper](https://github.com/AneryCoft/course_helper)：学习通 + 雨课堂课程管理工具，支持多账号操作、学习通签到/随堂练习、雨课堂动态二维码与位置签到、PPT 展示与课堂答题（延时提交），GPL-3.0。本项目的部分交互与多账号同步思路参考了它。

两个上游的版权与协议归各自作者所有，本项目只做移植与扩展，不代表上游作者。

## 来源与授权

本项目源码：<https://github.com/LE0NIDaz/ykt-assist-flutter>

> GPL-3.0 要求：分发二进制（IPA / APK）时必须同时提供完整对应源码。本项目非商业、免费分享，不提供担保。

## 功能

| 模块 | 已实现 |
| --- | --- |
| 登录 | 扫码登录、账号密码（手机号/邮箱）、短信验证码、Cookie、四种服务器、多账号 |
| 入课 | 正在上课列表、课堂 ID 入课、扫码入课（动态二维码走官方 scan 接口）、凭证复用 |
| 签到 | 动态二维码签到、位置签到（默认服务端坐标，可手改、可随机偏移 1~10000 米） |
| 课堂 | WebSocket 实时连接、跟随老师翻页、手动翻页、断线 5 秒重连、课堂结束提示 |
| 课件 | 整份课件浏览、单页保存、图片版 PPTX 导出、图片 ZIP 导出、历史课件 |
| 答题 | 单选 / 多选 / 投票 / 填空 / 主观题（含图片上传）/ 判断；倒计时；超时改补交 |
| AI | 兼容 OpenAI Chat Completions；严格 JSON 校验；可附带当前页图片 |
| 动态 | 最近动态分页、按类型筛选、历史课堂详情与签到状态 |
| 多账号 | 同服务器串行同步签到 / 同步答题 / 同步位置签到（各自凭证，不并发） |

### 相对原版新增的两点

1. **「全部题目」带 PPT 页码**：题目列表按课件页序排列，每条显示 `P3 · 第 3 页`，并标出未开放 / 进行中 / 已提交 / 已补交、AI 是否已缓存、是否有草稿。
2. **提前 AI 分析 + 缓存 + 自动提交**：题目没开放时也能点「AI 分析」，结果缓存在内存里；可以一键「提前分析全部」。
   自动提交是**一个总开关 + 一个延时**：`题目开放时自动提交缓存答案` 打开后，老师一发 `unlockproblem`，
   本机用缓存答案填入并提交；延时可选立即 / 3 / 5 / 10 / 20 / 30 / 60 秒，
   倒计时显示在课堂顶部和题目面板里，**这期间点「取消」、自己改这题草稿、或课堂结束都会撤销**这次自动提交。
   `分析后自动填入草稿` 是更保守的一档，只填不交。

## 构建

### 没有 Mac：用 GitHub Actions 出包

仓库自带 `.github/workflows/build.yml`，不需要本地装 Xcode。

**一条命令版**（建仓库 → 推送 → 触发构建 → 下载产物到 `dist/`）：

```bash
python tools/publish.py --token ghp_xxx            # 已有 token
python tools/publish.py --token ghp_xxx --private  # 建私有仓库
python tools/publish.py --token ghp_xxx --skip-push  # 只重新触发并取包
```

token 用 classic PAT，勾 `repo` + `workflow`。脚本用 Python 发 HTTP（这台机器 .NET TLS 访问 GitHub 会失败），
推送时强制 `http.sslBackend=openssl`，推完会把 `.git/config` 里带 token 的 remote 换回干净地址。

**手动版**：

1. 在 GitHub 新建仓库，把本目录推上去（public 仓库跑 Actions 不消耗额度；私有仓库 macOS runner 按 10 倍计费）。
2. 推上去后在 Actions 页面点 **build → Run workflow**（或打 `v1.0.0` 标签自动触发）。
3. 跑完在对应 run 的 **Artifacts** 里下载：
   - `ykt-assist-ios` → `ykt-assist-unsigned.ipa` 和 `ykt-assist-Runner.app.zip`
   - `ykt-assist-android` → `app-release.apk`
4. iOS 的 ipa 是**未签名**的，不能直接装。用 SideStore / AltStore / Sideloadly / 爱思助手
   之类的工具，配你自己的 Apple ID 重签后安装（免费账号 7 天需重签，付费开发者账号 1 年）。

工作流里同时会跑 `flutter analyze --no-fatal-infos` 和 `flutter test`，构建失败会直接报出来。
Flutter 版本固定为 `3.50.1`，要换版本改 workflow 里的 `flutter-version` 即可。

### iOS（本地，需要 macOS + Xcode）

```bash
flutter pub get
open ios/Runner.xcworkspace   # 选真机或模拟器，配好签名后 Run
# 或直接出包
flutter build ios --release
```

- 最低 iOS 15.0，已写在 `Runner.xcodeproj` 的 `IPHONEOS_DEPLOYMENT_TARGET` 里。
- **没有 Podfile**：Flutter 3.50 起这些插件都提供 Swift Package，工程走 Swift Package Manager，
  不需要（也不应该）再 `pod install`。以前手写的 Podfile 会让 Xcode 报
  `The sandbox is not in sync with the Podfile.lock`。
- 未签名 IPA 需自行签名（SideStore / AltStore / 自签工具）。
- 导出的 PPTX / ZIP / 单页图片在应用沙盒 `Documents/exports/`，已开启 `UIFileSharingEnabled`，
  可以在「文件」App → 我的 iPhone → 雨课堂助手 → exports 里直接取。

### Android

```bash
flutter build apk --release
```

首次跑请确认 `android/app/build.gradle.kts` 里的 `applicationId`（默认 `com.ykt.ykt_assist`）。

## 已知限制

- 账号密码 / 短信登录需要腾讯人机验证（`lib/ui/captcha_page.dart`）；验证框加载失败时请改用扫码或 Cookie 登录。
- 动态缓存只做了分页，没有离线快照（原版的加密本地缓存、游标缺口补齐等未移植）。
- 非官方接口：雨课堂服务端调整可能导致部分功能失效，以实际响应为准。

## 目录

```
lib/
  core/       servers, http(dio+cookie), cookies, prefs, errors
  models/     user, course, credential, presentation, quiz, feed, location
  api/        auth, courses, lesson, slides, quiz, feed        （协议层）
  ws/         classroom_socket                                 （WebSocket hello / 事件）
  state/      accounts, credentials, classroom, ai, sync        （控制器与存储）
  export/     slide_export                                     （PPTX / ZIP / 单页）
  ui/         courses, classroom, quiz_panel, feed, profile, login, settings, scan
```

## 许可

本项目以 **GPL-3.0** 分发（见 [LICENSE](LICENSE)）；
分发二进制时必须同时提供完整对应源码，并保留原作者版权声明。

## 免责声明

本项目仅供个人学习与技术交流，请勿用于商业用途。

- 本项目与雨课堂、学堂在线及其关联方没有任何关系，未获其授权或认可；相关商标与接口的权利归其权利人所有。
- 本项目是非官方第三方工具，使用雨课堂平台接口属于非官方用法，账号存在被风控、限制或封禁的风险；使用本项目产生的任何后果（包括但不限于账号风控、数据丢失、功能失效）由使用者自行承担。
- 软件按「现状」提供，不附带任何明示或默示的担保。
- 请遵守所在学校及平台的规定；请勿用于作弊、代考、批量代签或其他不当用途。
- 本项目以 GPL-3.0 授权：可以修改、再分发，但再分发时须保留本声明、附上完整对应源码，并沿用同一许可证。

