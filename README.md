<div align="center">

<img src="assets/icon.svg" width="112" alt="">

# YourTurnBar

**See which AI agent needs you, and answer it.**

Read and reply to ChatGPT Dot, Meta Muse, Google Gemini and Claude Duet from one menu bar panel.<br>
Review requests and see which agent is waiting.

[Why](#why) · [What works](#what-works) · [Try the demo](#try-the-demo) · [Install](#install) · [Privacy](#privacy-and-permissions) · [Limits](#known-limits)

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-555) ![Swift](https://img.shields.io/badge/Swift-no%20dependencies-555) [![MIT license](https://img.shields.io/badge/license-MIT-555)](LICENSE)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/hero-dark.png">
  <img src="assets/hero-light.png" width="820" alt="The YourTurnBar panel under the menu bar. Muse asks to move a file, Dot offers two drafts, Gemini asks a question. Below them is the list of all four agents.">
</picture>

<sub>Sample data from the built-in demo. The app shows each agent's own icon if its app is installed.</sub>

</div>

> [!NOTE]
> **Developer preview.** There is no download yet. You build it yourself with Xcode 27.

## Why

ChatGPT Dot, Meta Muse, Claude Duet and Google Gemini each have their own Mac app and their own place in the menu bar. They work while you do something else, then stop and wait: for a yes, a choice, an answer. To find out which one is waiting, you check each of them.

YourTurnBar puts that in one list.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/before-after-dark.svg">
  <img src="assets/before-after-light.svg" alt="Without YourTurnBar you check four places. With YourTurnBar you check one list.">
</picture>

- **One queue.** Approvals come first, because some expire. Then choices, then questions.
- **Answer in place.** Reply, pick an option, or allow a request once. You see the exact files or command first.
- **Fewer icons, if you want.** Hide the Dot, Muse and Gemini icons in System Settings › Menu Bar, and YourTurnBar keeps working. Duet's icon has to stay.
- **Your apps, your logins.** It works through the Mac apps you already use. It asks for no password, cookie or API key.
- **Says when it can't tell.** If an agent cannot be read, the panel shows that instead of an empty list.

## What works

| | ChatGPT Dot | Meta Muse | Google Gemini | Claude Duet |
|---|:-:|:-:|:-:|:-:|
| See that it is waiting | ✓ | ✓ | ✓ | ✓ from its menu |
| Read and reply | ✓ | ✓ | ✓ | ✓ selected channel |
| Pick an option | ✓ | untested | ✓ | untested, suggested replies |
| Allow or deny a request | ✓ | partly, files | untested | – |
| Functions of its menu bar item | ✓ | ✓ most | ✓ | ✓ mirrored |
| You can hide its own icon | ✓ | ✓ | ✓ | no |

✓ was done in the real app. *Partly* and *most* are explained in the details. *Untested* is written and has automated tests, but has not been seen in the real app. – stays in the agent's own app. *Always Allow* is untested everywhere. Details, versions and side effects: [docs/COVERAGE.md](docs/COVERAGE.md).

## Try the demo

You need Xcode 27. The demo runs the real panel with invented agents. It needs no permission and touches no other app. Click **Quit** in the panel to end it.

```sh
git clone https://github.com/peterlololsss/YourTurnBar.git
cd YourTurnBar
swift run YourTurnBar --demo --open-panel
```

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/demo-dark.gif">
  <img src="assets/demo-light.gif" width="432" alt="Three agents wait. Muse's request is allowed once, one of Dot's drafts is chosen, Gemini's question is answered in text. Then none of the three has an open request.">
</picture>

## Install

You need macOS 14 or later and Xcode 27. YourTurnBar has been tested on macOS 27.3 only.

1. **Build** the app and move it to Applications:

   ```sh
   ./Scripts/build-app.sh
   cp -R dist/YourTurnBar.app /Applications/
   open /Applications/YourTurnBar.app
   ```

2. **Allow it.** Open the panel with the menu bar icon or <kbd>⌃</kbd><kbd>⌥</kbd><kbd>A</kbd> and click **Open System Settings**. Turn YourTurnBar on under **System & App Protection Override**. Before macOS 27.3 the page is called **Accessibility**.

3. **Choose your agents** in Settings. Agents that are not installed do not appear.

<details>
<summary>Keep the permission when you rebuild</summary>

By default the script signs the app ad hoc, and macOS treats every new build as a new app. If you have a code signing identity, use it for every build:

```sh
security find-identity -v -p codesigning
YOURTURNBAR_SIGN_IDENTITY="<name or SHA-1>" ./Scripts/build-app.sh
```

If the switch looks on but YourTurnBar still asks, remove the old entry from the list and add the app again.

</details>

## Privacy and permissions

macOS describes this permission as full control of your Mac, and that is what it allows. So here is what YourTurnBar does with it:

- It reads the four agents' apps and presses what you choose there.
- **Approvals always need you**: a click, or Space on the button you selected. Return never approves. The request is read again right before it is pressed. If it changed, nothing is pressed.
- It makes no network requests of its own. There is no server, account, analytics or update check.
- Messages are kept in a folder that only your user can open, as plain files, for 30 days by default.
- Some steps run without a new click. It sends messages that you queued for Dot, Muse or Gemini, it can turn a hidden Gemini window back to the Agent page, and after about 20 idle seconds it can briefly open an agent's window to reach it. Each agent's automatic opening has its own switch in Settings.

The full list, including what is stored and how to remove it: [docs/PRIVACY.md](docs/PRIVACY.md).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/how-it-works-dark.svg">
  <img src="assets/how-it-works-light.svg" alt="The four agents' apps, the macOS permission and YourTurnBar, all on your Mac. YourTurnBar reads each agent, sorts what waits for you, shows one panel, and checks again before it presses once.">
</picture>

## Known limits

- **It depends on the agents' apps.** YourTurnBar reads what they show, so an update can break an agent until YourTurnBar is updated. It then says "Unsupported version".
- **Duet follows one channel at a time.** The channel needs its own Duet window, which can stay in the background. Selecting a channel or clicking Reconnect can open a new window. The panel shows recognized permission requests so you can review and decide in Duet. The menu needs Duet's own menu bar icon.
- **The macOS 27.3 indicator stays.** The pill with a number counts every app that controls another app, and YourTurnBar is one of them.
- **The vendors' terms** may limit automated use of their apps. Read them and decide for yourself.

## Questions

<details>
<summary>Does it remove the other menu bar icons?</summary>

No. You can hide the icons of Dot, Muse and Gemini yourself in System Settings › Menu Bar, and YourTurnBar keeps working. Do not use the Dot's own "remove" command, because that stops the Dot's helper. Duet's icon has to stay.

</details>

<details>
<summary>Is this for coding agents such as Claude Code or Codex?</summary>

No. It is for the personal agents that run in the background and come back to you. For usage limits of coding tools look at [CodexBar](https://github.com/steipete/CodexBar), and for switching their providers at [CC Switch](https://github.com/farion1231/cc-switch).

</details>

<details>
<summary>How is it different from BotArk?</summary>

[BotArk](https://github.com/qybaihe/botark) is a workspace that connects to your accounts itself and covers more services. YourTurnBar is a small native panel on top of the Mac apps you are already signed in to.

</details>

<details>
<summary>Can it support another agent?</summary>

If the agent has a Mac app, probably. An agent is one module behind [one protocol](Sources/AgentCore/AgentBackend.swift). [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) has the steps.

</details>

## Contributing

Reports about new versions of the agents' apps help most. See [CONTRIBUTING.md](CONTRIBUTING.md). Report security problems [privately](SECURITY.md).

## License and trademarks

[MIT](LICENSE). YourTurnBar is an independent project. It is not affiliated with, endorsed by or sponsored by OpenAI, Meta, Anthropic, Google or Apple. Their product names belong to them and are used here only to say what YourTurnBar works with.
