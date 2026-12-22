# 本机签名

用模拟器可以直接打开 `folio.xcodeproj`。在真机上运行时，先在 Xcode 的 Apple Accounts 中登录自己的开发账号，再按下面的方式配置一次。

1. 在本目录新建纯文本文件 `Signing.local.xcconfig`。
2. 写入一行 `DEVELOPMENT_TEAM = YOUR_TEAM_ID`，用自己团队的 Team ID 替换占位符。
3. 主应用 `com.thornboo.folio` 与扩展 `com.thornboo.folio.share` 都要使用这个团队。检查 `folio` 和 `FolioShare` 的 Signing & Capabilities，确保两个 App ID 都关联同一个 [App Group](https://developer.apple.com/documentation/xcode/configuring-app-groups)。
4. 默认组为 `group.com.thornboo.folio`。若团队使用其他已注册的组，在 `Signing.local.xcconfig` 增加一行 `FOLIO_APP_GROUP = group.你的组名`。更换组前先处理旧组收件箱的内容。主应用账本和密钥仍在各自原来的位置。
5. 选择 `folio` 和目标 iPhone 运行。打开「照片」或「文件」，在系统分享列表的「更多」中找到 folio。首次使用可以把它加到常用项目。

`project.yml` 为 Debug 和 Release 指定了同一个 `Signing.xcconfig`。它启用自动签名，并在存在时读取本机文件。重新运行 `xcodegen generate` 会保留这个配置入口。

Git 忽略本机文件。更换 Mac 或使用另一个工作目录时，按上述步骤配置即可。只在 Xcode 的 Team 下拉框中选择团队会修改生成的工程文件，下次生成会覆盖这项改动。

## 发布时的政策链接

主应用在 [Folio-Info.plist](Folio-Info.plist) 读取构建设置 `FOLIO_PRIVACY_POLICY_URL`。内测未设置时显示包内[隐私政策](../folio/Resources/PrivacyPolicy.txt)，不会自动请求网络。公开网页就绪后，在分发构建时向 xcodebuild 传入 `FOLIO_PRIVACY_POLICY_URL="$FOLIO_PRIVACY_POLICY_URL"`，其中环境变量须预先设为已核准的 HTTPS 网址。核对包内链接、网页和 App Store Connect 后，再按[发布清单](../docs/architecture/release.md)验收。
