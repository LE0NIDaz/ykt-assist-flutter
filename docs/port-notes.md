# 移植对照表

原项目：`FirmPluvia/ykt_assistant`（Android，Java，单 Activity + 自绘 View）。
新项目：`ykt_flutter`（Flutter，iOS + Android）。公共协议依据 `ykt_assistant/docs/rain-classroom-api.md`。

## 功能对照

| 原版功能 | 原版实现 | 新项目实现 | 说明 |
| --- | --- | --- | --- |
| 二维码登录 | A05 + A06 长轮询 | `api/auth.dart` + `ui/login_page.dart` | 30 秒长轮询，50001 提示换码 |
| Cookie 登录 | 粘贴 Cookie 后 A04 校验 | `loginWithCookies` | 只接受 Cookie 文本，拒绝整段报文 |
| 密码 / 短信登录 | A01 / A02 / A03 + 腾讯验证 WebView | `login_page.dart` + `captcha_page.dart` | 验证组件只在受限 WebView 里跑，回调取 ticket / randstr |
| 多账号 | 自建 AccountStore | `state/accounts.dart` | 按「服务器 / user_id」隔离，Cookie 持久化 |
| 课程与正在上课 | A11 + A12 | `api/courses.dart`、`ui/courses_page.dart` | 按 courseId 关联 |
| 课堂 ID 入课 | 校验 1~10 位数字 | `isValidLessonId` + 确认弹窗 | 与课程 ID / 班级 ID 不做猜测 |
| 扫码入课 | ZXing + A14 | `ui/scan_page.dart` + `resolveDynamicQr` | mobile_scanner，官方 scan 接口解析 |
| 签到入课 | A13，保存 Bearer + lessonToken | `api/lesson.dart` + `CredentialStore` | 凭证按账号 / 课堂永久保存 |
| 位置签到 | A15 + A16，可自定义坐标 | `ui/classroom_page.dart` 的 `LocationSheet` | 默认服务端坐标，支持随机 1~10000 米 |
| 动态二维码签到 | A14 + A13 | 同扫码入课 | 50070 提示先扫码 |
| 实时课堂 | WebSocket hello / unlock / slide | `ws/classroom_socket.dart` + `state/classroom.dart` | 断线 5 秒重连、结束事件处理 |
| 课件 | A17 | `fetchLivePresentation` | 跟随老师翻页 / 手动翻页 |
| 历史课件 | classroom-report/student/ppt | `fetchHistoryPresentation` | 按 visible 过滤页面 |
| 课堂答题 | A18 / A19 | `api/quiz.dart` | 超时自动改用补交 |
| 题型支持 | 1~6 | `ProblemType` + `AnswerDraft` | 单选/多选/投票/填空/主观/判断 |
| 主观题图片 | 七牛两步上传 | `uploadAnswerImage` | 本机缩放后上传，拼 `result.pics` |
| AI 分析 | 兼容 OpenAI 接口 + 严格 JSON | `state/ai.dart` | 校验 schema/题型/选项/空格数/置信度 |
| 动态列表 | activities/received + 游标 | `api/feed.dart`、`ui/feed_page.dart` | 游标不前进即停止 |
| 多账号同步 | 串行、各自凭证 | `state/sync.dart` | 签到 / 答题 / 位置，默认关闭 |
| User-Agent 设置 | 可改、可恢复默认 | `core/http.dart` 的 `RainHeaders` | 只允许可打印 ASCII，≤2048 |
| 课件导出 | 单页 / PPTX / ZIP | `export/slide_export.dart` | 自制最小 PPTX 写入器，已用 python-pptx 验证 |
| 更新检查 | 有道笔记 Base64 清单 | 未实现 | 私有构建不需要 |
| 动态加密缓存 | AES-GCM 文件缓存 | 未实现 | 仅内存分页 |

## 本项目新增

1. **全部题目带 PPT 页码**：`QuizListSheet` 按课件页序展示 `P{页} · 第 N 页`。
2. **提前 AI 分析并缓存**：`ClassroomController.prefetchAll` / `analyze` 对未开放题目也可用，
   结果存在 `QuizItem.aiSuggestion`。
3. **开放即自动填入 / 自动提交（带开关与延时）**：
   - `AiConfig.autoFill`：分析完成后写入草稿；
   - `AiConfig.autoSubmit` 是总开关，`AiConfig.submitDelaySeconds` 控制开题后等几秒（0~300，界面给 0/3/5/10/20/30/60）；
   - **队列串行**：`unlockproblem` 是一条条推送的，开题进队列逐题处理（分析 → 延时 → 提交），
     不再因为上一题还在跑就丢掉后面的题；失败自动重试一次（最多 2 次）；
   - 没有缓存答案时，开题瞬间现场分析再提交，不会静默跳过；
   - 提交走 A18（超时则 A19），并提示「已自动提交第 N 页答案」。
4. **课件在任何放映状态下都能看**：老师没开始放映或已结束放映时，`hello` 不带 `presentation`，
   客户端从 `timeline` 反向找最后一个 `slide` 事件的 `pres` 恢复课件，并把页码停在老师最后那一页
   （`models/timeline.dart`，有单测）。
5. **PPT 两种浏览方式**：翻页 / 卷轴；课堂页把「老师当前页」和「我看的页」彻底分开，
   老师翻页不会自动拖动你正在看的那一页，偏离时底部出现「老师在第 N 页」按钮，点一下跳回去
   （一次性定位，不做持续跟随）；卷轴模式下老师那一页有高亮边框和「老师正在这一页」标注；
   课堂页允许横屏，背景跟随主题不再是纯黑。
6. **动态列表显示签到状态**：绿勾已签到 / 红叉未签到 / 黄问号未知（详情接口 500 或课堂进行中），
   限并发 3 条、缓存 10 分钟。
7. **课堂保活与常亮**：
   - 课堂页默认保持屏幕常亮（`wakelock_plus`）；
   - 「后台保活」可选开关：iOS 用静音音频 + `UIBackgroundModes: audio` 维持进程，
     登录扫码等待期间也会临时开启，离开登录页即关闭；
   - 下课后自动停止保活，省电。
8. **漏题补交**：可选开关，重连后按 `timeline` 找出离开期间开放过、未提交的题，用缓存答案走 A19 补交。
9. **凭证加密**：Cookie、课堂 Bearer / lessonToken、AI Key 存 Keychain / Keystore，
   旧明文自动迁移；加密不可用时退回 SharedPreferences 并在自检页标红。
10. **自检与接口诊断**：「我的 → 自检」逐项跑登录/课程/动态/凭证/课件/AI/存储；
    「接口诊断」保留失败请求的服务端原话。
11. **导出文件可见**：iOS 打开 `UIFileSharingEnabled`，导出件在「文件」App 里能直接拿到。

## 相对原版的取舍

- 没有复刻原版自绘 UI，改用 Material 3；iOS 上更接近系统风格，也便于后续维护。
- **后台保活不是系统级保活**：iOS 没有可靠后台执行，静音音频只能"尽量不被挂起"，
  长时间后台仍可能被系统回收；实时提交的前提是 App 还在运行。
- 未实现「动态」的离线缓存与游标缺口补齐，只做在线分页。
- 学习通相关代码（课程、签到、IM、题解等）全部不引入，仓库里没有任何 Chaoxing 接口。
