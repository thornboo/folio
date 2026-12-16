# 本机签名

用模拟器可以直接打开 `folio.xcodeproj`。在真机上运行时，先在 Xcode 的 Apple Accounts 中登录自己的开发账号，再按下面的方式配置一次。

1. 在本目录新建纯文本文件 `Signing.local.xcconfig`。
2. 写入一行 `DEVELOPMENT_TEAM = YOUR_TEAM_ID`，用自己团队的 Team ID 替换占位符。
3. 在 Xcode 选择 `folio` 和目标 iPhone，确认 Signing & Capabilities 中显示预期的团队后运行。

`project.yml` 为 Debug 和 Release 指定了同一个 `Signing.xcconfig`。它启用自动签名，并在存在时读取本机文件。重新运行 `xcodegen generate` 会保留这个配置入口。

Git 忽略本机文件。更换 Mac 或使用另一个工作目录时，按上述步骤配置即可。只在 Xcode 的 Team 下拉框中选择团队会修改生成的工程文件，下次生成会覆盖这项改动。
