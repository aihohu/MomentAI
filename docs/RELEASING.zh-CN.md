# 准备发布

[English](RELEASING.md) · [文档目录](README.zh-CN.md)

面向拥有签名权限并已完成[构建准备](BUILDING.zh-CN.md)的维护者。
[Quality 工作流](../.github/workflows/quality.yml)执行源码检查、Android Debug APK 与未签名 iOS 应用构建及测试，
不发布正式版本或上传测试结果附件。任务日志遵循仓库访问权限和保留设置。
签名与分发由维护者完成，CI 成功不等于发行批准。

## 候选与兼容性

1. 同步更新 [pubspec.yaml](../pubspec.yaml)、[gradle.properties](../android/gradle.properties)
   中的 `momentaiAndroidVersionCode` 和中英文文档目录。
   [Gradle](../android/app/build.gradle.kts) 取该属性与 Flutter 构建号中的较大值。
   即使应用版本变化，签名 APK 的 `versionCode` 也必须高于上一正式 APK 的实际值。
   iOS 构建号按分发渠道单独确认。Node 工具包的版本独立管理。
   提交经评审的改动，记录最终候选提交，确认该提交已通过 CI。
2. 检查两端 store 和归档导入器的数据兼容性，验证打开上一支持版本的合成记录及往返交换。
   升级前保留已验证导出；旧程序无法理解新数据时不能靠降级恢复。
   不得通过卸载用户应用绕过签名或迁移错误。
3. 执行[共享和原生检查](TESTING.zh-CN.md)，再在所声明设备独立验收签名产品。
   覆盖权限拒绝及重试、暂停继续、中断、后台录音、锚点播放、模型和跨平台传输。
   准确记录跳过的检查、设备、系统、工具版本和已知限制。

在 Android 上用上一正式版录制测试音频，标重点、暂停、继续并保存。保留数据，覆盖安装已签名的候选版。
重开旧记录，核对时长，点击重点检查回听位置。分别记录安装前后版本、实测结果和签名检查结果。

## 打包与检查

检出最终候选提交，在干净的工作区构建应用并生成源码归档。
按 [Android](BUILDING.zh-CN.md#android) 或 [iOS](BUILDING.zh-CN.md#ios) 指南签名，签名凭据不得纳入 Git 或发行附件。
Android 构建前确认 `MOMENTAI_SIGNING_PROPERTIES` 指向当前发行配置。
将实际 APK 的证书 SHA-256 与维护者记录的发行证书核对，不一致时不得发布。

iOS 在 Xcode 选择已配置签名的 Runner scheme，执行 **Product → Archive**，
再通过 Organizer 的 **Distribute App** 提交至 App Store Connect。
正式版本通过 App Store 分发，测试版本使用 TestFlight。未签名 `Runner.app` 只能作为构建验证产物。
核对产物应用标识、版本、签名身份和内置模型，产品构建不得开启 `ENABLE_INTERNAL_TOOLS` 或 `MOMENTAI_INTERNAL_TESTS`。

```sh
mkdir -p .local/validation/release
tools="${ANDROID_HOME:?Set ANDROID_HOME}/build-tools/36.0.0"
"$tools/aapt" dump badging build/app/outputs/flutter-apk/app-release.apk
"$tools/apksigner" verify --verbose --print-certs \
  build/app/outputs/flutter-apk/app-release.apk \
  > .local/validation/release/android-signature.txt
git archive --format=tar HEAD -o .local/validation/release/source.tar
git get-tar-commit-id < .local/validation/release/source.tar
python scripts/check_documentation.py --archive .local/validation/release/source.tar
python scripts/check_documentation.py --archive build/app/outputs/flutter-apk/app-release.apk
```

读取 `package` 行的包名、`versionName` 和 `versionCode`，与上一正式版及本次发版计划核对。
确认源码 TAR 的提交 ID 与最终候选提交一致。
签名报告仅用于本地核验，不公开签名配置或诊断报告。按构建指南用 `audit_native_runtime.py` 检查原生链接，
用 `python scripts/check_android_native_alignment.py build/app/outputs/flutter-apk/app-release.apk` 检查 Android 对齐，
按[第三方声明](../THIRD_PARTY_NOTICES.md)审查许可覆盖。
归档路径筛查不能代替这些检查，也不能证明没有个人数据。

## 选择公开内容

复核[文档发布清单](manifest.json)、候选差异和可达历史。
发行说明包含真实应用版本、源码修订、支持平台、变更、迁移恢复方式及已知限制。
发行标签与标题均为 `vX.Y.Z`。标签指向通过验收的提交，源码 TAR 从该提交生成。
用英文撰写并评审发行说明，iOS 提供 App Store 链接，禁止将 IPA 作为 GitHub 附件。

用正式签名的 ARM64 发行版 APK 和最终源码 TAR 生成 `SHA256SUMS.txt`。
GitHub Release 仅上传这三个附件。
发布前将草稿附件与验收文件逐一比对。发布后核对标签，重新下载三个附件，
将各自的 SHA-256 与本地原件比对。核对下载所得 APK 的版本、构建号和签名，结果留在本地。

不上传 `.local/`、原始验收日志、源码缓存或签名凭据。
必需检查失败时不得发布；已分发产物需要修正时，递增版本和构建号并更新发行说明。
公开源码归档保留正式文档和法律声明。仓库未配置自动发行任务或固定发布周期。

漏洞处理遵循[安全政策](../SECURITY.md)，保留现有[许可证](../LICENSE)、[署名](../NOTICE)和图标声明。
无法获得独立评审时明确说明，不能将本地验证描述为批准。
