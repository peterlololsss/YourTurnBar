# Changelog

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/). Before 1.0, a minor version may change behavior.

## [Unreleased]

First public version.

### Added

- One panel for ChatGPT Dot, Meta Muse, Google Gemini's Agent and Claude Duet: who is waiting, for what, and since when.
- Read, reply, choose and approve in the panel for Dot, Muse and Gemini. See [docs/COVERAGE.md](docs/COVERAGE.md) for what was tested.
- Claude Duet's menu, including "Needs you", and conversations for one selected channel. Includes reading, sending, and suggested replies.
- Show recognized Duet permission requests with an action to review and decide in Claude Duet.
- Message queue for agents that are busy or idle.
- Optional notifications without message text, and optional dictation on this Mac.
- Demo mode with scripted agents: `YourTurnBar --demo`.

### Fixed

- Show Duet messages in the native window's screen order and keep references under a collapsible details section.
- Treat Duet's weekly usage notice as a reference so it does not raise an incomplete-message warning.

### Known limits

- No download yet: build it from source.
- Tested on macOS 27.3 only.
