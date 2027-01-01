<!--
SPDX-FileCopyrightText: 2026 4rtofl

SPDX-License-Identifier: MPL-2.0
-->

# Gasho.iOS の開発

[Gasho](https://github.com/4rtofl/Gasho.Epic) の iOS のアプリです。

iPhone の **Gasho Canary** です。画面は、デスクトップの Gasho Canary（[Gasho.GPUI](https://github.com/4rtofl/Gasho.GPUI)）と同じものです。Gasho.GPUI のアプリを Web 用（wasm32）に組み、Swift のアプリの WKWebView の中で動かします。通信・設定の保存・ファイル・通知は、Swift の側が受け持ちます。

TestFlight の内部のテストだけで配っています（iOS 26 以上）。裏に回って約 25 秒より後と、アプリを閉じているあいだの通知と、プラグインのアプリで動く部分は、まだありません（[4rtofl/Gasho.Epic#1660](https://github.com/4rtofl/Gasho.Epic/issues/1660)）。

## 中身

- `gasho-gpui.commit`：組み込む Gasho.GPUI のコミット
- `web/`：アプリを始めるページ（`index.html`・`index.js`）。`host.mjs` は、アプリが iPhone の機能を使うための `globalThis.gashoHost`（形は [Gasho.GPUI の `docs/web-host.md`](https://github.com/4rtofl/Gasho.GPUI/blob/main/docs/web-host.md)）
- `app/`：Swift のアプリ（XcodeGen）。WKWebView に、アプリに入れたページを custom scheme `gasho://` で渡し、`gashoHost` の中身（通信・設定・ファイル・通知）を `Sources/Host` に持つ。アプリの名前は Gasho Canary、bundle ID は `org.Artofl.gasho.canary`
- `ci/`：CI の台本。ページを組む、Chromium とシミュレーターで確かめる、TestFlight に上げる

貢献の決まりと、CI・組み込む Gasho.GPUI の進め方・TestFlight・iPhone で確かめることは [CONTRIBUTING.md](../CONTRIBUTING.md) にあります。

<!-- 4rtofl/Gasho.iOS#42 の確かめ。マージしない -->
