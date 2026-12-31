# Architecture

YourTurnBar is a Swift package without dependencies: AppKit for the menu bar item and the window, SwiftUI for the panel.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/how-it-works-dark.svg">
  <img alt="YourTurnBar reads the agents' own Mac apps through the macOS accessibility interface. Everything happens on your Mac." src="../assets/how-it-works-light.svg">
</picture>

## Modules

| Module | Job | Must not know about |
|---|---|---|
| `AgentCore` | The backend contract, session rules, ordering, storage, the scripted `FakeAgent` | AppKit, any vendor module. It knows the agents' names and ids. |
| `AXKit` | Accessibility elements, windows, keys, idle time | Any agent |
| `DotAgent`, `MuseAgent`, `GeminiAgent` | One vendor each: find the page, recognize what is on it, press | Each other, the panel |
| `AgentMenus`, `DuetAgent` | Claude Duet's menu and the selected conversation window | Other vendors, the panel |
| `AgentUI` | Panel, settings and every word the user reads | Any vendor module |
| `YourTurnBar` | Icon, window, shortcut, notifications, launch options | – |

Only [`Backends.swift`](../Sources/YourTurnBar/Backends.swift) creates a real backend.

## From a vendor's window to the panel

1. A backend scans its app and turns the accessibility tree into an `AgentReading`: messages, cards, activity, and whether the reading is complete.
2. `AgentSession` merges it with what is stored, and decides what is new and who is waiting.
3. `Presentation` turns that state into rows, words and buttons. It is plain code and tested without a window.
4. SwiftUI draws it.

A click goes the other way as a `CardAnswer` or `OutgoingMessage` that carries the exact card the user saw.

## Rules that do not bend

1. **Unknown is not empty.** If the expected structure is missing, a backend reports that it cannot read. It never reports "no messages".
2. **An approval needs the user.** That is a click, or Space on the button they selected. The Return key never approves. The card is read again directly before the press, and nothing is pressed if it changed.
3. **Answer once, send once.** If the result is unclear, YourTurnBar says so and leaves the decision to the user. It does not try again.
4. **The user's text comes first.** A backend looks at the vendor's input right before it writes. If there is text that YourTurnBar did not write, it does not send.
5. **No surprise windows.** A vendor window may show only for a function that needs it, and the panel says so before the click. Automatic work waits for an idle keyboard and mouse.
6. **Nothing private in logs.** No message text, names, paths or account data.

## Add an agent

1. Make a module that depends on `AgentCore` and `AXKit`, and implement [`AgentBackend`](../Sources/AgentCore/AgentBackend.swift). Its comments are the contract.
2. Keep recognition apart from pressing. A recognizer is a function from a tree of nodes to a reading, so it can be tested with invented trees.
3. Add the identity in `AgentCore/Identity.swift`, the backend in `Backends.swift`, and the app in `VendorApps.swift`.
4. Test the hard cases: an app that is closed, half loaded or updated, a card that changes between reading and pressing, a press without a visible result.
5. Add the agent to [COVERAGE.md](COVERAGE.md) and say what you tried in the real app.

## Demo mode

`YourTurnBar --demo` runs the real panel on scripted agents. It touches no other app, and its temporary records are deleted on a normal quit. It uses the shortcut ⌃⌥A like the real app. `--help` lists the scenarios. Use it for screenshots and for work on the interface:

```sh
swift run YourTurnBar --demo --open-panel
swift run YourTurnBar --demo dot=choiceCard,muse=approval,gemini=waitingQuestion
```
