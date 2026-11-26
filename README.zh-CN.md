# Codex Island

[English](README.md) | **简体中文**

Codex Island 是一个 macOS 顶部悬浮状态岛。默认保持收起，鼠标移入后展开，展示 Codex 账户额度、Profile 头像与昵称、累计及近期词元活动、实际词元用量与订阅内额度估算，以及最近三条会话各自的来源、精简模型名、推理强度、速度档位和累计词元。

账户、用量和会话索引来自本机 `codex app-server` 的只读接口；会话配置来自该会话本地 rollout 中最近一次 `thread_settings_applied`。Profile 昵称和头像通过 Codex App 当前使用的 Profile 接口按需读取，认证 token 只在请求期间保留于内存，不会写盘或输出到日志。程序不会解析会话消息正文，也不会调用消耗 reset credit 的接口。

## 模型与额度配置自动更新

在岛内设置中打开「模型与额度配置 → 配置」。应用读取官方 credits 费率、本地 Codex `model/list` 目录和 Artificial Analysis（AA）评分，不调用模型、不消耗额度。默认每 **7 天**更新，可改为 1～365 天，也可「立即更新」。应用在启动、唤醒和运行期间每分钟检查是否到期。自动刷新失败后，下次仍按设置的周期执行，重启沿用原计划。提前手动刷新成功会重新计算周期，失败则保留原定日期。

可写配置位于 `~/Library/Application Support/CodexIsland/CodexConfiguration.json`，包含模型能力、Token 单价、速度倍率、订阅估算基准、更新时间和更新周期。校验通过后原子写入，并立即刷新额度计算缓存，无需重启；费率和目录可独立更新成功。模型列表以当前账号的 Codex 目录为准，Fast 区域仅展示目录明确提供 Fast/priority 档位的模型；价格表本身不决定模型可用性。升级会清理旧版误导入的目录外条目，保留已核验的历史模型、手工订阅估算和更新周期。打包 JSON 提供首次运行的默认费率，也会在升级时补齐缺失费率。费率刷新失败时保留上次有效费率和更新时间。退役模型保留带核验日期的历史参考费率，未知模型显示无法估算。

订阅额度估算是项目参考值，并非官方账户余额。点击设置页额度卡片中的 Plus 数值，在浮层中编辑基准（默认 1250）并预览 Pro 额度，点击「保存」或按回车后立即生效并写入配置，无需重启。也可退出应用后手工修改 `subscriptionEstimates.plus.credits`，再重新打开。`subscriptionMultipliers` 定义 Pro 100 / 200 / 500 相对 Plus 的 10 / 20 / 50 倍，三个 Pro 档位不单独保存额度。升级旧配置时保留手工 Plus 值并迁移 Pro 倍率；自动刷新费率不会覆盖手工基准。真实剩余百分比仍来自账户接口。

旧版定期分析重置公告的功能已移除。主界面仍显示账户接口提供的下次重置时间和可用重置次数；配置自动更新不会创建模型分析会话。

## 界面预览

### 收起态

| 静默状态 | Token 消耗中 |
| :---: | :---: |
| ![Codex Island 收起态](docs/images/ui/compact.png) | ![Codex Island Token 消耗动效状态](docs/images/ui/compact-consuming.png) |

### 展开态

词元模式：

![Codex Island 展开态总览](docs/images/ui/dashboard.png)

额度点模式：

![Codex Island 额度点模式](docs/images/ui/dashboard-credits.png)

> 截图由内置离屏预览生成，其中的额度、词元、套餐、日期和会话内容均为演示数据。词元模式显示实际用量和剩余额度百分比；额度点模式额外显示估算余额。详见[统计与估算说明](docs/token-estimate.md)。

### 设置

![Codex Island 设置面板](docs/images/ui/settings.png)

## 词元与额度点

顶部“词元 / 额度点”切换会同步改变剩余用量、30 日 / 48 小时柱图及会话列表中的累计消耗。图表和会话消耗保留一位小数，数值为 0 时显示 `0`；估算的剩余额度点按整数显示。

- **词元**：显示模型实际处理的 Token 数。括号内的数字是本机调用的订阅内额度估算，颜色跟随所选主题。
- **额度点（Credits）**：按每次调用记录的模型与速度档位估算订阅内用量。普通输入、缓存输入和输出分别计算，输出包含推理词元。
- **标准 / ⚡实际**：两项均为订阅内用量估算。标准按 Standard 计算，实际按调用记录的速度档位计算。例如标准为 100、Fast 倍率为 2.5 时，实际为 250，额外用量为 150。实心柱表示标准，空心轮廓表示实际，两项可独立开关。
- **本机统计范围**：图表及会话的额度点仅从本机日志计算，不包含其他电脑的消耗。账户 Token 可能包含其他设备，与本机数量不一致属于正常情况。本机部分调用无法计价时，以 `≥` 标明已知小计；完全没有必要明细时显示 `—`。
- **剩余额度点**：以配置中的 Plus 额度为唯一基准，默认 1,250；Pro 100 / 200 / 500 分别按 10 / 20 / 50 倍估算为 12,500 / 25,000 / 62,500，再乘以当前主额度剩余百分比。例如 Pro 200 剩余 97% 时显示 `≈ 24250 额度点`。徽标按订阅枚举展示（`prolite` → Pro 100、`pro` → Pro 200、`promax` → Pro 500）。这是项目指定的估算口径，并非账户接口返回的额度点余额；其他未配置套餐显示 `—`，剩余百分比照常展示。

会话悬浮详情以“累计消耗”展示，当前模式的数值在前，另一种用量放在括号中。词元与额度点均跟随所选主题色，额度点余额、图表、图例和模式切换也使用相同配色。详细公式、数据边界与费率来源见[统计与估算说明](docs/token-estimate.md)。

内置配置记录各条费率的核验日期，并为旧模型保留历史参考费率。

- [模型 Credits 费率表](https://learn.chatgpt.com/docs/pricing#token-rates)：按每百万普通输入、缓存输入和输出 Token 分别列出费率。GPT-6.1 Terra 为 **25 / 1.25 / 125 credits**，三项均为 GPT-6.1 Sol（**50 / 2.5 / 250**）的一半；GPT-6 Sol 为 **50 / 5 / 250**。
- 按订阅内额度计算，GPT-6.2 Astra / Sol 的 Fast 倍率为 **2×**，Ultrafast 倍率为 **6×**。GPT-6 Astra 和 GPT-6.1 Sol 的 Ultrafast 倍率为 **8×**。购买的 credits、Enterprise 按量付费和 API Key 计费各有适用费率。 [官方速度倍率](https://learn.chatgpt.com/docs/pricing#speed-multipliers)

同一会话切换模型或速度档位时，按每次调用记录的设置分别估算后求和。计算公式为 `额度点 = Σ[(普通输入 × 输入费率 + 缓存输入 × 缓存费率 + 输出 × 输出费率) / 1,000,000 × 当次倍率]`。费率与速度倍率集中维护在随应用打包的 [`CodexCreditRates.json`](Sources/CodexIsland/Resources/CodexCreditRates.json)；运行时优先读取自动更新的 `CodexConfiguration.json`；计算规则保留在 Swift 中。内置和本地配置均无效时额度点显示无法估算。

## 安装与运行

建议优先拉取最新代码并在本机自行构建；也可以直接下载最新版本安装。

> [!IMPORTANT]
> 当前项目未使用 Apple Developer ID 证书签名，也未经过 Apple 公证。直接下载 DMG 时，macOS Gatekeeper 通常会提示无法验证开发者或存在安全风险。若希望避免这类下载来源校验提示，建议采用下面的本地构建方式。

### 推荐：拉取源码并本地构建

要求：macOS 13 或更高版本、Swift 6 工具链、本机已安装并登录 Codex CLI。

首次获取代码：

```bash
git clone https://github.com/daniel-weih/codex-island.git
cd codex-island
```

如果已经克隆过仓库，请先更新到最新代码：

```bash
git pull --ff-only
```

直接运行：

```bash
swift run
```

打包成 `.app`：

```bash
./scripts/package_app.sh
open "dist/Codex Island.app"
```

打包成带 App、DMG 文件与挂载卷图标的安装包：

```bash
./scripts/package_dmg.sh
open "dist/Codex-Island.dmg"
```

DMG 构建并校验成功后，`dist` 只保留 DMG 文件，清除本次临时构建产物、暂存应用、预览及其他非 DMG 输出；本次打包的临时工作目录在成功或失败后都会清理。两个打包脚本都支持向 `swift build` 透传参数，如 `--sdk /path/to/MacOSX.sdk`。

新构建的 DMG 中，双击 **Install Codex Island（安装或更新）** 即可安装到“应用程序”。安装器会校验新版本、正常退出旧版、原子替换并重新打开，保留账户和偏好设置；校验或替换失败时保留或恢复旧版。这个入口也可避开 Finder 拖拽覆盖时偶发的重名错误。“应用程序”快捷方式仍可用于手动安装。

安装器完成并打开应用后会自动退出、弹出本次安装的 DMG，不显示 Dock 图标。再次打开同一个安装器时，如果已安装应用的内容完全一致，只会打开该应用，不会重复安装或重启它。安装或打开应用失败时保留镜像；镜像仍被其他程序占用时也不会强制弹出。

推送与应用版本一致的 `vYYYY.MM.DD` 附注标签（同日后续构建使用 `vYYYY.MM.DD-N`）后，GitHub 会在 Apple Silicon 构建机上运行安装器检查并生成 DMG。标签说明用作 Release 更新说明，上传后的 SHA-256 与构建产物一致才会正式发布。
如需重新触发发布，可推送 `release/<tag>` 分支；流水线仍从既有标签构建，不会覆盖已发布的附件。

### 直接下载 DMG（备选）

**[下载 Codex Island DMG](https://github.com/daniel-weih/codex-island/releases/latest/download/Codex-Island.dmg)**

最新发布的 DMG 支持 macOS 13 及以上的 Apple Silicon Mac。安装包使用 ad-hoc 签名；首次启动若被 macOS 拦截，请在 Finder 中按住 Control 点按应用，选择“打开”。

### 开机启动

可在灵动岛设置中开启“开机启动”。默认关闭；开启后，应用只会在当前用户的 `~/Library/LaunchAgents/` 中写入 Codex Island 专用启动项，并从下一次 macOS 用户登录开始自动运行。启动项直接运行 Codex Island，避免 macOS 将后台项目显示为通用的 `open` 命令；旧版启动项会在新版启动时自动迁移并保持开启。该方式不要求 Apple Developer 证书或管理员权限；关闭开关只会删除 Codex Island 自己的启动项，不会影响其他登录项。

### 开发与验证

如果 `codex` 不在常见路径中，可显式指定：

```bash
CODEX_CLI_PATH=/path/to/codex swift run
```

运行离线检查，覆盖资源、安装器、解析与额度计算、截图、配置更新与迁移、运行时行为和打包：

```bash
./scripts/test.sh
```

配置检查默认使用离线样例。以下命令通过网络核验官方费率、已登录账号的 Codex 模型目录和 AA 评分。抓取或解析失败时返回非零退出码。官网未收录模型或明确给出空分属于有效结果。

```bash
./scripts/test-configuration.sh --live
```

真实 DMG 弹出和桌面应用启动检查在桌面会话中单独运行：

```bash
./scripts/test-installer.sh --integration
```

日常检查不会启动桌面测试应用。集成检查使用的应用保留在 Git 忽略的 `.build/installer-launch-fixtures` 目录中，避免 Finder 仍在读取时路径就被删除。

打包时还会通过应用的 `--check-resources` 检查实际加载和解码图片、提示音，不启动业务服务或播放声音。运行时从已安装应用自身定位资源：背景图不可用时省略显示，任务提示音不可用时回退到系统提示音。

只读检查本机 App Server 连接（不会打印 token、邮箱和会话正文）：

```bash
swift run CodexIsland --probe
```

渲染收起/展开、悬浮卡片、窄宽、无刘海、1x/2x 与数据边界状态的离屏预览矩阵：

```bash
swift run CodexIsland --render-preview dist/previews
```

## 当前能力

- 顶部居中、全 Space 可见的无边框悬浮面板，并适配刘海屏与普通外接屏
- 鼠标进入实体刘海区域自动展开，离开刘海和展开面板后自动收起
- 收起态左侧显示本机消息触发的全部模型调用当日 Token 新增量；检测到 Token 持续消耗时，粒子从刘海侧向当日用量方向流动；有会话执行时亮绿点，否则显示灰点
- 主额度的剩余比例、下次重置时间、相对使用节奏，以及额度点模式下的剩余额度点估算
- 词元 / 额度点切换联动每日、分时柱图和会话累计消耗；额度点按本机日志折算，分别展示标准费用与实际总消耗
- `rateLimitResetCredits.availableCount` 显示可用 reset 次数；悬停可查看全部可用次数的到期时间
- Profile 头像、昵称、账户累计词元，以及可切换的近 30 日每日 / 过去 48 小时每小时用量柱图；词元模式显示实际数量，额度点模式可展示标准费用、实际总费用或两者，并可悬停查看口径说明
- 点击展开态的非会话区域可激活 Codex App；右上角依次提供截图复制、打开 Codex 设置、打开灵动岛设置和退出按钮
- 灵动岛设置支持状态动效、Token 消耗动效、任务完成音效、品牌配色、界面语言、显示器选择与开机启动；任务完成音效与开机启动默认关闭；显示位置默认自动，也可固定到内建屏或任一已连接外接屏，目标屏断开时临时回退并在重连后自动恢复
- 配色旁的背景图开关默认开启并独立保存，关闭后可保留主题颜色而不显示背景图，切换主题也会沿用该偏好。
- Codex 账户套餐，以及最近三条 CLI/App 会话各自的来源、精简模型名（如 `5.6-Sol`）、推理强度和速度档位；执行中的任务优先展示
- 最近三条会话的近实时执行状态：执行中、空闲、已中断或失败
- 最近三条会话的累计 Token；悬停数值可查看输入、缓存输入、输出与推理输出明细
- 点击会话整行可通过官方 `codex://threads/<thread-id>` 深链在 Codex App 中打开
- 会话列表与执行状态每秒刷新，额度每 60 秒刷新，账户统计每 5 分钟刷新；无菜单栏图标或手动展示入口

> 执行状态来自 CLI 与 App 共同写入的本地 rollout 生命周期事件，通常会在 1 秒内更新。若 Codex 进程异常退出、没有写入结束事件，长时间无活动的未闭合任务会降级为“状态未知”，避免一直误报为“执行中”。

## 数据边界

应用通过 stdio 启动一个本地 `codex app-server` 子进程，完成 `initialize` 后定期调用：

- `account/read`
- `account/rateLimits/read`
- `account/usage/read`
- `thread/list`

配置更新还会读取 `https://learn.chatgpt.com/docs/pricing.md`，并通过独立的短时 App Server 连接分页调用 `model/list`。更新结束后关闭该连接，不启动模型推理。

所有业务调用均为只读。为取得 App Profile 昵称和头像，程序通过本地 App Server 的 `getAuthStatus` 临时取得当前 token，然后请求 Codex App 当前使用的 `/wham/profiles/me`；网络会话使用无 Cookie、无磁盘缓存的临时配置，401 时最多刷新 token 并重试一次。该 Profile 路径不是公开契约，失败时自动回退为“Codex 用户”和昵称首字母占位，不会读取本机账户名或系统头像，也不影响额度、用量和会话状态。

程序还会在 `$CODEX_HOME/sessions` 与 `$CODEX_HOME/archived_sessions` 中只读发现本机 CLI/App 会话、Fork 与子代理，并扫描对应 `.jsonl`；最近会话通过 `thread/list` 的 `source` 标记为 `TUI` 或 `APP`，同时只提取模型设置、带时间戳的 `token_count` 累计用量及 `task_started`、`task_complete`、`turn_aborted`、`error` 生命周期事件。当日和近 48 小时分时用量按每次模型调用后累计值的正向增量计算，重复通知不会重复计数；词元图表始终使用实际数量；速度倍率用于估算 ChatGPT 订阅内用量，需有适用的模型费率和速度倍率。Fork 从自己的 `session_meta` 创建时间开始计入，子代理则从首个 `inter_agent_communication_metadata` 活动边界开始计入，因此不会重复统计时间戳被重写的父会话历史。

本地 rollout 解析使用滚动内存缓存：未变化的文件只检查元数据，追加内容只从上次文件末尾继续读取，跨小时或日期时仅裁剪过期桶，不再重新扫描最近 30 天。今日柱与收起态今日数值都使用该本地实时结果，之前日期仍来自账户日汇总。最近会话列表、执行状态、累计词元和分时用量每秒刷新，本地全量会话索引每 15 秒刷新，额度保持 60 秒刷新，账户统计使用 5 分钟缓存，Profile 身份使用 15 分钟缓存。费率更新会使额度缓存失效，随后按当前费率和各次调用记录的模型和速度档位重新估算本机历史用量；不保存按调用日期划分的费率版本。退出应用时子进程会一并结束。

## 第三方素材

任务完成音效的默认音量上限为 20%，可在设置中调整。提示音取当前系统音量与上限中的较小值，系统静音时也静音。上限设为 20% 时，系统音量 1%、10%、50% 分别对应提示音 1%、10%、20%。应用无法验证设定的上限时会跳过播放。音效为 Pixabay 用户 EdR 创作的 “8-bit Jump 001”。素材来源及许可信息见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
