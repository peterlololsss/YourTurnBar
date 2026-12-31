# What works with each agent

YourTurnBar reads the agents' own Mac apps. What it can do depends on what each app shows, so this page says for every feature whether it was tried in the real app.

- **Tested**: done against the real agent app. Where the test predates the public build, the table says so.
- **Partly**: some of it was tested. The limit is given.
- **Not tested**: written and covered by automated tests, never seen in the real app.
- **In the app**: YourTurnBar takes you there, and you finish the step yourself.

Last tested on macOS 27.3 with ChatGPT 26.1218, Muse 20.1, Gemini 1.159 and Claude Duet 1.261226. The package targets macOS 14, but older systems have not been tested. Claude Duet itself needs macOS 26.5.

## The daily loop

| | ChatGPT Dot | Meta Muse | Google Gemini (Agent) | Claude Duet |
|---|---|---|---|---|
| See that it is waiting for you | Tested | Tested | Tested | Tested, from its menu |
| Read replies | Tested | Tested | Tested | Tested in the selected channel |
| Send a message | Tested | Tested | Tested | The shared conversation backend previously sent to a dedicated channel in the development build. The public build was checked live for reading. |
| Queue a message until it can be sent | Tested | Tested, while Muse wakes up | Tested | Draft waits for review and an explicit send |
| Pick one of its options | Tested | Not tested | Tested. YourTurnBar selects the option and then presses Submit. | Suggested reply buttons. The current public build has automated tests for recognition and guards; pressing a real option was not retested. |
| Allow once, deny | Tested | Partly: file requests, with the code behind the button and not the button itself | Not tested | Review recognized requests in the panel, decide in Duet. Card recognition has automated tests. |
| Always allow | Not tested | Not tested | Not tested | In the app |
| Works with its menu bar icon hidden | Tested | Tested | Tested | No, the icon has to stay |

## Menu bar functions

| Agent | Functions in the Actions list | State | Limits |
|---|---|---|---|
| Dot | Start and end a call, mute, call transcript, dictation, live transcription, panel size, shortcut settings, open in ChatGPT, remove or restore its icon | Tested | Attaching a file ends in ChatGPT's own file dialog. If you remove the icon with the Dot's own command, the Dot's helper stops and YourTurnBar cannot reach it. |
| Muse | Start and end a call, mute, speaker, captions, dictation, quick chat, check for updates, open, quit | Partly: not mute, speaker and captions | See "Muse's shortcuts" below. |
| Gemini | Open, Mini Chat, settings, check for updates, quit | Tested | Only the Agent conversation is read, not ordinary chats. |
| Duet | Every row of its menu, as Duet shows it, including "Needs you" | Partly: Open, Settings and "Needs you" were pressed in the real app | Rows such as Stop Sharing or Sign Out ask for a second click. YourTurnBar presses a row only while the menu is the same as the one you saw. |

## Things to know

**Dot.** After ChatGPT starts, the Dot's panel has to open once before messages can be sent. YourTurnBar can do that by itself: the panel shows for up to 0.6 seconds and holds the keyboard for one to two seconds. The approvals that were tested are the requests the Dot writes into its conversation; a separate approval dialog of ChatGPT has never come up. "Not detected" means that the Dot's helper is not running, for example because the current ChatGPT account does not include it.

**Muse.** Muse disconnects after a few idle minutes, and messages sent then are lost. YourTurnBar holds your message, wakes Muse and sends it afterwards. Muse shows for about half a second, or one second if it was minimized. Folder access has to be granted in Muse.

**Muse's shortcuts.** YourTurnBar starts calls, dictation and quick chat by sending Muse's default keyboard shortcuts (⌃⌥⌘ with Y, I and U). **If you changed or turned off that shortcut in Muse, the keys go to the app in front**, which may do something of its own with them. Leave these three functions alone in that case.

**Gemini.** The Agent page has to be open in Gemini, though its window may be closed. YourTurnBar can open that page by itself; the window shows for about 0.4 seconds. If Gemini is hidden and shows another page, YourTurnBar changes it back without showing it, unless you left a draft there. Payments and sign-in steps are finished in Gemini.

**Duet.** The panel reads one selected channel from its native window. Select a channel to attach to its open window or, if Duet offers that action, open it in a new window. Existing windows stay on their own channels. Clicking Reconnect may open Duet. Read and send work with the channel window in the background. Recent messages appear in screen order. Usage notices and other references are under Duet details. A queued draft waits for you to review the reply and choose Send. Recognized permission requests appear in Needs attention and in the conversation. The card shows the details Duet exposes and opens Duet for the decision. Requests exposed only in a notification may have no details in the panel.

The steps that show a window run only after about 20 seconds without keyboard or mouse input, while YourTurnBar's panel is closed, and not while YourTurnBar sees a full-screen app in front. Each one has its own switch in Settings.

## When an agent's app is updated

An update can move or rename what YourTurnBar looks for. It then shows "Unsupported version" for that agent and the time of the last reading. It does not show an empty list, because "nothing is waiting" would be a guess. Please [open an issue](../../../issues/new/choose) with the app's version number.
