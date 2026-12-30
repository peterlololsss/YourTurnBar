# Contributing

Bug reports, notes on a new version of an agent's app, and pull requests are welcome.

## Report a problem

Use the issue forms. Say which agent, which version of its app, and which version of macOS. **Remove names, messages and file paths from screenshots**: the issue is public. Security problems go through [SECURITY.md](SECURITY.md) instead.

## Build and test

You need Xcode 27. There is nothing else to install.

```sh
swift build
swift test --parallel --num-workers 10   # most tests wait, so more workers than cores is fine
swift run YourTurnBar --demo --open-panel
./Scripts/build-app.sh            # dist/YourTurnBar.app
```

The tests use scripted agents. They touch no other app and need no permission.

For work against the real apps, sign your builds with a fixed identity. With the default ad hoc signature macOS treats every build as a new app and forgets the permission:

```sh
security find-identity -v -p codesigning
YOURTURNBAR_SIGN_IDENTITY="<name or SHA-1>" ./Scripts/build-app.sh
```

Do not share a build that is signed with a personal Apple Development certificate. Its signature contains your name and email address.

## Code

- Read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) first. The six rules there are requirements, not preferences.
- Format before you commit: `swift format --in-place --parallel --recursive Package.swift Sources Tests`. CI checks it.
- Follow the [Swift API Design Guidelines](https://www.swift.org/documentation/api-design-guidelines/). Comments say why, not what.
- No new dependencies without an issue first.
- Text that the user reads is short, neutral English. Put it next to the existing text in `AgentUI`.
- Code, comments and documents are in English. Labels in other languages belong only in recognizers and their tests, where they match what an agent's app shows.
- Test data is invented. Never commit recordings, screenshots or messages from a real account.

## Pull requests

- One topic per pull request, with a short imperative title such as "Recognize Muse's new file card".
- Say what you tried in the real app and with which version. "Automated tests only" is a fine answer if you say so.
- Changed something visible? Add a picture from `--demo`. `Scripts/make-pictures.sh` and `Scripts/make-icon.sh` make the pictures, the animation and the icon in this repository again.
- Changed what an agent supports? Update [docs/COVERAGE.md](docs/COVERAGE.md) and [CHANGELOG.md](CHANGELOG.md).
