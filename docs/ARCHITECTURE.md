# Change the application safely

[简体中文](ARCHITECTURE.zh-CN.md) · [Documentation](README.md)

For developers extending existing behavior after [build setup](BUILDING.md).

| Responsibility | Implementation entry |
| --- | --- |
| Dependency construction and app entry | [main.dart](../lib/main.dart) |
| Product navigation and session detail ownership | [app coordinator](../lib/product/app_coordinator.dart), [detail controller](../lib/product/session_detail_controller.dart) |
| Domain data | [domain](../lib/domain) |
| Recording, transcription and playback | [Dart interfaces](../lib/core/session/recording_ports.dart), [native adapter](../lib/poc/poc_bridge.dart) |
| Local speech models | [Tasks and activation](../lib/core/models/local_model_manager.dart), [file verification and installation](../lib/core/models/local_model_installer.dart) |
| Session CRUD and exchange | [repository](../lib/core/session/session_repository.dart), [transfer gateway](../lib/core/session/session_transfer_gateway.dart) |
| Native persistence | [Swift store](../ios/Runner/SessionStore.swift), [Kotlin store](../android/app/src/main/kotlin/org/hohu/momentai/SessionStore.kt) |
| AI provider, credentials and document storage | [service wiring](../lib/product/ai_services.dart), [AI core](../lib/core/ai) |

The app entry point injects `NativePoCBridge` through the interfaces each controller
needs. For example, `TranscriptionRuntime` provides recording events, committed audio
and timeline access. Fault injection belongs to `RecordingDiagnostics`. For platform
changes, check channel names, fields and legacy payloads across the Dart interfaces,
the adapter and both native handlers.

[Session detail](../lib/product/pages/session_detail_page.dart) coordinates search,
scroll anchors and playback tracking. The player, speaker analysis and export sheet
are [separate widgets](../lib/product/widgets). Standalone and recording chats share
[presentation logic](../lib/product/ai_chat_presentation.dart) and own their page state.

## Persistence and audio boundaries

Committed audio is mono PCM16 at 16 kHz. Database commits and committed sample
bounds define durable audio. Pause does not insert silence. Display grouping and
refinement must preserve original audio anchors; they cannot invent word timestamps.
Derived text/speaker results retain their source identity. A failed persistence
operation must not be presented as saved. One session-detail owner shares AI state
between summary and conversation; competing reloads must not replace newer history.

Bind each transcription task to its recording ID and source directory.
Background refinement can finish after a new recording starts. Read and write
only the task's own recording. A late callback must never update a different
recording. If a timeline read fails, retry against the original recording
without falling back to another recording's cache.

Track saved audio and transcript completion separately. Resume at the first
failed segment and write the remaining segments in order. If a write still
fails after retries, skip automatic summarization. Keep playback,
retranscription and manual summarization of saved text available.

Review exchange changes against both [iOS importer](../ios/Runner/SessionImporter.swift)
and [Android archive implementation](../android/app/src/main/kotlin/org/hohu/momentai/SessionArchive.kt),
including their ZIP readers. They validate archive structure, paths, size bounds and
payloads before publishing an imported session. The [synthetic fixture generator](../scripts/generate_m2_contract_fixtures.py)
and native exchange tests are executable contract evidence. This page does not
repeat every field or promise a stable third-party archive writer API.

## Security boundaries

Native code owns microphone/camera permissions, capture lifecycle and filesystem
access. Android uses private no-backup recording storage; iOS uses Application
Support for recordings and Documents for exchange. See [user privacy](USAGE.md#features-and-privacy).

- [Real-time Bailian transcription](../lib/core/asr/bailian_recording.dart) sends microphone audio to the selected WSS endpoint with the user's permission. Pause and revocation stop further transmission. [Post-recording transcription](../lib/core/asr/post_transcription.dart) processes saved audio on the device.
- [Text requests](../lib/core/ai/ai_request.dart) use the selected context. Chat includes recordings only when explicitly linked. When the user selects another model or provider, the next message can include up to 6 recent eligible exchanges from the same conversation. The app rechecks the destination before sending. When automatic summaries are enabled, eligible new recordings use the summary model selected at save time.
- [Model connections](../lib/core/ai/ai_presets.dart) use HTTPS for remote services. A local connection can use unencrypted HTTP without a key. Keep credentials in secure storage and disable redirects for requests that carry user data.

Providers and file-sharing destinations are separate trust boundaries. Model download hashes verify the pinned input. Evaluate transcript quality separately.

Keep API keys out of model lists and send previews. Read the current credentials
just before sending. If the endpoint or model ID changed during preparation,
cancel the request before dispatch and keep the chat draft.
See the [regression cases](TESTING.md#regression-cases).

## Extension workflow

1. Write the proposed behavior, failure/recovery cases and data compatibility in
   `.local/plans/`; share collaborative decisions in an Issue or PR without private evidence.
2. Identify the owner in the table and update the gateway plus both native handlers
   if the contract changes. Put persistent schema changes in each platform's store
   migration path; test opening older data instead of deleting it.
3. Add English/Chinese UI strings in `lib/l10n/app_en.arb` and `app_zh.arb` and native
   resources when needed; run `flutter gen-l10n`. Register dependencies in `main.dart`
   or `AiServices`, matching the existing ownership lifetime.
4. Add synthetic behavioral regressions, run [affected checks](TESTING.md), and update
   both guide languages. Never enable internal fault tools in a product release.

Record new long-lived tradeoffs as reviewed ADRs under `docs/decisions/` and add them
to the manifest and navigation. Do not label a reconstructed explanation an accepted
historical decision. There is no independent plugin registration API in this project.
