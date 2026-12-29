# 跨 Mac 分发

用于“打包给另一台 Mac 安装”、重新生成分发包、检查架构与迁移运行。以下命令在项目根目录执行；复用 [package-app.sh](../../../scripts/package-app.sh)，不要另写一套打包流水线。

用户说“给另一台 Mac 安装”但未说明交付方式时，先继续准备 arm64 包；在缺少连接信息且确实需要决定是否远程安装时，询问自行复制安装还是通过 SSH 安装。用户已选择自行安装，就交付 DMG、校验文件和说明，无需索取 SSH 信息或等待目标机在线。不要把此选择推广为后续所有跨 Mac 任务的默认答案；远程安装需有明确目标和安装授权。

## 选择产物与构建入口

用户说“刚改了代码，重新打包”时，检查 `git status --short` 和近期提交，使用当前工作树构建，保留未提交改动；工作树干净不代表代码没有变化。对尚无当前测试证据的业务变更运行 `swift test -j 8`，通过后再执行打包。现有 `automaticMinuteTickPullsAllCopiesOverRealTCP` 测试会真实等待约一分钟，日志暂时不更新不等于卡死；保留日志并等待最终退出状态。仅文档变化或同一份代码已有有效验证时，不重复全套测试。

用户未指定目标 CPU 时，只构建 Apple Silicon（arm64），包括给其他 Mac 安装；仅本次明确指定其他平台时改变。最低系统版本以 [Package.swift](../../../Package.swift)、[Info.plist](../../../Resources/Info.plist) 和最终二进制为准；当前为 macOS 14。目标机运行不需要 Xcode 或 Swift 开发工具。若明确要求更旧系统，需要单独评估源码与依赖兼容性，不能只降低 plist 的版本号。

下文 `universal` 文件名、双架构检查和 Rosetta 命令描述的是旧分发流程，仅在本次明确要求相应平台时适用。执行默认 arm64 打包前，先检查并按目标调整现有 `build-app.sh`、`package-app.sh` 和 `validate-distribution.py` 中的架构参数、产物名称、架构断言及运行分支，继续复用其资源、签名、校验和迁移流程；不能直接运行旧默认值后把 Universal 包当作 arm64 包交付。构建参数的已验证临时适配方法见 [构建与验收](build-and-validation.md)。仅更新技能不代表这些脚本已经修改或安装包已经生成。

```sh
make package
```

版本号由构建后的 `CFBundleShortVersionString` 读取。当前脚本输出到 `dist/` 的是 arm64 包，文件名以本次 `package-app.sh` 为准：

- `Paste2-<version>-arm64.dmg`。
- 同名 `.dmg.sha256` 校验文件。
- `Paste2-<version>-安装说明.txt`，来源为 [Resources/INSTALL.txt](../../../Resources/INSTALL.txt)。

同一版本重新打包会覆盖 `dist` 中同名 DMG、校验文件和说明。沿用项目版本，不为普通重新打包擅自递增版本号；交付时明确这是本次新生成的同名包，文件大小和校验值以本次产物为准。

该命令使用临时输出目录构建 Release，保留原来的 `dist/Paste2.app`。后者可能正在运行，也可能是旧版或 Debug；验收分发包时不能拿它代替 DMG 内的应用。脚本仍复用项目的 SwiftPM 构建缓存。

同时要求本机安装时，从这次最终 DMG 提取并验证的应用完成 [本机安装与更新](local-install.md)，使本机和交付包使用同一份产物；无需再构建一份应用。仅要求安装包时，不退出或替换本机正在使用的副本。

DMG 根目录只需应用、指向 `/Applications` 的链接及安装说明。应用包含图标、第三方许可证和依赖资源；不要收集当前用户的数据库、偏好或整个项目目录。跨机迁移剪贴板历史是另外的任务。

## 已处理的打包问题

- 资源使用 Xcode 构建后端生成的 accessor，从 `Contents/Resources` 定位 `.bundle`。不能因为开发机启动正常，就忽略对绝对 `.build` 后备路径的检查，细节见 [构建与验收](build-and-validation.md)。
- 外接卷可能不保留 Unix 权限并产生 `._*` 文件。当前脚本在系统临时目录组装应用，将目录设为 `755`、普通文件设为 `644`、主程序设为 `755`，随后严格验证签名。若以后增加 helper 可执行文件，也要保留其执行权限；不能照搬“仅主程序可执行”的假设。
- 现有脚本制作 HFS+ / UDZO 压缩镜像，并执行 `hdiutil verify`、架构与签名检查。它不运行 `swift test` 或 `--self-test`，不要把“make package 成功”报告为功能验收通过。

## 空间预算、强制打包与缓存

仓库或 `.build` 在外接盘上时，打包前用已登记的 `paste2` 缓存契约做预检，并在 `swift_build` 上持锁。不要另选缓存目录，不要删除 `.build`、SwiftPM 缓存，也不要为了腾空间执行 `swift package reset` 或 `swift package update`。`package-app.sh` 已通过 `build-app.sh` 复用这两处缓存。

预检按登记预算逐卷拒绝，并且在第一个不足的卷上退出。不能只转述这一行。对每个缓存挂载点算「保留量 + 该缓存预计新增量」，再对承载该缓存映像的物理盘算「宿主保留量 + 同一新增量」。当前登记是：T9 上的 `.build` 为 8 + 3 = 11 GiB；`/Volumes/WhuangElementsBuild` 上的 SwiftPM 缓存为 8 + 1 = 9 GiB；该映像所在的 `/Volumes/Elements` 为 8 + 1 = 9 GiB。数字以 `project-cache-paths.json` 的当时登记为准。

用户说已经腾出空间、让继续打包时，重新跑预检。预算仍不足就停止，并列出仍不满足的每一卷。这句话不是忽略预算的授权。

只有用户本轮明确说「强制打包」或「忽略空间预算」时，才设置 `MAC_CACHE_SPACE_OVERRIDE=1`。覆盖只跳过预算拒绝，不换盘、不清理、不改登记路径。编译过程中磁盘写满就停止并报告，不要改到 `/tmp` 或内置盘继续。

外接盘上的加锁入口（`--run` 必须放在最后，前面不要再加 `--`）：

```sh
MAC_CACHE_SPACE_OVERRIDE=1 /usr/bin/python3 /Users/whuanghkl/software/skills/mac-disk-space/scripts/build_preflight.py \
  --project paste2 \
  --source "$PWD" \
  --cache-only \
  --operation build \
  --lock-cache swift_build \
  --run bash scripts/package-app.sh
```

未获强制授权时去掉环境变量，其余参数不变。出现 `unrecognized arguments: -- bash scripts/package-app.sh` 表示打包没有开始。不要给这条入口加 `--tool`。预算已经满足且不在外接缓存上时，仍可直接 `make package`。

未经用户点名，不要删除 `artifacts/` 里的旧映像来凑预算，包括未挂载的 `artifacts/window-presentation/toolchain/Swift.sparseimage`。

## 验收最终 DMG

优先复用 [validate-distribution.py](../scripts/validate-distribution.py)，避免每次重新拼装挂载和测试脚本。它只验收显式指定的项目安装包，不构建、不更新 Applications；需要 Python 3 和现有 Xcode 工具：

```sh
python3 skills/paste2-native-development/scripts/validate-distribution.py \
  dist/Paste2-1.1.0-arm64.dmg
```

替换示例版本为本次产物版本。当前脚本核对同名 `.sha256`、镜像、安装链接、随包说明与当前源文件、严格签名、仅 `arm64` 及最低系统版本，检查已知资源和意外数据库/AppleDouble 文件，再从系统临时目录运行隔离 `--self-test`。它不探测 Rosetta，也不接受默认包里的 Intel slice。每条命令默认限时 180 秒，可通过 `--timeout` 调整。下文仍写 Universal、`x86_64` 或 Rosetta 的命令，只在本次明确要求对应平台时使用。

默认结果保存在唯一的 `artifacts/package-validation-<时间>-<随机后缀>/`；也可用 `--artifacts <新目录>`，已有目录会被拒绝，防止误读旧报告。查看 `validation.json`、命令日志及各架构的 `smoke-test.json`；`passed` 只表示已执行的检查通过，仍需查看 `runtime` 中是否有跳过项。脚本非零退出时先读 `validation.json` 的 `error` 和对应 `run.log`。若日志是 `Self-test failed: reopening from images did not restore history`，DMG 可能已经写好，但这不是自测通过；解释见 [面板重开与历史分组](clipboard-and-state.md#面板重开与历史分组)。日志中的清理警告表示临时目录被保留，需要检查挂载状态。脚本不替代核心测试、截图人工检查、目标机验收或 Apple 公证；仅适用于本项目有隔离测试入口的包，不用于执行未知来源应用。

以下是脚本所用检查及人工排障入口。

从实际输出选择 DMG，校验文件中的名称是相对路径，执行校验时进入其所在目录。例中的版本应替换为当前产物版本：

```sh
cd dist
shasum -a 256 -c Paste2-1.1.0-arm64.dmg.sha256
```

在唯一临时目录中创建挂载点，用 `hdiutil attach -readonly -nobrowse -mountpoint <挂载点> <DMG>` 挂载，避免打开 Finder 或启动用户正在使用的实例。检查 `Applications` 链接确实指向 `/Applications`、中文说明与源文件一致，然后用 `ditto --norsrc` 将其中的 `Paste2.app` 复制到另一个临时路径。只推出自己挂载的镜像；推出成功后再清理临时目录，若推出失败则保留目录并报告。

对复制出的应用做以下检查，`copied_app` 应指向该临时副本：

```sh
codesign --verify --deep --strict "$copied_app"
lipo "$copied_app/Contents/MacOS/Paste2" -verify_arch arm64 x86_64
xcrun vtool -show-build "$copied_app/Contents/MacOS/Paste2"
plutil -extract LSMinimumSystemVersion raw -o - "$copied_app/Contents/Info.plist"
```

两个 Mach-O slice 的 `minos` 应与声明的最低系统版本一致。检查依赖资源、许可证、执行权限以及意外的 `._*` 或个人数据文件。资源定位存疑时检查生成的 accessor 和 `otool -L`，确认没有只存在于开发机的资源或动态库路径。

使用既有 `--self-test`，从项目以外的工作目录直接执行副本，将 `PASTE2_ARTIFACTS` 指到任务专属目录；清除 `PACKAGE_RESOURCE_BUNDLE_PATH` 和 `PACKAGE_RESOURCE_BUNDLE_URL` 覆盖变量。限制测试运行时间，避免失败后留下挂起进程。不要用 `open` 转发到生产实例，也不要改通用剪贴板或触发系统权限弹窗。

在 Apple Silicon 上先测试 ARM 原生执行。需要检查 Intel slice 时，可用 `/usr/bin/arch -x86_64 /usr/bin/true` 探测现有 Rosetta，再显式执行：

```sh
env -u PACKAGE_RESOURCE_BUNDLE_PATH -u PACKAGE_RESOURCE_BUNDLE_URL \
  PASTE2_ARTIFACTS="$artifacts_dir/arm64" \
  /usr/bin/arch -arm64 "$copied_app/Contents/MacOS/Paste2" --self-test
env -u PACKAGE_RESOURCE_BUNDLE_PATH -u PACKAGE_RESOURCE_BUNDLE_URL \
  PASTE2_ARTIFACTS="$artifacts_dir/x86_64" \
  /usr/bin/arch -x86_64 "$copied_app/Contents/MacOS/Paste2" --self-test
```

探测失败时跳过 Rosetta 执行并注明，不自动安装系统组件。Intel 主机只原生执行 x86_64，无法据此验证 ARM 运行。每次测试使用单独的结果目录，检查新生成的 `smoke-test.json`，不要用旧报告代替本次结果。打开生成的 light/dark/settings 图片再报告视觉检查结论；涉及截图标注时检查 `image-editor-light.png`、`image-editor-dark.png`，选区或光标变化时再检查 `yellow-crosshair-*.png`。这些使用合成图片、隐藏窗口和隔离剪贴板的测试，不代表真实屏幕录制授权或桌面截图已验收。

历史 `artifacts/package-validation*/` 目录被 Git 忽略，可能不存在。过去测试的数量、文件大小和通过结果不是下一次构建的保证，也不代表 Intel 实机或 macOS 14 实测。

## 签名、安装与交付

每次分发需要签名决策时，用 `security find-identity -v -p codesigning` 检查当前证书。现有构建脚本固定使用 ad-hoc 签名；发现证书不意味着脚本会自动使用它。用户只要求复制安装时，可交付临时签名包并说明限制，不因缺少 Developer ID 停止打包。用户要求公众分发、正式签名或公证时，再处理相应凭据和流程；当前脚本不会自动完成这些工作。

交付说明包含：实际 DMG、SHA-256 文件和安装说明的路径，系统与架构要求，先退出旧版再拖入 Applications 替换，以及新电脑直接粘贴所需的辅助功能权限和截图所需的屏幕录制权限。用户自行安装时明确安装包已准备好，不声称已在另一台 Mac 安装或实测。登录启动应在复制到 Applications 后设置。安装包不带当前电脑历史；替换应用通常保留目标电脑原有数据。

首次未验证开发者或未公证提示，沿用随包说明中的“尝试打开后 → 系统设置 → 隐私与安全性 → 仍要打开”。需要核实时查看 [Apple 官方说明](https://support.apple.com/zh-cn/102445)。遇到“文件损坏”先检查传输 SHA-256 和应用严格签名，不把关闭全局 Gatekeeper、移除所有隔离标记当成默认安装步骤。签名校验通过不代表通过 Gatekeeper 或已公证。

报告要分开写：镜像完整、签名有效、架构（默认只有 arm64）、本机迁移冒烟、目标实机和公证。双架构或 Rosetta 只在本次确实构建并跑过对应切片时才写。只报告实际取得的证据。

## 把安装包交到当前终端

用户要在当前终端把安装包下载走时，对刚生成的 DMG 执行 `rz <相对或绝对路径>`。退出码 0 且输出 `rz: download requested: <路径> (SFTP > Details)` 只表示已经向客户端发起下载。它不校验传完后的 SHA-256，不安装应用，也不证明另一台 Mac 已经打开。需要对方核对时，再对同目录的 `.sha256` 执行 `rz`。不要对整个 `dist/` 执行 `rz`。
