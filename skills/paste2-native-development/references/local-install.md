# 本机安装与更新

用于本机更新、重新打开仍无新功能的旧副本排查，或同时给另一台 Mac 准备安装包。优先复用项目的 `make install`，不要重新拼接一套退出、复制和启动命令。

## 先区分构建和安装

本次出现过：新截图标注版在 `dist/annotation-validation/Paste2.app` 验收通过，但重新打开启动的仍是旧 `/Applications/Paste2.app`。二者显示的版本号都可能是 `1.0.0`，仅看版本文案不能确认已更新。验证目录和旧 PID 是当时的证据，不是后续任务的固定值。

`make build` / `make debug` 只生成应用，`make test` 默认生成并验收 Debug，`make package` 生成 DMG，均不更新 `/Applications/Paste2.app`。`make run` 也不完成正式安装；已有相同 Bundle ID 的实例时，`open` 可能转交给现有实例。用户要求本机可用或反馈重开无新功能时，应核对实际运行路径和二进制，并在当前任务及已有授权范围内完成副本交接，不能只再提供一次验证目录链接。

`open dist/battery-monitor` 这类命令只打开构建目录，不等于安装或启动其中的应用。按用户当前任务判断后续工作，不仅凭打开了目录推断应用已被替换。

## 确认路径与产物

先读取现有实例，避免把运行中的开发副本误认为已安装副本：

```sh
xcrun swift skills/paste2-native-development/scripts/inspect-app.swift \
  --bundle-id local.paste2.app
```

记录本次返回的 PID、bundle 路径和实例数，并检查安装目标是否已存在。`dist/Paste2.app` 是开发产物；用户未指定其他安装位置时，使用 `/Applications/Paste2.app`。读取到零个实例不代表探针失败，也不需要发退出请求。不要复用上一次会话的 PID。

用户要求更新或重新安装时，正常退出、替换、重启该应用属于完成任务的必要步骤；已有授权可直接沿用。仅修改技能、检查运行状态或制作安装包时，不执行生产实例的替换。

按任务选择来源：

- 同时需要跨 Mac 安装包：执行 `make package`，按 [跨 Mac 分发](distribution.md) 从最终 DMG 复制并验证应用，然后安装这份副本。`make package` 不更新 `dist/Paste2.app`，也不会自动安装到 Applications。
- 仅需本机安装：执行 `make install`，复用下面的自动流程；不要覆盖正在运行的构建目标。

构建、核心测试和打包共用项目 `.build`，这些 SwiftPM 操作顺序执行。验证范围见 [构建与验收](build-and-validation.md)；已有对应核心测试证据时，不因每次复制重复跑整套测试。最终应用的迁移冒烟必须针对本次产物，不能拿旧 Debug 报告替代。

## 首选安装入口

```sh
make install
# 需要单独保留此次证据时：
PASTE2_BUILD_OUTPUT="$PWD/dist/local-install" \
PASTE2_ARTIFACTS="$PWD/artifacts/local-install-check" make install
```

[install-app.sh](../../../scripts/install-app.sh) 默认构建 Release 到 `dist/local-install`，证据写到 `artifacts/local-install`；环境变量只改变构建输出与证据目录，不改变安装目标。它不运行 `swift test` 全套核心测试；行为改动仍需适当核心测试。

[install-app.swift](../../../scripts/install-app.swift) 固定目标为 `/Applications/Paste2.app`，负责同盘暂存、`ditto --norsrc`、权限规范化、严格签名和实际暂存 Release 的隔离冒烟，全部通过后才正常退出旧实例。暂存副本的 `--self-test` 限时 120 秒；曾经用 45 秒会在报告写完前杀掉进程，那不是测试失败。电量项 `silent system delivery or expired toast hid the persistent battery warning` 仍是已知间歇失败，见[手势自测](../../paste2-native-gesture-verification/SKILL.md)，不要靠放宽断言放过。随后保留 `Previous-Paste2.app`、通过目录移动替换、比对 SHA-256、启动并核对新进程。shell 入口最后复用窗口探针确认路径与可见性。

出现未知路径、多实例、目标符号链接、Bundle ID 不符、无写权限、旧应用拒绝退出或等待超时，脚本会停止。先处理具体原因，复用已生成的暂存产物和日志；不通过模糊进程名杀进程、强制退出或放宽整目录权限来绕过。非默认安装位置或从最终 DMG 安装时，按下一节的同样约束交接；不要误以为环境变量已经改变了安装目标。

证据包括 `before.json`、`self-test.log`、`smoke-test.json`、视图 PNG、`install.json`（来源、哈希、新旧 PID、备份位置）和 `after.json`。确认本次命令正常结束且时间/来源对应本次产物，不能读取旧报告作为成功证明。备份保留到验收结束，清理由当前任务范围决定。

## 准备应用后再切换

先完成构建和隔离验收，让用户当前实例继续工作。将已验证应用用 `ditto --norsrc` 复制到安装目标同一文件系统上的唯一暂存目录，例如 `/Applications/.Paste2-install-<随机后缀>/Paste2.app`，检查：

```sh
codesign --verify --deep --strict "$staged_app"
test -x "$staged_app/Contents/MacOS/Paste2"
```

其中 `staged_app` 是本次创建的暂存副本绝对路径。复制前确认目标目录可写；权限不足时报告具体阻塞，不修改整个 `/Applications` 的权限。保留包内资源和签名，不把用户数据库、偏好或历史拷入应用包。

切换前再次读取实例，核对 PID、Bundle ID `local.paste2.app` 和规范化后的 bundle 路径。结束自己的 `--self-test` 进程后再判断生产实例数量。出现未预期路径或额外实例时，先查清归属，不能按应用名称批量退出。

对确认需要替换或切换的旧副本，通过 AppKit 的 `NSRunningApplication` 发出 `terminate()`，等待 `isTerminated`，可用约 15 秒的有界等待并让 RunLoop 继续处理事件。正常退出会执行应用的服务停止流程。退出请求失败或超时就停止替换，保留暂存产物并说明原因；不要自动升级为 `kill -9` 或 `forceTerminate()`。

旧进程退出后重新检查目标路径：

- 首次安装：将暂存应用移动为 `/Applications/Paste2.app`；若目标在检查后意外出现，先重新检查，不覆盖未知副本。
- 更新已有安装：保留旧应用的可恢复副本，再在同一文件系统上用目录移动替换，避免向已有 `.app` 中合并文件而遗留旧资源。替换失败时恢复旧应用；启动或签名验收失败时保留回滚副本和证据，不继续清理。

用户数据位于 `~/Library/Application Support/Paste2/`，偏好使用既有应用标识。此次操作只替换应用包，不删除、重建或重置数据与偏好；也不自动更改同步码、登录启动或系统授权。

## 验收安装后的实例

对最终路径重新做严格签名检查，并比对其主程序 SHA-256 与已验证来源一致。随后按绝对路径启动：

```sh
codesign --verify --deep --strict /Applications/Paste2.app
open /Applications/Paste2.app
xcrun swift skills/paste2-native-development/scripts/inspect-app.swift \
  --bundle-id local.paste2.app \
  --expect-app /Applications/Paste2.app \
  --require-visible
```

等待应用完成启动再检查；确认仅一个生产实例，`expectedAppMatches` 为真，运行路径为安装目标，并记录新 PID。`open` 返回成功本身不能证明启动了正确副本。刚启动时应能显示浮动面板；如果用户已经收起面板，按可见性证据说明，不把收起等同于启动失败，也不反复抢占用户操作。

启动后再次比对安装目标的主程序 SHA-256、已验收来源和本次 `install.json`。安装脚本成功及回执只证明写入回执时的状态，不能排除其后文件又被替换。严格签名、运行路径和哈希一致性是不同证据；`shasum` 只打印摘要，需要实际比较。组合验证命令应传递失败退出码，不能让后续签名检查成功掩盖前面的哈希断言失败。

针对“看不到截图功能”，还可只读核对具体控件：

```sh
xcrun swift skills/paste2-native-development/scripts/inspect-app.swift \
  --bundle-id local.paste2.app --expect-app /Applications/Paste2.app \
  --require-control take-screenshot
```

当前工具栏按钮有「截图」文字与 `take-screenshot` 可访问性标识；菜单和「设置 → 通用」也有截图入口。控件存在/启用状态、窗口可见性与真实截图成功是不同证据。探针辅助功能权限不足时只能报告无法确认，不能由此判断应用缺少截图权限。

若仍怀疑通过名称或程序坞打开了其他副本，用 `NSWorkspace.shared.urlForApplication(withBundleIdentifier:)` 查询系统解析路径，再与运行路径和二进制哈希交叉核对；不要先修改其他应用、登录项或系统权限。

此次安装不包含向用户工作应用发送粘贴输入。直接粘贴的辅助功能权限状态和双机局域网发现，只有实际验证后才能报告通过。迁移到新路径后若出现权限问题，先核对授权对象是否是安装后的 Paste2，不自动重置系统权限。

## 启动核验失败但副本已经换上

曾出现安装脚本退出码为 1，文案是「安装后启动核验失败」，旧应用路径落在 `/Applications/.Paste2-install-<UUID>/Previous-Paste2.app`。这次失败发生在目录已经替换、`open` 已经调用之后：脚本只等了约 15 秒的 `isFinishedLaunching`，没等到就抛错，**不会**把旧应用搬回去。不能把这个退出码理解成「没有装上」，也不要立刻再装一遍。

先比较本次来源和 `/Applications/Paste2.app` 的主程序 SHA-256，再用 `inspect-app.swift --expect-app /Applications/Paste2.app` 看是不是唯一实例、`expectedAppMatches` 是否为真，并记下 PID。哈希一致且路径正确，就按已安装的这份交付；用户问「重新安装到本机了吗」时回答这次核对结果，不要只复述脚本最后一行。`install.json` 可能没有写出，不要补写一份伪回执。探针没有屏幕录制权限时 `visibleContentConfirmed` 为假，不能据此说面板没打开。

若哈希不一致、实例不是这一份，或暂存自测本身失败，再按上文停止替换的规则处理。自测失败发生在替换之前，旧的 `/Applications/Paste2.app` 应还在。

## 安装后哈希不一致

曾出现安装流程成功、路径正确，但最终磁盘副本与 `install.json` 哈希不同；继续比对后发现它与另一个已验收的电量监控 Release 完全一致。这个现象说明安装回执之后副本发生了变化，不能单凭打开 Finder 目录等操作断定是谁或哪个工具替换了应用。

出现这种情况时先保留回执和旧应用备份，比较当前目标、本次来源及相关已验收候选副本的主程序 SHA-256、构建信息与严格签名，重新读取实际 PID 和 bundle 路径。测试报告必须能对应候选产物，不能只凭相同版本号认定可用。`previousPID: null` 只表示安装脚本采样时没有旧实例，不应套用更早探针中的 PID。

如果当前磁盘副本确实匹配已经验收的来源，且仍在用户授权的安装/更新任务内，可保留该副本并正常重启来完成进程交接，不必为了匹配最初的回执再覆盖一次。重启前后重新确认唯一实例、Bundle ID、目标路径和预期哈希；退出仍采用上文的有界正常退出，不能升级为强制终止。源文件被替换后，旧进程的 bundle 路径可能仍然相同，路径本身无法证明运行的是新字节。

若来源不明、存在额外实例或文件持续变化，先查明冲突和用户要保留的版本，不反复覆盖或重启，不宣称安装验证完成。单纯检查状态或更新技能也不触发此重启分支。

保留原 `install.json` 作为过程记录，另存最终来源、哈希、重启时间、新旧 PID 和新的探针结果，例如 `restart.json`、`final-after.json`。这些是需要补充的证据文件，不是现有安装脚本自动生成的固定产物；不要修改旧回执来伪造一致。交付说明以最终已核验副本为准。

## 交付证据

将本次核心测试日志、各架构的 `smoke-test.json`、已检查的截图和安装后探针结果放入任务专属 `artifacts/` 子目录。只清理自己创建的临时副本和暂存目录；已挂载 DMG 须先成功推出，验收成功后再处理本次应用回滚副本。

交付时给出实际安装路径、启动验证结果；同时需要安装包时附上最终 DMG、校验文件和安装说明。明确 ad-hoc 签名、公证状态、Rosetta 与目标实机验证的区别。不要将某次测试数量、证书状态或本机系统版本写成今后每次任务的既定结果。
