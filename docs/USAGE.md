# Use and protect recordings

[简体中文](USAGE.zh-CN.md) · [Documentation](README.md)

Check [GitHub Releases](https://github.com/aihohu/MomentAI/releases) for published
packages and installation instructions. If no package is available for your
platform, use the [build guide](BUILDING.md). Git contains no model weights,
compiled apps, or signing credentials.

1. On **Home**, tap the microphone and grant access. The built-in Mandarin model works offline.
2. Add photos, notes and highlights. A note marks the moment you open the editor. Pausing and resuming adds no silence to the saved audio.
3. Tap **End recording** and confirm. Find the saved recording by date or keyword on Home. Tap a highlight or note to play from its position.
4. To transcribe an audio file, use the import button at the top left of Home and select **Import audio**. This runs on device and may require a model download.
5. To transfer a complete recording, open its details. In the top-right menu, choose **Share and export**. Create and verify a `.momentai` archive before sharing. On the receiving device, open the import menu on Home, select **Import recording**, review the preview and confirm.

Use **Save to Files** on iPhone or a file provider on Android. If Android offers no local Downloads destination, use
another local provider or transfer through a trusted share destination. Verify
imported audio, photos, and text before deleting the source. Keep archives unchanged;
recompressed, encrypted, split archives and files over 2 GiB are unsupported.

## Features and privacy

- **On-device transcription** uses models on your device. Manage downloads under **Settings → On-device speech models**. Downloads contact the model host. With Bailian selected, **On-device default** identifies the model to use when you switch back.
- **Bailian live transcription** sends microphone audio to Bailian after you select the connection in **Settings → Live transcription** and authorize it. Pausing stops transmission. When you end the recording, the existing connection can finish sending queued audio only if it was captured before you tapped Stop and the device confirms it was saved. The original audio stays on your device. If you skip future prompts for this connection, you can restore them in its settings.
- **Mixed languages** is available for Beijing connections under **Settings → Live transcription**. Keep **Auto-detect** or choose Chinese, English, Japanese, Cantonese, Korean, German, French or Russian. The selection appears beside the model and does not change on-device or post-recording transcription.
- **Use device if Bailian fails** is on by default under **Settings → Live transcription**. During an outage, the app tries your installed on-device default. Language support depends on that model. Recording continues even if the model is unavailable.
- **During the switch**, the device tries to transcribe up to the last 60 seconds of consecutive audio without final text. The timeline preview may change as results arrive. This audio is never resent to Bailian.
- **Returning to Bailian** involves periodic checks of the original connection without sending audio. After 30 seconds of stable connectivity, streaming resumes with new audio only once the service is ready. Starting with the fifth automatic switch to the device in one recording, the connection must remain stable for five minutes. Failed reconnection attempts do not count as switches. Five uninterrupted minutes of Bailian streaming reset the count.
- **Stay on device** or **Stop sending audio** prevents automatic uploads from resuming for this recording. Audio already sent cannot be recalled.
- **On-device refinement** preserves final Bailian text and live text from earlier on-device intervals. If you finish on the device, only the last continuous on-device interval is automatically refined.
- **Transcript gaps** appear on the timeline. On save, if SenseVoice is installed and pending gaps total at most two minutes, the app tries to fill gaps of up to 30 seconds each on your device. For remaining gaps, choose **Transcribe this gap** on the timeline.
- **Transcription diagnostics** stay with the recording on your device. They include the Bailian retry count and, for failed tasks, the time, stage, reason, and any recognized error code. They exclude audio, transcripts, keys, and raw server messages. Exports omit diagnostics.
- **Post-recording language** sets a language preference for recognizing saved audio. AI summaries use existing text.
- While an **AI summary** is generating, stay at the bottom to follow new text or scroll up to read earlier passages. Tap **Stop generating** above the player to stop. When you regenerate a summary, the last complete version remains available.

Keys use platform secure storage.
`.momentai` excludes keys, model files, AI conversations, and app settings.
File providers may use their own cloud storage. Export important recordings before
uninstalling or clearing data; do not rely on system backup for all app content.
Android recordings use no-backup storage; iOS recording storage is in Application
Support, while Documents exposes exchange files. Backup behavior differs by platform.

Build targets are Android ARM64 (API 24+) and iOS (15+); these minimums do not imply
verification on every device. Release notes state actual support and limitations.
Manual transcript correction, cloud synchronization, OCR, cross-recording speaker
identity, and `.tracenote` import are outside the current feature set.

## Help and updates

Open **Settings → Help center** to search offline answers and jump to related settings.
Feedback opens the website. Include the app version and steps to reproduce the issue.
Keep API keys, private recordings and screenshots with personal information out of feedback.

Starting with 0.2.2, the app checks automatically on launch or resume at most once every 24 hours.
In **Settings → About MomentAI**, turn automatic checks off, check manually or read release notes.
The app requests the platform release list from the website and compares versions locally.
The request omits recordings, text, keys and device identifiers. The site receives the IP address and
standard request information. Manual checks still work when automatic checks are off.

- **iPhone** uses the App Store. Availability depends on the current storefront.
- **Official direct Android builds** support pausing and resuming downloads. Before installation
  the app checks the file, package identity, build number and signer. Tap Install and follow the system
  prompts. If asked, allow installation from this source, return and tap Install again.
  A browser download is also available.
  Starting with 0.2.3, you can check again while a download is paused or ready to install.
  A failed check preserves your progress. If the package is unchanged, you can resume or install it.
  Starting with 0.2.4, the app tries to resume interrupted downloads. Tap **Resume download** if it stops again.
  Use **Verify again** to recheck a saved file or **Download again** if it failed verification.
- Export important recordings first. If installation fails, keep the app installed and its data intact.

## Permissions and a first recording

Use a short, non-sensitive sentence on a test device. Microphone permission is
required to record; camera permission is needed only for photos. If denied, open
system settings for MomentAI, enable the needed permission, and retry. Android uses
a microphone foreground service and requests notification permission on supported
OS versions. Notification permission does not replace microphone permission.

After saving, confirm the sentence is audible, the timeline opens its audio position,
and any photo/note is present. Transcription can be imperfect; retain original audio.
If recording is interrupted, inspect the displayed state and recovery entry before
starting another recording. Never assume background capture continued through a call
or an OS termination. If a save fails for lack of space, free unrelated storage and
retry/reopen recovery; do not clear the app's data to recover a recording.

## Optional AI

Add a connection and model under **Settings → AI models and services**, then choose defaults for summaries and questions. You can use a provider preset, Ollama, LM Studio or a custom connection. Availability depends on your account, region and model access. Use local HTTP connections only on trusted networks. HTTP is unencrypted and the app blocks API keys over HTTP.

- **Chat** sends your question and up to 6 recent exchanges from this conversation to the selected model. Attaching recordings or opening **Ask AI** from a recording also includes the selected titles, transcripts and existing speaker labels.
- **Switching models** sends nothing. Your next message shares this context with the new model, even when you switch providers or move from a local model to a cloud service. Start a new conversation to leave out previous exchanges.
- **AI summary** uses the current title, transcript and speaker labels. The first saved summary can replace a default date title with a specific topic. Manually named recordings keep their titles. With **Settings → AI summary → Summarize after saving** enabled, eligible new recordings automatically use the current summary model. This setting remains active when you change models.
- If you see **Summary needs review**, tap **View original response** to inspect the answer. The last successful summary, title and preview stay in place. Tap **Regenerate** and confirm to request a new summary. MomentAI does not retry automatically.
- Tap **Play passage** in a summary to check the original wording. Playback starts up to 1.5 seconds before a verified word timestamp or at the start of the segment if timing is unavailable. Live word timestamps do not survive an app restart. If there is no unique match, only the text is shown. A local gap does not disable verified passages elsewhere. Quotes can span consecutive segments but cannot cross pauses, interruptions or gaps.
- Chat groups sources by recording. Expand the list to see more than three, then tap a time to find the passage.
- If part of the transcript fails to save, MomentAI skips the automatic summary for that recording. Choose **Transcribe again** in the recording details, then start a summary manually. You can also summarize just the text that was saved.
- These text requests exclude audio, photos and notes. Deleting a recording leaves existing independent chats in place. Delete those conversations separately if needed.

The base URL cannot contain embedded credentials, a query, or a fragment. For an
authentication/model error, check the key, endpoint and model ID with that provider;
do not paste the key into an issue. Cancellation stops local generation handling but
the provider may still charge. AI output needs human review and is not original audio.

## Confirm a transfer

If a recovered recording ends before an annotation or transcript segment, MomentAI blocks the full export.
Keep the original record. Choose **Share and export → WAV audio** to share the playable audio separately.

Use the export/import sequence above with a short synthetic recording. Compare
playback duration, a known audio position, text and photos on the receiving device.
For rejected archives, transfer the original `.momentai` again without repackaging;
keep the source until verified. Import is a copy, not synchronization. If you need
to recover from uninstall/data removal without an export, this app provides no cloud
restore service. Report a reproducible problem using the [contribution guide](../CONTRIBUTING.md).
