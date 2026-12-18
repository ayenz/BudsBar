# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-12-18

First public release. Tested only on the HUAWEI FreeBuds SE 4 ANC (firmware 1.9.0.199).

### Added

- Menu bar item with the battery level of the lowest bud, shown only while the earbuds are
  connected (optional).
- Popover with battery for both buds and the case, noise control with ANC levels, equalizer
  presets and low latency mode.
- Settings window with gestures (double tap, triple tap, touch and hold, in-call actions and the
  noise control cycle), device selection and app options.
- Battery panel shown when the earbuds connect (optional).
- Automatic detection of paired Huawei earbuds, including renamed ones.
- Low latency mode is re-applied after every reconnect (optional).
- "Use Mac microphone" keeps the built-in microphone as the default input so macOS does not switch
  the earbuds to mono call audio (optional, on by default).
- The control channel opens only after the audio connection is ready, and is reopened
  automatically when it stops responding.
- Launch at login.

[Unreleased]: https://github.com/ayenz/BudsBar/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/ayenz/BudsBar/releases/tag/v0.1.0
