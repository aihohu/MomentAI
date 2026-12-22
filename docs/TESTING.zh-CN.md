# 验证改动

[English](TESTING.md) · [文档目录](README.zh-CN.md)

从[构建指南](BUILDING.zh-CN.md)准备依赖，在仓库根目录激活 `.venv` 后执行：

```sh
python scripts/dev.py check
python scripts/dev.py test
```

运行 `flutter test --no-pub test/product_*_test.dart` 可单独检查产品流程。
[应用外壳测试](../test/product_shell_test.dart)覆盖首页和跨页流程，其余测试按功能组织。
iOS 原生恢复用例见 [RecoveryTests.swift](../ios/RunnerTests/RecoveryTests.swift)。

共享测试使用合成数据和模拟服务，不安装应用、不实际录音、不调用 AI 服务。
用 `python scripts/generate_m2_contract_fixtures.py` 生成确定性归档样例，检查变化；不能为了通过测试重写预期结果。
Android 交换样例由 `M3cContracts` 产生，iOS 返回样例对应
`RunnerTests.testAndroidProducedArchivesImportAndReexportWithMediaAndSpeakerHistory`。
原生导出含生成的 ID 和时间，验证内容与断言，不要求重新运行逐字节相同。
必须保留非法容器拒绝测试。

## 回归用例

按改动选择相关用例。录音测试等待采样数增长等可观测事件，并设置超时。

| 改动 | 操作 | 预期结果 |
| --- | --- | --- |
| [录音生命周期](../test/stage1_transcription_controller_test.dart) | A 还在处理时开始录制 B。延迟返回 A 的结果，让 B 的时间线读取失败。 | B 中没有 A 的文字或锚点，A 仍可在后台完成处理。 |
| [转写写入](../test/stage1_transcription_controller_test.dart) | 让中间片段写入失败一次，再重启恢复流程两次。 | 第一次从失败片段续写，第二次不再添加片段。 |
| [自动总结](../test/product_post_recording_ai_test.dart) | 等待总结时退出详情页，模拟转写片段写入失败，所有重试均失败。 | 不发送自动总结请求。仍可重试转写或手动总结已保存的文字。 |
| [录音恢复](../ios/RunnerTests/RecoveryTests.swift) | 禁止读取一个音频块并尝试恢复。恢复读取权限后再执行两次恢复。 | 两次均保留样本中全部 48,000 个采样点，恢复计数保持为 1。 |
| 归档互通（[Android](../android/app/src/androidTest/kotlin/org/hohu/momentai/M3bContracts.kt)、[iOS](../ios/RunnerTests/RecoveryTests.swift)） | 可播放 16,000 个采样点，分别将转写结束位置设为 16,000 和 16,001。 | 前者可往返导入，后者阻止完整导出，保留原记录，仍可分享 WAV。 |
| [切换服务商](../test/ai_chat_destination_test.dart) | 输入草稿，主动切换服务商，再发送。 | 切换时保留会话和草稿，不发送请求。下次发送带上有效历史，只附加明确关联的记录。 |
| [修改目标](../test/ai_chat_destination_test.dart) | 准备发送对话请求时修改服务地址或模型 ID。 | 本次不发送，保留草稿。再次发送时开启新会话，不带旧会话历史。 |
| [凭据变更](../test/ai_service_catalog_test.dart) | 发送前只更换密钥，另一次测试则移除服务。 | 更换后使用新密钥，移除后不发送。预览和保存的对话中都不含密钥。 |

## 音频导入样本

[音频导入样本](../test/fixtures/audio_import)均为合成数据。可在空的临时目录中用 FFmpeg 复现测试音。不同编码器的元数据和填充可能不同，核对解码后的音频属性即可。

```sh
ffmpeg -f lavfi -i "sine=frequency=440:sample_rate=44100:duration=0.5" -ac 2 tone.wav
ffmpeg -i tone.wav -c:a libmp3lame -b:a 128k tone.mp3
ffmpeg -i tone.wav -c:a aac -b:a 128k tone.m4a
```

复现 `ios-post-windows.momentai` 时，参考 [iOS 录后转写归档测试](../ios/RunnerTests/RunnerTests.swift)。创建一条已完成的导入记录，使用 16 kHz 单声道 PCM16，8,000 个采样点，所有字节均为 42。沿用测试中的两段文字时间范围。在计算时间线指纹前插入采样区间 [3200, 3500) 的转写缺口与补齐事件。用 `SessionExporter` 导出后，核对[Android 导入测试](../android/app/src/androidTest/kotlin/org/hohu/momentai/M3cContracts.kt)保留两段时间范围和补齐事件。

## Android

按构建指南准备工具链、运行库和模型后运行：

```sh
android/gradlew -p android -Ptarget-platform=android-arm64 :app:lintDebug :app:testDebugUnitTest :app:assembleDebugAndroidTest
```

这会执行应用模块 lint、JVM 测试并编译 instrumentation APK，不会在手机执行 instrumentation 测试。

## iOS

按构建指南准备后，从 `xcrun simctl list devices available` 选择隔离的模拟器并替换 ID：

```sh
flutter build ios --debug --simulator --config-only --no-pub
xcodebuild test -workspace ios/Runner.xcworkspace -scheme Runner \
  -configuration Debug -destination 'platform=iOS Simulator,id=YOUR_SIMULATOR_ID' \
  -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO \
  -skip-testing:RunnerTests/RunnerTests/testCommittedAudioPlayerStartsWithDeviceOutputFormat
```

被跳过的用例需要真实音频输出路由，应在空闲且已配置的设备上移除此排除项单独验证。
原生测试宿主不能代替签名产品验收。麦克风录制和故障注入需要明确选择空闲测试设备。
正式构建不得启用 `MOMENTAI_INTERNAL_TESTS`。原始证据存入 `.local/validation/`，
PR 和发行说明仅报告准确、脱敏的验证摘要。

## 文档与全新环境

`python scripts/dev.py check` 包含 Markdown 格式、发布清单、内部链接及锚点、双语对应和公开源码卫生检查。
这些是结构检查，不能代替内容评审。
`python scripts/check_documentation.py --archive PATH` 检查源码 TAR 或应用 ZIP/APK/IPA 是否混入私有过程路径；
通过不代表签名、权限或原生链接已验证。

安装验收应在 `.local/validation/` 下检出候选修订，创建新的虚拟环境和依赖缓存，
严格按[构建指南](BUILDING.zh-CN.md)顺序执行。
在本地证据中记录工具版本、命令、退出码、缓存与网络使用及任何替代步骤；使用缓存的构建须明确说明。
该检出不应进入分析范围，也不能复制真实录音进去。
应用和设备验收按[使用指南](USAGE.zh-CN.md)完成合成首次录音及传输，覆盖拒绝权限、录音中断、非法导入，
明确列出未执行项目。
