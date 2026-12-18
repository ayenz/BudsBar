# Contributing

Bug reports, device reports and pull requests are welcome. Please write issues, commits and
code comments in English.

## Building and testing

Requires Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
xcodebuild -project BudsBar.xcodeproj -scheme BudsBar -derivedDataPath build/DerivedData test
xcodebuild -project BudsBar.xcodeproj -scheme BudsBar -configuration Release \
  -derivedDataPath build/DerivedData build
```

The unit tests never use Bluetooth and must pass before a pull request is merged. CI runs them
on every push and pull request. Debug options, code layout and logging are described in
[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md); the protocol in [docs/PROTOCOL.md](docs/PROTOCOL.md).

## Pull requests

- Keep each pull request small and focused on one change.
- Test changes that touch Bluetooth, the protocol or audio handling on real earbuds, and say in
  the pull request which model and firmware version you used.
- Add or update unit tests for protocol parsing and policy logic.
- Do not include Bluetooth addresses, serial numbers or other personal data in code, tests, logs
  or screenshots.

## Reporting a new model

Open a [device report](https://github.com/ayenz/BudsBar/issues/new?template=device_report.yml)
with the model, firmware and which controls work. Output of `Tools/Probe/run.sh` helps.
