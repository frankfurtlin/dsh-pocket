<div align="center">

<img src="app/android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png" width="110" alt="DSH Pocket" />

# DSH Pocket

DeepSeek Harness on your phone: a native Android client that connects to your own host over SSH,
and lets the agent running there operate the device.

[![License](https://img.shields.io/badge/license-AGPL--3.0-blue)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-Android-3ddc84)](https://developer.android.com)
[![Status](https://img.shields.io/badge/status-in%20development-yellow)](#status)

**English** · [简体中文](README.zh-CN.md) · [Build guide](docs/build.md)

</div>

![How the pieces fit together](docs/architecture.svg)

## The problem

DeepSeek Harness runs on a server you control and is normally used from a browser. On a phone that
is workable but not pleasant: the sidebar eats the width, the composer fights the keyboard, and
there is no way for the agent to touch the device it is being used from.

DSH Pocket replaces the browser with a native app, and adds a second connection in the opposite
direction, so the agent can read the screen, tap, type and move files on the phone.

It does not run a model and it stores nothing for you. Every request goes to your own host.

## How it works

The app talks to your host over an SSH tunnel forwarded to `dsh web` — the same session you would
have in a browser, rendered in Flutter. A second, authenticated WebSocket connects to a small Node
service on the same host, which exposes `phone_*` tools to the agent over MCP.

Nothing needs to be public except the host you already run.

The session list is updated in place from host events; pulling the phone's left drawer open only
asks for a throttled refresh (no full re-read within 20 seconds), so newly created conversations
don't wait for another full list read. The new-chat screen's four suggestion cards are built
locally from recent and pinned conversations plus the current workspace (Recap and Fresh ideas
only look at chats updated in the last 2 days); tapping one fills the composer with a session
reference and a prompt, unsent. Opening a conversation automatically pages older history
back to your last user prompt when the first 50-message window cut it off (up to 10 pages); the
view still starts at the latest message, with that history loaded above.

Inside a conversation, swiping in from the right opens that chat's compact info panel: its title
and usage, then six **Current chat** cards — details, artifacts, files, terminal, jobs and skills —
each acting on the same conversation and closing the panel first. There are no 信息/插件 tabs,
workspace/model/host rows, section heading or foot shortcuts.

Automation tasks and plugin management live under **Settings → Capabilities**; **All features**
keeps the do-it-now entries and the host plugin panels. On phones the three-tab bar is the primary
navigation, so the conversation drawer no longer draws its bottom identity bar (host, All features,
Messages, Settings); the persistent sidebar on wide screens keeps it as its only level-1 navigation.

On the Messages tab the daily brief folds itself once every brief item is read, and its search button
sits at the far right of the date-picker row at the same height. Only a brief generated today is shown
as today's brief; before the first daily run at 08:15, if the latest one is still yesterday's, the page
says today's brief isn't ready instead of showing yesterday's items. Entering the tab jumps once to
the first unread message in page order (breaking items and briefing cards in the expanded briefing
first, then the timeline) when it is below the fold; an already-visible first unread is left alone, and
when the loaded first page has no unread yet the page pulls further pages (up to 10) until it finds one.
The China high-level meetings source has the highest weight (1.8): every meeting from the last two
weeks is included and marked important, with a link straight to that meeting's dossier, and each
meeting is pushed only once; GitHub
Trending comes next: every fresh trending repo outside the 15-day dedupe is included and marked
important, while repos already pushed recently are skipped; Product Hunt's source weight is raised
too. Sources cover The Lancet, robotics and embodied AI, Xueqiu, Eastmoney, 10jqka, gold/silver
and industrial metals. Long Xueqiu posts whose RSS titles are full paragraphs get a concise
model-written Simplified Chinese headline instead of a truncated title. The same article or the
same event rewritten or translated across outlets is only pushed once.
Each reader has a **share** button in its top bar; on a linked message it
sits left of **new chat with summary** and **open in browser**. Share copies the first paragraph of the
AI summary, a newline and the original link, then opens the Android system share sheet (QQ, WeChat and
other installed apps appear there); the message rows themselves no longer have a share button.
**New chat with summary** returns to a fresh chat with the title, summary and original link in the
composer, unsent. The Messages and Settings tabs start their content directly
below the status bar,
with no reserved top-bar row; scrolled titles, the top veil and the back key on pushed Settings pages
stay as before.

**Settings → Diagnostics** shows connection, performance and resource ledgers (with sample
intervals, frame counts and image cache size) and exports a redacted bundle. **One-tap diagnosis**
puts the redacted manual snapshot together with this launch's performance and resource ledgers in
a new chat's composer — it is not sent automatically, and the entry is hidden in Web mode.

## Install

Download the APK (self-hosted, served from Tencent COS behind EdgeOne):

```bash
curl -LO https://static.frankfurtlin.top/apps/pocket/apk/dsh-pocket-2.0.7-101-arm64.apk
```

The filename carries the version: the current build is whatever
[Releases](https://github.com/frankfurtlin/dsh-pocket/releases/latest) says, and the same
pointer is in the update manifest the in-app updater reads
(`https://static.frankfurtlin.top/apps/pocket/update.json`).

Android 8.0+ (`minSdk 26`), arm64, package name `top.frankfurtlin.dshpocket`.

DSH Pocket 2.0.0 introduced a fresh app identity: install 2.x alongside any 1.x version, reconfigure
remote hosts and permissions, then uninstall the old app. It does not import the old app's data.

Then open **Settings → Remote hosts → Add SSH host** and fill in address, port and credentials.
Paste the **DSH login token** — the `?token=` value from the `dsh web` launch URL.

Builds run on CNB's cloud runner; this host only signs and publishes. See
[docs/build.md](docs/build.md) for the cloud build flow, versioning, R8 notes and release steps.

## The phone bridge

The bridge is a single Node service. It binds to loopback; only `/bridge/ws` has to be reachable
from the phone, and `/mcp` refuses non-loopback peers. WebSocket upgrades are checked against
`DSH_BRIDGE_PUBLIC_ORIGIN`; when it is unset, a browser request whose `Origin` does not match the
request `Host` is still refused.

```bash
cd packages/bridge-server
npm install
DSH_BRIDGE_PUBLIC_ORIGIN=https://dsh.example.com node src/index.js

curl -s 127.0.0.1:3082/healthz
# {"ok":true,"service":"dsh-pocket-bridge","phones":0,"version":"0.1.0"}
```

With it running, the agent can list and move files, read the clipboard, post notifications, launch
apps, and drive accessibility (`phone_tree`, `phone_tap`, `phone_swipe`, `phone_screenshot`). See
[packages/bridge-server/README.md](packages/bridge-server/README.md).

## What it doesn't do

- It does not host DSH for you. No account, no cloud, no sync between devices.
- It does not start a DSH instance on your host. Attach-only: if `dsh web` is not running, the app
  cannot create it.
- It does not proxy your traffic. The SSH connection runs straight from the phone to your server.
- iOS and HarmonyOS are not shipped. The platform folders exist but are not maintained.
- Accessibility automation relies on Android's accessibility service and has not been verified for
  long-running use.

## Inside the repo

```
app/                     Flutter client and Android host
packages/bridge-server/  MCP + phone WebSocket server
packages/dsh_client/     Pure Dart client for the DSH API
packages/dsh_remote/     Transports
runtime/                 Plugins that run inside the host DSH
tools/  docs/            Verification/release tooling and documentation
```

`app/lib/` holds the UI and Riverpod state; `app/android/` the bridge service and the accessibility
service. `app/assets/skills/` ships skill bundles that get installed into your host's DSH.

## Status

In development, primarily built for personal use. Verified on a real device (1.x line): install
and in-place upgrade, SSH remote host, login token, eleven file-preview formats, pet packs, the
interest digest and the in-app updater. The 2.0.x line is covered by automated tests and the CNB
build; 2.0.7 has not been verified on a physical device yet. Not yet verified: power draw of a
long-lived bridge connection, and long-term stability of the accessibility automation.

## Docs

[docs/build.md](docs/build.md) covers building. [docs/pocket-status.md](docs/pocket-status.md) is
the on-device verification log. [docs/architecture.md](docs/architecture.md) has the data flow,
[docs/pets/README.md](docs/pets/README.md) the pet pack format, and [AGENTS.md](AGENTS.md) the
conventions for working in this repository. The Chinese README,
[README.zh-CN.md](README.zh-CN.md), carries the longer notes.

## Contributing

Issues and pull requests are welcome, though this is a personal project and replies may be slow. Run
`flutter analyze` and the bridge smoke test before opening a PR — see
[CONTRIBUTING.md](CONTRIBUTING.md).

## License

AGPL-3.0. Required copyright, upstream and third-party license notices live in
[NOTICE.md](NOTICE.md) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
Bundled assets — pets, fonts, icons — carry their own licenses and are not covered by this one.
