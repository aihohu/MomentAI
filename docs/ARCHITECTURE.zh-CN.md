# 安全地扩展应用

[English](ARCHITECTURE.md) · [文档目录](README.zh-CN.md)

面向已完成[构建准备](BUILDING.zh-CN.md)的开发者。

| 职责 | 实现入口 |
| --- | --- |
| 依赖构造与应用入口 | [main.dart](../lib/main.dart) |
| 产品导航与记录详情所有权 | [协调器](../lib/product/app_coordinator.dart)、[详情控制器](../lib/product/session_detail_controller.dart) |
| 领域数据 | [domain](../lib/domain) |
| 录音、转写和播放 | [业务接口](../lib/core/session/recording_ports.dart)、[原生适配器](../lib/poc/poc_bridge.dart) |
| 本机语音模型 | [任务与切换](../lib/core/models/local_model_manager.dart)、[文件校验与安装](../lib/core/models/local_model_installer.dart) |
| 记录增删改查和交换 | [repository](../lib/core/session/session_repository.dart)、[transfer gateway](../lib/core/session/session_transfer_gateway.dart) |
| 原生持久化 | [Swift store](../ios/Runner/SessionStore.swift)、[Kotlin store](../android/app/src/main/kotlin/org/hohu/momentai/SessionStore.kt) |
| AI 服务、凭据及文档存储 | [服务接线](../lib/product/ai_services.dart)、[AI core](../lib/core/ai) |

应用入口将 `NativePoCBridge` 注入各业务模块。控制器只依赖所需接口，例如转写通过
`TranscriptionRuntime` 监听录音事件、读取已保存音频和读写时间线。故障注入归入 `RecordingDiagnostics`。
更改平台能力时，同步核对 Dart 接口、适配器及两端原生处理器的通道名、字段和旧数据解析。

[记录详情](../lib/product/pages/session_detail_page.dart)统一管理搜索、滚动定位和播放跟随。
播放条、说话人分析和分享导出分别放在[独立组件](../lib/product/widgets)中。
独立 AI 和记录对话共用[对话展示逻辑](../lib/product/ai_chat_presentation.dart)，各自管理页面状态。

## 持久化与音频边界

已提交音频为 16 kHz 单声道 PCM16，数据库提交与已提交采样边界决定持久音频。
暂停不插入静音；显示分组和精修必须保留原始音频锚点，不能虚构逐字时间戳。
派生文字和说话人结果保留来源标识；持久化失败不能显示为已保存。
同一记录详情拥有共享的 AI 状态，总结和对话不能通过竞争重载覆盖较新的历史。

每个转写任务绑定录音 ID 和来源目录。开始新录音后，上一条录音仍可在后台精修。
任务只读写所属录音，迟到的回调不得覆盖其他录音。时间线读取失败时只重读任务所属录音，
禁止用其他录音的缓存补齐。

分别判断音频是否已保存、转写是否已完成。从首个写入失败的片段开始按顺序补写。
重试后仍有片段未保存，跳过该条录音的自动总结。保留回听、重新转写和对已保存文字的手动总结。

交换格式修改须同时核对 [iOS 导入器](../ios/Runner/SessionImporter.swift)和
[Android 归档实现](../android/app/src/main/kotlin/org/hohu/momentai/SessionArchive.kt)，包括两端 ZIP 读取器。
它们在导入记录可见前验证结构、路径、大小边界和内容。
[合成样例生成器](../scripts/generate_m2_contract_fixtures.py)及原生交换测试提供可执行契约证据。
本文不重复所有字段，也不承诺稳定的第三方归档写入 API。

## 安全边界

原生代码负责麦克风和相机权限、录音生命周期与文件访问。
Android 录音在私有 no-backup 存储；iOS 录音使用 Application Support，交换文件使用 Documents，
详见[使用隐私说明](USAGE.zh-CN.md#功能与隐私)。

- [百炼实时转写](../lib/core/asr/bailian_recording.dart)经用户授权后将麦克风音频发往所选 WSS 地址。暂停录音或撤销授权会停止后续发送。[录后转写](../lib/core/asr/post_transcription.dart)在设备上处理已保存的音频。
- [文本请求](../lib/core/ai/ai_request.dart)只使用所选上下文。对话仅附加用户明确关联的记录。用户主动切换模型或服务商后，下次发送仍可带上同一对话中最近的有效问答（最多 6 轮）。发送前重新核对目标配置。启用自动总结后，符合条件的新录音使用保存时选定的总结模型。
- [模型连接](../lib/core/ai/ai_presets.dart)访问远程服务时使用 HTTPS。本地连接允许使用无密钥的明文 HTTP。凭据应保存在安全存储中，携带用户数据的请求应禁用重定向。

服务商和文件分享目标是独立的信任边界。下载哈希用于核对模型文件，转写质量需另行验证。

模型列表和发送预览不持有 API Key。发送前读取最新凭据。
若服务地址或模型 ID 在请求准备期间被修改，取消本次发送并保留对话草稿。
见[回归用例](TESTING.zh-CN.md#回归用例)。

## 扩展流程

1. 先在 `.local/plans/` 明确预期行为、失败恢复和数据兼容性；协作决策通过 Issue 或 PR 共享，不附私有证据。
2. 按表格确定负责模块，契约变动时同步 gateway 和两端原生处理器。持久化结构修改进入各端 store 的迁移路径，
   测试打开旧数据，不能通过删除旧数据完成迁移。
3. 在 `lib/l10n/app_en.arb`、`app_zh.arb` 及必要的原生资源补齐中英文，运行 `flutter gen-l10n`。
   依赖在 `main.dart` 或 `AiServices` 接入，匹配既有所有权和生命周期。
4. 增加合成数据行为回归，执行[受影响检查](TESTING.zh-CN.md)，同步双语指南。产品发行不得开启内部故障工具。

新增长期架构取舍时，在 `docs/decisions/` 维护经过评审的 ADR，并加入清单和导航。
不能把事后整理的说明伪称为已接受的历史决策。本项目没有独立插件注册 API。
