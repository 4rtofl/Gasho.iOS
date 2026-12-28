<!--
SPDX-FileCopyrightText: 2026 4rtofl

SPDX-License-Identifier: MPL-2.0
-->

<p align="center">
  <a href="https://gasho.app">
    <img src="./assets/readme/logo.svg" width="76" height="76" alt="Gasho logo" />
  </a>
</p>

<h1 align="center">Gasho for iOS</h1>

<p align="center">
  <strong>The Gasho iOS app, running the desktop app's GPUI interface inside a native Swift shell.</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/status-TestFlight%20internal-fe9a00" alt="Status: internal TestFlight testing" />
  <img src="https://img.shields.io/badge/license-MPL--2.0-08C" alt="License: MPL-2.0" />
  <img src="https://img.shields.io/badge/iOS%2026%2B-4493F8" alt="Supported platform: iOS 26+" />
  <a href="https://github.com/4rtofl/Gasho.iOS"><img src="https://img.shields.io/github/stars/4rtofl/Gasho.iOS?style=flat&label=%E2%98%85&color=08C" alt="GitHub stars" /></a>
</p>

<p align="center">
  <sub><a href="./README.md">日本語</a> · <strong>English</strong></sub>
</p>

<p align="center">
  <a href="https://gasho.app"><strong>Website</strong></a> ·
  <a href="https://gasho.app/download/">Download for desktop</a> ·
  <a href="https://gasho.app/docs/">Docs (ja)</a> ·
  <a href="https://github.com/4rtofl/Gasho.Epic/issues">Issues</a>
</p>

[Gasho](https://gasho.app) is an open-source app for running AI coding agents such as Claude Code and Codex in parallel. This repository is where its iOS app is developed.

> [!NOTE]
> **This app is in internal testing.** **Gasho Canary** for iPhone (iOS 26 or later) is in internal TestFlight testing and is not publicly available yet. It has the same interface as Gasho Canary for desktop, and can control agents once registered with your Gasho server. Notifications do not arrive yet while the app is closed, or after it has been in the background for about 25 seconds ([4rtofl/Gasho.Epic#1660](https://github.com/4rtofl/Gasho.Epic/issues/1660), ja).

## How it works

The interface is Gasho Canary for desktop ([Gasho.GPUI](https://github.com/4rtofl/Gasho.GPUI)), built with [GPUI](https://www.gpui.rs/). It is compiled to WebAssembly (wasm32) and drawn in a WKWebView inside a Swift app. When the page needs an iPhone feature such as networking or notifications, it asks the Swift side through a bridge called `gashoHost`.

```mermaid
flowchart LR
  subgraph app["Gasho Canary (iOS app)"]
    subgraph swift["Swift shell"]
      host["gashoHost, Swift side<br/>network, settings, files, notifications"]
    end
    subgraph webview["WKWebView"]
      bridge["gashoHost, page side"]
      gpui["Gasho.GPUI interface<br/>wasm32"]
    end
  end
  host <--> bridge
  bridge <--> gpui
```

## Highlights

- **Interface drawn with Rust and GPUI.** The same Rust code as Gasho Canary for desktop is bundled with the app as single-threaded wasm.
- **iPhone features handled by Swift.** `gashoHost` provides HTTP and WebSocket connections, settings storage in the Keychain, file picking and sharing, notifications, badges, and the clipboard.
- **Plugin views.** The app draws the views of plugin parts that run in `gasho-daemon` or on the Gasho server. Plugin parts that run inside the app are not supported yet.

## What we are testing

We install the app on iPhones through TestFlight and mainly look at:

- Whether registration, conversations, answering permission requests, attachments, and sharing all work on an iPhone
- Japanese input (conversion, confirmation, and deletion) and the layout while the keyboard is open
- Rendering of text, emoji, and icons, and how smoothly the screen scrolls
- The time from launch to the first frame, and whether the app keeps running through longer use
- Notifications, and reconnecting when the app returns from the background

The steps are in ["iPhone で確かめる" in CONTRIBUTING.md](./CONTRIBUTING.md#iphone-で確かめる) (ja).

## Using Gasho today

To use Gasho now, get the [desktop app](https://gasho.app/download/) for macOS, Windows, or Linux. You can also try the workflow without installing anything in the [interactive browser demo](https://gasho.app/start/).

## Documentation

The official website covers how to use Gasho as a whole:

- [Getting Started](https://gasho.app/docs/) (ja): from installation to your first prompt
- [How It Works](https://gasho.app/how-it-works/) (ja): data flow and self-hosted setup
- [FAQ](https://gasho.app/faq/) (ja)

## Development & Contributing

Gasho uses a polyrepo layout; issues and the rules shared by all repositories are managed in [4rtofl/Gasho.Epic](https://github.com/4rtofl/Gasho.Epic). The documents below are in Japanese.

- How the app is put together and directory layout: [docs/development.md](./docs/development.md)
- Contribution rules and local checks: [CONTRIBUTING.md](./CONTRIBUTING.md)
- CI and TestFlight delivery: ["CI" in CONTRIBUTING.md](./CONTRIBUTING.md#ci)
- Design of `gashoHost`: ["gashoHost" in CONTRIBUTING.md](./CONTRIBUTING.md#gashohost)

## License

Licensed under the [Mozilla Public License 2.0 (MPL-2.0)](./LICENSE). The logo is a modified [Twemoji](https://github.com/twitter/twemoji) emoji, licensed under [CC BY 4.0](./LICENSES/CC-BY-4.0.txt). The license texts are in [`LICENSES/`](./LICENSES/).
