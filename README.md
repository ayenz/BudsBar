# BudsBar

[![CI](https://img.shields.io/github/actions/workflow/status/ayenz/BudsBar/ci.yml?branch=main&label=CI)](https://github.com/ayenz/BudsBar/actions/workflows/ci.yml)
[![macOS 13+](https://img.shields.io/badge/macOS-13%2B-lightgrey)](#install)
[![Swift 6](https://img.shields.io/badge/Swift-6-orange)](#build-from-source)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![Latest release](https://img.shields.io/github/v/release/ayenz/BudsBar)](https://github.com/ayenz/BudsBar/releases/latest)

A native macOS menu bar app for HUAWEI FreeBuds earbuds: battery, noise control, gestures,
equalizer and low latency mode, without the phone app.

<p>
  <img src="docs/screenshots/popover-light.png" width="280" alt="Popover, light appearance">
  <img src="docs/screenshots/popover-dark.png" width="280" alt="Popover, dark appearance">
  <img src="docs/screenshots/hud-light.png" width="300" alt="Battery panel shown when the earbuds connect">
</p>

## Features

- Battery for the left bud, right bud and case, with charging state. Updates live.
- Noise control: Off, Cancellation, Awareness, and the ANC level (Comfort, General, Ultra,
  Dynamic). Changes made with the touch-and-hold gesture show up in the app.
- Gestures: double tap, triple tap and touch and hold for each bud, the in-call actions, and the
  noise control modes cycled by touch and hold.
- Equalizer: built-in presets and the user presets stored on the earbuds.
- Low latency mode, re-applied after every reconnect.
- A small battery panel when the earbuds connect, and a menu bar item that is only shown while
  they are connected (both optional).
- Finds paired Huawei earbuds automatically, including renamed ones.
- Never touches the audio connection: only the earbuds' control channel is opened and closed.

Only the options the earbuds report as supported are shown, and every change is confirmed by
reading the setting back.

<p>
  <img src="docs/screenshots/settings-general.png" width="420" alt="Settings, General tab">
  <img src="docs/screenshots/settings-gestures.png" width="420" alt="Settings, Gestures tab">
</p>

## Supported devices

| Model | Status |
|---|---|
| FreeBuds SE 4 ANC (firmware 1.9.0.199) | Tested, all features above |
| Other FreeBuds / FreeClip models | Untested. Battery and noise control are likely to work; gestures, equalizer and ANC levels differ between models, and unsupported controls are hidden |
| FreeBuds 5i | Untested. May drop the connection, see [OpenFreebuds #142](https://github.com/melianmiko/OpenFreebuds/issues/142) |

Reports from other models are welcome: open a
[device report](https://github.com/ayenz/BudsBar/issues/new?template=device_report.yml).

## Install

Requires macOS 13 or later.

1. Download `BudsBar-<version>.zip` from
   [Releases](https://github.com/ayenz/BudsBar/releases/latest) and unzip it.
2. Move `BudsBar.app` to `/Applications`.
3. The app is not notarized, so the first launch has to be confirmed: right-click the app,
   choose **Open**, then **Open** again. Alternatively run
   `xattr -dr com.apple.quarantine /Applications/BudsBar.app` once.
4. Allow Bluetooth access when macOS asks.

The earbuds must be paired with the Mac and connected as a normal Bluetooth audio device.

## Build from source

Requires Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
xcodebuild -project BudsBar.xcodeproj -scheme BudsBar -configuration Release \
  -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Release/BudsBar.app
```

Run the unit tests with
`xcodebuild -project BudsBar.xcodeproj -scheme BudsBar -derivedDataPath build/DerivedData test`.
The tests never use Bluetooth. More in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) and
[CONTRIBUTING.md](CONTRIBUTING.md).

## How it works

Huawei earbuds expose a control protocol on an RFCOMM (Serial Port Profile) channel next to the
audio profiles. BudsBar finds that channel through SDP, opens it with IOBluetooth and exchanges
small framed commands (`5A | length | 00 | service | command | TLV parameters | CRC-16`). The
channel is opened only after macOS has finished setting up the audio connection, because opening
it earlier can leave the earbuds connected without sound. The protocol is described in
[docs/PROTOCOL.md](docs/PROTOCOL.md).

## Known issues

- **Earbuds connected but no sound, or only mono call-quality audio.** When the earbuds'
  microphone is the default input and any app opens it, macOS switches the earbuds from A2DP
  (stereo, 44.1/48 kHz) to HFP (mono, 16 kHz); with the FreeBuds SE 4 ANC this often ends in no
  sound at all until they reconnect. macOS has no setting to pin the input device and picks the
  earbuds' microphone on every connect, so the **Use Mac microphone** option (on by default)
  makes the built-in microphone the default input when the earbuds connect. A microphone you pick
  yourself is kept until the next reconnect; turn the option off to use the earbuds' microphone
  for calls.
- **Still no sound.** Disconnect and reconnect the earbuds from the Bluetooth menu, or put them
  back in the case for a few seconds. If they do not appear as an audio device at all, restart the
  Bluetooth and audio services (`sudo pkill bluetoothd; sudo killall coreaudiod`) or restart the
  Mac.
- **Control channel does not open.** Only one app can hold the control channel. Close the HUAWEI
  AI Life app on the phone (or disconnect the phone), then press **Reconnect** in
  Settings → General.
- **Low latency turns off after reconnecting.** The earbuds reset it on every connect. BudsBar
  sets it back to your last choice; this can be turned off in Settings → General.
- **Gatekeeper warning on first launch.** The app is ad-hoc signed and not notarized (see
  [Install](#install)). After updating the app, macOS may ask for Bluetooth permission again.
- **Limited model coverage.** Only the FreeBuds SE 4 ANC has been tested. Other models may show
  fewer controls, and the FreeBuds 5i may drop the connection.
- User equalizer presets can be selected but not created or edited.

## Credits

The protocol knowledge behind BudsBar comes from the reverse-engineering work of:

- [OpenFreebuds](https://github.com/melianmiko/OpenFreebuds) by melianmiko (GPL-3.0)
- [FreeBuddy](https://github.com/TheLastGimbus/FreeBuddy) by TheLastGimbus

BudsBar is an independent implementation and contains no code from either project. A few raw
protocol frames published in their test suites are used as test vectors in
[docs/protocol_ref.py](docs/protocol_ref.py).

## Disclaimer

BudsBar is not affiliated with, endorsed by or supported by Huawei. HUAWEI and FreeBuds are
trademarks of their respective owners.

## License

[MIT](LICENSE)
