# 构建、隔离测试与可见性

## 可执行文件不是完整应用

先读项目 `Package.swift`、`scripts/build-app.sh` 和 `scripts/test.sh`。本次验证环境为 macOS 15.6.1、Swift 6.2.4、完整 Xcode；目标最低版本为 macOS 14。这是已发生的验证记录，不保证其他机器具有相同 SDK 或架构输出。

本项目默认开发产物是 `dist/Paste2.app`，Bundle ID 为 `local.paste2.app`；正式安装到本机通常使用 `/Applications/Paste2.app`，详见 [本机安装与更新](local-install.md)。给另一台 Mac 安装时使用 `make package`，详见 [跨 Mac 分发](distribution.md)。SwiftPM 直接生成的命令行产物不能替代应用标识、图标、资源、登录项和系统权限的打包验收。

用户重新打开却没有新功能时，先比较运行副本与产物，不重复实现已有功能。`make install` 才会完成已安装应用的更新和重启；普通构建、测试、打包不会更新 Applications。相关停止条件和证据统一见本机安装参考。

## 默认架构与已有构建入口

默认目标固定为 Apple Silicon（arm64），包括给其他 Mac 安装；不再次询问架构，也不自行构建 Intel 或 Universal。当前 `scripts/build-app.sh` 的构建与 `--show-bin-path` 已同时显式使用 `--arch arm64`，直接复用脚本。此前 Xcode 后端未指定架构时曾生成双架构，不能仅凭宿主是 M 系列判断产物；最终用 `lipo -archs` 确认。

以下 `validation_dir` 应为已经完成存储预检的独立任务目录。沿用原缓存及资源复制、签名入口，无需再包装或覆盖 `swift` 命令：

```bash
bash scripts/build-app.sh debug "$validation_dir/build"
lipo -archs "$validation_dir/build/Paste2.app/Contents/MacOS/Paste2"
```

仓库或缓存涉及外接盘时，先按项目约定读取共用 [mac-disk-space 技能](/Users/whuanghkl/software/skills/mac-disk-space/SKILL.md)，核对源码、编译缓存、staging、应用包及迁移测试副本的真实落点。复用现有 `.build` 和已验证可用的缓存，将需要 POSIX 文件语义的封装/测试副本放到已核验的 APFS 落点；不为一次置顶修改重装依赖、清缓存或迁移整个仓库。只维护本文时不启动构建或磁盘审计。

## 已验证的 SwiftPM 资源问题

本次 native 构建后端生成的 `resource_bundle_accessor.swift` 首先从 `Bundle.main.bundleURL` 读取依赖 `.bundle`，随后回退到编译机的绝对 `.build` 路径：

- 把依赖 `.bundle` 放到 `.app` 根目录，会出现 `unsealed contents present in the bundle root`。
- 只移到 `Contents/Resources` 却不检查 accessor，可能仅因源码目录还存在而在开发机上运行，复制走后崩溃。

当前项目的解决方案是沿用 Xcode 构建后端，其生成的 accessor 包含 `Bundle.main.resourceURL`；将资源打入 `Contents/Resources`：

```sh
bash scripts/build-app.sh release
codesign --verify --deep --strict dist/Paste2.app
lipo -archs dist/Paste2.app/Contents/MacOS/Paste2
plutil -extract CFBundleIdentifier raw -o - dist/Paste2.app/Contents/Info.plist
```

脚本内部使用 `swift build --build-system xcode` 并用相同参数获取 `--show-bin-path`。不同 SwiftPM / Xcode 版本可能改变 accessor，升级构建链时重新检查生成文件。不要为消除签名错误取消严格校验，也不要硬改编译产物字符串或依赖绝对构建路径。

查找生成的 accessor 时先用 `rg --files --hidden .build/apple -g 'resource_bundle_accessor.swift' -g '!._*'`，再读取本次配置对应的文件；不要猜测中间目录层级。当前 Release 文件位于依赖各自的 `<依赖>.build/Release/<依赖>_Module.build/DerivedSources/` 下。

当前脚本会打包图标和第三方许可、进行 ad-hoc 签名，然后替换产物。ad-hoc 严格验证不等于 Developer ID 公证。架构以 `lipo` 结果为准，编译出的 Intel slice 不代表已在 Intel 机器实测。

## 应用正在运行时

构建脚本会在替换之前检测目标可执行文件，若正在运行则拒绝替换。`scripts/test.sh` 也会调用这个脚本并生成 Debug 产物，因此不是只读测试入口。

先确认精确 Bundle ID、PID 和 bundle 路径。用户已授权更新/重启时可对该副本正常退出、等待进程结束、再替换和启动；仅需验收时，构建脚本第二个参数可指定独立输出目录：`bash scripts/build-app.sh release "$validation_dir/build"`（先用 `mktemp -d` 创建 `validation_dir`）。此参数隔离 `.app` 输出，SwiftPM 仍复用项目 `.build`；无需另建工作树。`make package` 已使用这个入口。不要按模糊名称杀进程，不绕过保护覆盖正在执行的程序，也不要将一次重新授权当作所有后续更新都要重复询问的规则。

只改技能文件不需要重建或重启应用。外接盘可能产生 `._*` 元数据文件；项目已有忽略规则，勿当成源码加入版本控制。

完整冒烟已支持独立产物和证据目录，优先复用脚本的隔离入口：

```sh
PASTE2_BUILD_OUTPUT="$PWD/dist/validation" \
PASTE2_ARTIFACTS="$PWD/artifacts/validation" \
  bash scripts/test.sh
```

该脚本生成 Debug；交付 Release 时用 `bash scripts/build-app.sh release "$PWD/dist/validation"`，再对实际 Release 副本做迁移冒烟。不要用先前 Debug 的报告替代最终产物验收。

新增 Swift 文件后若仍报“找不到类型”，或测试成功却未运行新 suite，先用 `swift package describe --type json` 确认文件已属于正确 target，再检查实际编译与测试名称。曾在本项目外接卷上遇到构建计划未刷新，新云同步用例未被执行；确认是此情况后，`touch Package.swift` 再重跑对应构建可刷新计划而不改变清单内容。不要只看成功尾行或总数量，也不把刷新步骤固定化或先清空全部依赖缓存。

## 按证据验收

| 层次 | 验证方法 | 能说明什么 |
| --- | --- | --- |
| 核心行为 | `swift test -j 8` | 真实命名剪贴板、临时 SQLite 的行为 |
| 历史排序与滚动 | `HistoryStoreTests`、`HistoryExportTests`、`SelfTest.verifyHistoryReordering` / `verifyScrollToStart` | 持久化、迁移、真实 item provider 解码、连续往返后的原生滚动位置及快捷键；不等于系统鼠标拖拽实测，详见 [历史排序](history-ordering.md) |
| 局域网同步 | `LANSyncTests` 的真实回环 TCP 和一分钟定时用例 | 增量收发、重试去重、还原与冲突保护；不证明双机 Bonjour 发现 |
| iCloud 文件交换 | `ICloudDriveSyncTests` 的临时目录、数据库与共享收据 | 文件分页、缺项等待、去重/取消/隐私；不连接真实 iCloud，也不证明云上传完成 |
| 电量监控 | `BatteryMonitorTests` 与 `--self-test` 中的 `BatterySelfTest` | 阈值、5 分钟检查、高于 50% 的 10 分钟提醒、缩短周期的真实定时器、服务接线及通知授权/取消分支；不证明真实等待或系统横幅 |
| 分发结构 | 严格签名 + 复制到临时路径运行 | 应用结构、资源定位、可迁移运行 |
| action 接线 | 实际 NSMenu action、controller 按键入口 | 控件路径调用真实业务状态 |
| 历史卡片悬停居中与防抖 | `verifyHistoryCardHover`（`historyCardHover`）和按需开启的 `verifyHoverTracking`（`tabHoverTracking`） | 默认用模拟位置检查原生滚动、选中项和 Home 中断。开启窗口跟踪后再检查真实进入事件，见[悬浮接线与截图](../../paste2-native-gesture-verification/SKILL.md#验证悬浮接线) |
| 历史/临时标签与回到最左边悬浮、卡片单击即用 | `--self-test` 的 `SelfTest.verifyHoverAndSingleClick`、`verifyShelfGestures`（报告项 `tabHover`、`singleClickUse`），以及手动开启的 `PASTE2_HOVER_TRACKING=1`（`tabHoverTracking`） | 模型层的 100ms 与单击时序、真实视图在进程内合成点击下的行为、窗口服务器真实进入事件触发历史切换和回到首张卡片；不覆盖拖动中不切换、面板出现时静止光标不切换，也不等于物理鼠标验收，详见 [原生点击与悬浮手势的自测](../../paste2-native-gesture-verification/SKILL.md) |
| 直接粘贴回归 | `--self-test` 中的 `PasteSelfTest`：命名剪贴板与替换后的 `PasteEnvironment` | 目标捕获、共用 action、权限分支、焦点/计数冲突和取消；不证明系统事件已被外部应用接收 |
| 新设置接线 | `PasteSelfTest.verifyPlainTextPreference`、`SelfTest.verifyCloudSyncWiring` | 偏好/书签持久化、实际 action、队列和暂停/停止；不改用户真实偏好或云目录 |
| 截图标注回归 | `ImageAnnotationTests` 与 `--self-test` 中的 `ScreenshotSelfTest` | 像素导出、原生画布、编辑/完成/取消及隐私链路；不触发真实系统截图或授权 |
| 选区光标回归 | `ScreenshotSelectionTests` 与 `ScreenshotSelectionSelfTest` | 坐标、颜色/热点、隐藏面板事件与清理；不替换系统光标或证明真实多屏取图 |
| 原生视图 | `NSView.cacheDisplay` 后打开 PNG 检查 | 内容与布局绘制结果 |
| 系统可见性 | 当前 PID 的全量/屏幕窗口列表交叉核对 | 该时间点窗口是否在屏幕上 |
| 已运行副本中的入口 | `inspect-app.swift --require-control take-screenshot` | 只读确认具体控件及启用状态；不证明点击或截图成功 |
| 跨应用粘贴 | 用户授权后的专用目标应用实测 | 焦点恢复、布局、事件是否真正贴入 |

现有测试覆盖富文本/纯文本还原、多文件、保密标记、排除应用、暂停恢复、超限、去重、重启读取、字面量搜索和收藏保留。测试数量不是验收目标，以当前代码与输出为准。

已通过且源码未变的核心验证可以复用；后续仅调整应用层时，重建相应产物并复验受影响的应用路径。读取对应本次运行的报告和截图，不能用上一次遗留的成功报告覆盖本次失败。历史排序验收中曾出现一次既有电量提示用例失败，原样复跑通过；这不证明原因一定是等待时序，也不意味着以后可忽略该断言。保留首次失败日志、说明复跑条件；仍失败时定位具体状态，不通过连续重跑、放宽断言或加长固定 sleep 来代替调查。

历史/临时标签悬浮与单击即用的验收中，同一条电量断言 `silent system delivery or expired toast hid the persistent battery warning` 在约 25 次运行里出现了约 5 次。它位于 `BatterySelfTest.verifyPersistentWarning`，固定等待 3.1 秒让 toast 过期，余量约 100ms；失败时该断言之后的检查都没有运行。这个出现率没有在改动前的提交上单独统计，不能据此断定与改动无关或有关。遇到时按上面的做法保留日志并定位具体状态，不要把一次复跑通过写成全部通过。

另有一条曾经出现的 `reopening from images did not restore history` 已查明并修复，原因是搜索框同值回写触发了重载，见[面板重开与历史分组](clipboard-and-state.md#面板重开与历史分组)。要判断一次失败是不是本次改动引入的，用独立 worktree 构建改动前的提交做对照，做法和注意事项见 [paste2-native-gesture-verification](../../paste2-native-gesture-verification/SKILL.md)：先核对 `git log`，本机有外部进程会周期性地自动提交工作区改动，用 `git stash` 取基线容易误判。

完整测试包含真实等待约一分钟的同步用例；需要快速定位普通回归时，可按 [局域网同步](lan-sync.md) 选择过滤或跳过该用例，并在报告中说明。只断言 `interval == 60` 或通过 `SelfTest.verifyLANSyncWiring`，不能证明定时器实际触发。

保留隔离方式：

- 业务测试用唯一命名的 `NSPasteboard`，结束时 `releaseGlobally()`；不用 `pbcopy`、`pbpaste` 或 `.general` 覆盖用户剪贴板。
- 内存或临时数据库、独立 UserDefaults 域；演示样本只在显式 `--self-test` 分支生成。
- 同步测试用 `discovery: false`；应用级测试用 `networkDiscovery: false`，只连测试自己的回环端口，不发布 Bonjour 服务。命名剪贴板模拟新复制时先 `clearContents()` 再写入，以触发真实 `changeCount` 变化。
- 云同步测试另设 `automaticCloudSync: false` / `automatic: false`，注入普通临时目录并显式等待同步任务；不要借真实 iCloud 文件夹测试，也不要为拍设置图触发账户授权或选择文件夹。
- 单独创建 `AppModel` 的测试也需隔离电量读取、通知和语音；通常注入测试用 `BatteryMonitor`、`notificationEnvironment: .isolated` 和 `speechEnvironment: .isolated`，电量用例可注入记录调用的替身。关闭网络或云自动同步不会禁用默认开启的电量告警，详见 [电量监控与通知](battery-monitoring.md)。
- 复用 `SelfTest` 中的 `NSMenu.performActionForItem` 验证暂停/恢复接线。当前菜单栏按钮仅检查 image/target/action 存在，不能把它说成已验证物理点击。
- `PasteSelfTest` 调用真实 `AppDelegate.use`，通过 `model.pasteboard` 写入命名剪贴板，并替换权限、激活、等待和粘贴系统调用。测试模式默认使用 `PasteEnvironment.isolated`；不要为了跑通断言切换到 `.live`。具体用例和结果字段见 [直接粘贴排障与验证](direct-paste.md)。
- controller 的本地按键测试不是全局热键端到端测试；调用卡片共用 action 也不等于物理双击验收。测试模式不注册全局热键，不发出系统输入事件。
- 在自测里驱动点击或悬浮时，不移动用户光标，不向其他应用投递事件，也不点击真实面板：它是非激活 `NSPanel`，收到点击就会成为 key。承载手势的窗口必须是无边框、约 1% 不透明度、默认点击穿透；只有手动开启的 `PASTE2_HOVER_TRACKING=1` 检查会短暂关闭穿透，并且结束时立即 `orderOut`、恢复 `AXEnhancedUserInterface` 的原值和 `model.onUse`。

已有应用的迁移运行可单独验证，无需覆盖产物：

```sh
validation_dir="$(mktemp -d "${TMPDIR:-/tmp/}paste2-validation.XXXXXX")"
trap 'rm -rf "$validation_dir"' EXIT
ditto dist/Paste2.app "$validation_dir/Paste2.app"
codesign --verify --deep --strict "$validation_dir/Paste2.app"
PASTE2_ARTIFACTS="$validation_dir/artifacts" \
  "$validation_dir/Paste2.app/Contents/MacOS/Paste2" --self-test
```

此方式直接运行临时副本的可执行文件，避免 `open` 将启动转发给生产实例。`--self-test` 隔离业务数据并退出，但沿用应用的 Bundle ID；若测试本身依赖系统身份或权限，应改成独立测试 Bundle ID 并重新签名。复制到临时目录主要验证资源定位，还要检查 accessor，排除读取原 `.build` 目录的后备路径。

在清理临时目录前打开 light/dark/settings 图片检查；需要保留证据时复制到任务产物目录。视图自行渲染不需要屏幕录制权限，也不能证明线上窗口可见或鼠标命中。不要为了截图诊断触发系统授权弹窗。

若需要保留迁移副本作为证据，可在 `artifacts/` 下创建任务专属子目录并用 `ditto` 复制最终应用，仍直接运行副本的 `Contents/MacOS/Paste2 --self-test`。清理命令不可用时可保留该测试目录；不绕过限制，也不因清理失败跳过实际验收。同步设置改动需打开 `settings-sync.png`，检查开关、连接状态与错误是否容易看到，而非只检查截图文件存在。

截图标注改动另检查编辑器浅色/深色截图与导出 PNG，细节见 [截图与标注](screenshots-and-annotation.md)。冒烟报告已写出但进程未退出仍属失败；先排查遗留 sheet/alert 状态，不能将 `smoke-test.json` 的 `passed` 当作唯一完成条件。

截图选区/光标改动检查 `screenshotCursor` 字段与 `yellow-crosshair-*.png`，按 [截图选区与光标](screenshot-selection-and-cursor.md) 区分生成背景上的预览、隐藏原生交互和真实桌面取图证据。

纯文本与 iCloud 设置改动检查 `settingsOptions` 及 `settings.png`、`settings-cloud.png`，确认云详情折叠时两个开关均可见、错误未被隐藏。复用 `SettingsView.size` 同步正式窗口和测试尺寸。增删测试记录后先等待 `model.reload()`，避免旧列表与新数据库统计不一致，被后续截图用例误报为“未完成截图已入库”。

电量设置改动检查 `batteryMonitoring`、`batteryRendering` 和 `settings-battery-*.png`，确认浅色、深色及权限被拒绝时的信息完整。不要将隔离通知环境中的成功投递记录说成系统横幅已展示，详细证据边界见 [电量参考](battery-monitoring.md)。

## 浮动面板不能只查 layer 0

本项目实际底部面板是 floating window；此前普通窗口检查会遗漏它。使用技能内的只读工具：

```sh
xcrun swift skills/paste2-native-development/scripts/inspect-app.swift \
  --bundle-id local.paste2.app \
  --expect-app "$PWD/dist/Paste2.app" \
  --require-visible
```

工具用系统定义的 normal / floating 层级和电量通知卡片所在的 status 层识别内容窗口，按尺寸排除菜单栏小窗口，支持按 PID 定位。不能将整个 status 层都当成菜单栏图标排除；脚本的 `--self-test` 覆盖卡片可见、卡片隐藏和菜单栏图标。输出包含路径、PID、window ID、frame、是否在屏幕上，以及探针自身的截图权限状态。它不申请权限，也不读剪贴板正文。

退出码：0 表示成功读取且所要求的断言成立；1 表示要求的应用身份、可见性或控件存在性未确认；2 表示参数错误。不加断言时，“未发现应用”也可返回 0，应检查 JSON 的实例数。`--require-visible` 不证明窗口未被遮挡、最前或内容已正确绘制；探针为内容窗口设置的尺寸阈值也不适合所有微型窗口。

`--require-control` 通过只读 AX 查询当前窗口的控件标识，限制遍历数量与时间，不读取历史文本或控件值。查看 `controlProbe.status`、`found` 和 `enabled`：权限不可用、窗口不可读或搜索超限返回无法确认；`not-found-in-current-windows` 也可能是面板收起或尚未加载，不能单独作为旧版本证据。该断言只要求控件存在，`enabled` 只表示能否操作，不表示复选框已勾选；整个过程不点击、不激活窗口、不申请权限。

通用设置的标识为 `always-paste-plain-text` 和 `icloud-sync-enabled`，每次查询一个。已授权的安装/界面验收可以正常打开 Paste2 设置后再查；只读状态查询不顺带激活窗口。检查控件存在不需要勾选开关或选择真实云目录。

`NSStatusItem.isVisible`、按钮对象存在和进程存活不能证明图标没有被菜单栏拥挤隐藏。保留首次启动/重开入口和全局快捷键；不要改其他应用位置或退出其他菜单栏程序来腾空间。

有启动/重开验收需求时，前后记录 JSON，确认同一 PID、bundle 路径、面板 ID 和可见性；在任务已包含启动或重开时执行 `open dist/Paste2.app`。跨应用粘贴只对任务范围内的专用测试目标运行；系统尚未授予辅助功能时报告未实测，不为补齐测试触发授权弹窗，也不向用户的日常工作窗口发送输入。
