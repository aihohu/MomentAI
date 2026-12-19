# MomentAI

[简体中文](README.zh-CN.md) · [Website](https://moment.hohu.org) · [GitHub](https://github.com/aihohu/MomentAI)

**Let sound, images, and thoughts leave a trace.**

MomentAI (迹录时刻) is a recording notebook for iOS and Android. Record or import
audio and revisit transcripts, photos, notes and highlights on one timeline.
Live transcription runs on device by default. Bailian is an optional cloud service.

## Get started

Follow the [user guide](docs/USAGE.md) to record, replay, export, and import, including
permissions and data retention. The [documentation index](docs/README.md) provides
reading paths for users, developers, and maintainers.

## Features and privacy

When you select and authorize Bailian, microphone audio goes to that connection.
Post-recording transcription runs on device. Summaries and chat use your chosen
model. Chat never attaches your library automatically. See the
[user guide](docs/USAGE.md#features-and-privacy) for scope, data flows, and limitations.

## Build from source

Follow the [build guide](docs/BUILDING.md) for pinned tools, dependencies, models,
and native runtimes. [pubspec.yaml](pubspec.yaml) defines the application version;
the corresponding release notes define packaged support.

### Android

[Android build and installation](docs/BUILDING.md#android).

### iOS

[iOS build and signing](docs/BUILDING.md#ios).

## Contribute and report

Read [Contributing](CONTRIBUTING.md) for code, tests, formatting, and commit rules.
Use the [bug report form](https://github.com/aihohu/MomentAI/issues/new?template=bug_report.yml)
with version, device/OS, reproduction steps, and sanitized evidence. Vulnerabilities
use [Security](SECURITY.md); community participation follows [Code of conduct](CODE_OF_CONDUCT.md).

## License

First-party source uses [Apache License 2.0](LICENSE), with attribution in [NOTICE](NOTICE).
Dependencies and models retain their own terms in [Third-party notices](THIRD_PARTY_NOTICES.md).
The MomentAI logo and icons are **Copyright 2026 hohu.org**; project redistribution
permission is stated in [Logo and application icons](THIRD_PARTY_NOTICES.md#logo-and-application-icons).
