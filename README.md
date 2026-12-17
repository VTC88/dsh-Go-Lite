<p align="center">
  <b>简体中文</b> · <a href="README.en.md">English</a>
</p>

# DSH Lite

DSH Lite 是基于上游 [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go) 精简而来的 **Android 单端工作版客户端**，保留 DeepSeek Harness 本机引擎，并可独立安装、与官方 DSH Go 在同一台手机上共存。

- **仓库**：<https://github.com/VTC88/dsh-Go-Lite>
- **上游主仓库**：<https://github.com/ccch1mneyyy/dsh-Go>
- **原作者**：`ccch1mneyyy`
- **开源协议**：[AGPL-3.0](LICENSE)

## 保留的能力

- **本机引擎与远程主机**：Android 上通过 PRoot / 直启运行本机 DSH 引擎，也可用 SSH 或 DSH Remote 遥控电脑、服务器上的 DSH。
- **对话与操控**：手机操控、语音输入与通话、模型/渠道管理、交互卡片、时间线干预。
- **扩展生态**：插件、插件市场、连接器、MCP、媒体生成。
- **自动化与开发工具**：定时任务/Bot、终端、工作区、子代理与智能体团队。
- **界面**：原生界面与官方网页版一键切换，基础浅色/深色主题、配色与壁纸。

## 精简移除的内容

- iOS、鸿蒙（HarmonyOS）与 Windows 桌面端。
- 伙伴小屋、门廊社交、鲸屿 3D、桌宠。
- 酒馆（Tavern）。
- 工坊/主题包、论坛/社区、分享回放。
- 匿名统计与官方自更新。
- 外部 Agent 与蜂巢（Hive）。

## 安装与云端打包

在 GitHub Actions 中手动运行 **`Release APK`** 工作流（`workflow_dispatch`）：

1. 在仓库的 **Actions → Release APK → Run workflow** 填写版本名（默认 `2.1.0-lite.1`）。
2. 流水线会在免费的 `ubuntu-latest` 运行器上自动安装 Flutter、Java 17、Node、Android SDK/NDK，构建 arm64 运行时并打包 APK。
3. 运行结束后在该次运行的 Artifacts 中下载 **`dsh-lite-<版本名>-arm64.apk`**（保留 14 天），`SHA256SUMS` 可用于校验。
4. 默认使用 Gradle debug 签名，可直接侧载安装；如仓库配置了 `ANDROID_KEYSTORE_BASE64`、`ANDROID_KEYSTORE_PASSWORD`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD` 四个 Secrets，则会自动改用正式发布签名。
5. 将 `upload_release` 设为 `true` 时，流水线会自动创建或上传到对应版本（`v<版本名>`）的 GitHub Release。

DSH Lite 的包名是 `io.github.vtc88.dsh_lite`，应用名为 `DSH Lite`，深链协议为 `dshlite://`，可与官方 DSH Go 同机共存、数据互不干扰。系统要求：Android 8.0（API 26）及以上，`arm64` 设备。

## 文档

- [架构与代码地图](docs/architecture.md)
- [使用指南](docs/guide/README.md)
- [安全说明](SECURITY.md) · [贡献指南](CONTRIBUTING.md)

## 致谢与许可

本项目基于 [ccch1mneyyy/dsh-Go](https://github.com/ccch1mneyyy/dsh-Go) 修改，原作者为 `ccch1mneyyy`，并遵循 [GNU Affero General Public License v3.0（AGPL-3.0）](LICENSE) 开源。DSH Lite 是基于 DeepSeek Harness 构建的非官方社区客户端，与 DeepSeek 官方无关。
