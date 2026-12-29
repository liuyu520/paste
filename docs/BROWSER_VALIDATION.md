# 内置浏览器验收 · 2026-10-03

环境：macOS 15.6.1（24G90）、Xcode / Swift 6.2.4、Apple Silicon。应用最低系统版本仍为 macOS 14，Release 二进制包含 `arm64` 和 `x86_64`。本次未在 Intel 实机或 macOS 14 上运行。

## 实现与复用

- 所有手动打开入口复用一个 `BrowserWindowController` / `BrowserModel` / `WKWebView`。导航历史、页面渲染和 Cookie 使用系统 WebKit，无新增第三方依赖。
- 链接卡片、预览和 `⌘O` 复用 `AppModel.openInBrowser`，通过 `HistoryStore.payload` 与 `ClipboardReader.plainText` 读取完整原始内容。`WebAddress` 统一校验与补全地址；剪贴板捕获、预览和列表不访问链接。
- 浏览器内唤出剪贴板时保存 Paste2 自身的目标窗口，避免沿用之前的外部应用。复制成功后使用现有偏好与原生 `paste:` 响应链；外部应用仍使用原有焦点与剪贴板计数校验。
- 未修改数据库结构，不需要迁移。

## 已执行

1. `swift test -j 8`：24 项测试通过，包含 20 组非法 URL 参数，以及原有剪贴板、置顶、收藏、去重、恢复和清理回归。
2. `bash scripts/build-app.sh release "$PWD/dist/browser"`：通用 Release 构建通过，严格 ad-hoc 签名验证通过。
3. 将最终 `.app` 用 `ditto` 复制到系统卷临时目录，重新运行 `codesign --verify --deep --strict` 后执行 `--self-test`。
4. 浏览器测试使用隐藏的专用窗口、`WKWebsiteDataStore.nonPersistent()` 和仅监听 `127.0.0.1` 的临时 HTTP 服务，验证实际菜单 action、原始 URL payload、已有窗口复用、普通跳转、302 重定向、`target=_blank`、后退、前进、刷新、SPA 地址更新、输入中地址保护、HTTP 错误、下载提示、断开连接与错误恢复、失败后目标地址保留、Cookie 会话隔离及内部粘贴目标选择。
5. 打开检查空白浏览器、浅色 / 深色浏览器、真实 WebKit 页面快照及剪贴板界面 PNG。

测试不显示浏览器窗口，不激活应用、不发送系统输入事件，也不读写系统通用剪贴板或使用 Safari / Chrome 的日常 Profile。网页交互使用测试 WebKit 实例的 DOM 接口。

## 产物与复现

- 新版应用：[dist/browser/Paste2.app](../dist/browser/Paste2.app)。旧的运行实例未替换或重启；退出旧版后打开新版即可使用。
- [核心测试日志](../artifacts/browser/core-tests.log)、[构建日志](../artifacts/browser/build.log)、[迁移运行日志](../artifacts/browser/smoke.log)、[冒烟报告](../artifacts/browser/smoke-test.json)。
- [空白页](../artifacts/browser/browser-empty.png)、[浅色浏览器](../artifacts/browser/browser-light.png)、[深色浏览器](../artifacts/browser/browser-dark.png)、[页面快照](../artifacts/browser/browser-page.png)。

完整 Debug 回归可以复用现有入口，并将输出隔离：

```sh
PASTE2_BUILD_OUTPUT="$PWD/dist/testing" \
PASTE2_ARTIFACTS="$PWD/artifacts/testing" make test
```

## 本次修复的打包问题

外接盘上的 `._THIRD_PARTY_NOTICES.md` 曾被签进资源清单。用 `ditto` 搬到 APFS 后它转换为扩展属性，导致严格签名校验报资源缺失。构建脚本现在使用 `cp -X`，并在签名前清理构建暂存目录中的 AppleDouble 文件；最终产物已通过跨卷复制后的严格校验。

## 验收边界

本次证明本地 HTTP 与真实 WebKit 导航、会话隔离和原生视图渲染正常。未使用个人账号验证互联网网站登录、文件上传、音视频、网页授权或企业代理；不同网站的兼容性由系统 WebKit 与网站自身决定。多标签页、下载管理和第三方浏览器 Profile 接管不在本次实现范围。

内部粘贴目标选择经过隔离验证；真实网页输入框粘贴和需要辅助功能授权的跨应用粘贴未发送实际输入验收。ad-hoc 签名通过不等于 Developer ID 签名或 Apple 公证。
