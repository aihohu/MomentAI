# MomentAI · 迹录时刻

[English](README.md) · [官网](https://moment.hohu.org) · [GitHub](https://github.com/aihohu/MomentAI)

**让声音、画面与思考留下轨迹。**

迹录时刻是一款面向 iOS 和 Android 的录音笔记应用。录音或导入音频后，可按时间回听，
查看转写、照片、随想和重点。默认使用本机转写，也可选择百炼实时转写。

## 开始使用

阅读[使用指南](docs/USAGE.zh-CN.md)，完成录音、回放、导出与导入，并了解权限及数据保留边界。
[文档目录](docs/README.zh-CN.md)按使用者、开发者和维护者组织阅读顺序。

## 功能与隐私

选择百炼实时转写并授权后，麦克风音频会发送到所选连接。录后转写在本机完成。
AI 总结和对话使用你选择的模型。普通对话不会自动附加记录库。
[使用指南](docs/USAGE.zh-CN.md#功能与隐私)说明支持范围、数据去向及当前限制。

## 从源码构建

按[构建指南](docs/BUILDING.zh-CN.md)准备固定工具链、依赖、模型和原生运行库。
应用版本以 [pubspec.yaml](pubspec.yaml) 为准，发布包支持范围以对应发行说明为准。

### Android

[Android 构建与安装](docs/BUILDING.zh-CN.md#android)。

### iOS

[iOS 构建与签名](docs/BUILDING.zh-CN.md#ios)。

## 贡献与反馈

代码、测试、格式和提交要求见[贡献规范](CONTRIBUTING.md)。
通过[缺陷表单](https://github.com/aihohu/MomentAI/issues/new?template=bug_report.yml)
提供版本、设备与系统、复现步骤和脱敏信息。漏洞按[安全政策](SECURITY.md)私密报告，
社区参与遵守[行为准则](CODE_OF_CONDUCT.md)。

## 许可

第一方源码采用 [Apache License 2.0](LICENSE)，署名说明见 [NOTICE](NOTICE)。
依赖与模型保留[各自的条款](THIRD_PARTY_NOTICES.md)。
Logo 与图标 **Copyright 2026 hohu.org**，随项目分发的授权范围见
[Logo 与应用图标](THIRD_PARTY_NOTICES.md#logo-and-application-icons)。
