<!--
SPDX-FileCopyrightText: 2026 4rtofl

SPDX-License-Identifier: MPL-2.0
-->

# Gasho.iOS の開発

[Gasho](https://github.com/4rtofl/Gasho.Epic) の iOS のアプリです。

**今は試作を作っています。** [GPUI](https://www.gpui.rs/) を Web 用（wasm32）に組み、Swift の殻の WKWebView の中で描く形が、Gasho のアプリとして使えるか（日本語の入力・描画・メモリー）を、TestFlight の内部のテストで iPhone に入れて確かめます（[4rtofl/Gasho.Epic#1169](https://github.com/4rtofl/Gasho.Epic/issues/1169)）。Gasho の本当の画面は、その結果を見て決めます。

## 中身

- `web/`：GPUI の画面（Rust、wasm32-unknown-unknown、gpui 0.3.0 と egpui 0.3.5、1 本のスレッド）と、それを起こすページ（`index.html`・`index.js`）。`host.mjs` は、ページが iPhone の機能を使うための `globalThis.gashoHost`
- `plugin/`：プラグインの試しの component（WIT と Rust）。jco で JavaScript に直し、同じ WebView で動かす
- `app/`：Swift の殻（XcodeGen）。WKWebView に、アプリに入れたページを custom scheme `gasho://` で渡し、`gashoHost` の中身（通信・設定・ファイル・通知）を `Sources/Host` に持つ。アプリの名前は Gasho Canary、bundle ID は `org.Artofl.gasho.canary`、iOS 26 以上
- `ci/`：CI の台本。ページを組む、シミュレーターで起動して確かめる、TestFlight に上げる

貢献の決まりと、CI・TestFlight・iPhone で確かめることは [CONTRIBUTING.md](../CONTRIBUTING.md) にあります。
