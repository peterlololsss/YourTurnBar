# Privacy and permissions

YourTurnBar has no server, no account, no analytics and no update check. Its code makes no network requests. Your messages travel only through the agents' own apps, under those vendors' terms.

## Permissions

| Permission | Why | When you are asked | Without it |
|---|---|---|---|
| **System & App Protection Override** (macOS 27.3 and later) or **Accessibility** (earlier versions) | To read the windows and menus of the agents' apps and to press what you choose | When you click Open System Settings in YourTurnBar | No agent can be read |
| **Notifications** | To say who is waiting | When you click Turn On Notifications | You see it only in the menu bar and the panel |
| **Microphone** and **Speech Recognition** (two separate permissions) | Only for YourTurnBar's own dictation, which is off by default. A language that cannot be recognized on this Mac is refused. | When you switch the dictation on | Typing and other dictation tools work as usual |

YourTurnBar does not ask for Screen Recording, Full Disk Access, Automation, Contacts or Calendar.

**Take the first permission seriously.** macOS words it as full control of your Mac and all apps, and technically that is what it allows. YourTurnBar's code limits itself to the four agents' apps, but macOS does not enforce that limit. Read [the code that touches other apps](../Sources/AXKit), or run `YourTurnBar --demo`, which needs no permission at all.

### The indicator in macOS 27.3

macOS 27.3 shows a pill with a number in the menu bar while any app controls another app. YourTurnBar works by reading other apps, so **it is counted there too**. It does not remove or hide the indicator.

## What YourTurnBar reads

- The window or panel of ChatGPT's Dot, of Muse and of Gemini's Agent page, and the menu and selected channel window of Claude Duet. The channel picker also reads channel names from Duet's sidebar.
- Whether an agent's app is installed and running, and its version.
- Whether a full-screen app is in front and how long keyboard and mouse have been idle. YourTurnBar does not record what you type.

It reads no passwords, cookies or tokens, and it never signs in for you.

### Undocumented macOS functions

To reach a closed window and to find the desktop a window is on, YourTurnBar looks up a few undocumented macOS functions at run time. They are all in [RemoteToken.swift](../Sources/AXKit/RemoteToken.swift). If Apple removes one, the app still starts and says that it cannot read. Apps in the Mac App Store may not use such functions.

## What is stored

| What | Where | How long |
|---|---|---|
| Messages and answered requests | `~/Library/Application Support/YourTurnBar`, one JSON file per agent or selected Duet channel, readable only by your user account. YourTurnBar marks the folder to be left out of backups. | 30 days, changeable in Settings, and at most 500 messages per agent |
| Digests of recent messages, to tell old from new | In the same files | Until newer ones replace them or you delete the files |
| Settings | macOS user defaults | Until you delete them |

The files are not encrypted by YourTurnBar. Another app that runs under your account may be able to read them. What is too old is removed when YourTurnBar starts and whenever it saves.

A queued message stays in memory until YourTurnBar starts to send it, so quitting YourTurnBar can lose it. From then on it is part of the messages above.

**Clear history** in Settings removes the text of the messages. The digests stay, or the messages that the agent's app still shows would come back as new. The conversations in the agents' apps stay as they are. If a file cannot be read, YourTurnBar keeps the latest such file next to the new one, with `.damaged` in its name, until you clear the history.

Notifications name the agent and the kind of request. They never contain message text.

## What YourTurnBar does without a new click

- It reads the agents' apps regularly.
- It opens hidden details of a request, so that you can see what you would allow.
- It sends a message that **you** put in the queue for Dot, Muse or Gemini, as soon as the agent can take it. If the agent asks something new first, the message waits for you. A queued Duet draft always needs you to choose Send.
- It opens the Dot's panel, wakes Muse or opens Gemini's Agent page for a moment after about 20 idle seconds. Each has its own switch in Settings.
- If Gemini is hidden, shows another page and has no draft in its input, YourTurnBar changes it back to the Agent page. This does not wait for idle seconds and has no switch, but it happens at most every 30 seconds.

It never approves, denies or picks an option by itself. An approval takes your click, or Space on the button you selected. Return never approves. The request is read again right before it is pressed. If it changed, nothing is pressed.

Choosing a Duet channel or clicking Reconnect can open a native Duet window. Reading a channel does not open or navigate a window on its own.

Some functions make an agent's own app use the network, for example **Check for Updates…**. They run only when you choose them.

## The demo

`YourTurnBar --demo` reads no other app and needs no permission. It keeps its invented messages in a temporary folder, which it deletes on a normal quit, and it uses the shortcut ⌃⌥A while it runs.

## Remove YourTurnBar

Quit it, delete the app, delete `~/Library/Application Support/YourTurnBar`, and remove YourTurnBar from the permission list in System Settings › Privacy & Security.
