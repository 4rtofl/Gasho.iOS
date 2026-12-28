<!--
SPDX-FileCopyrightText: 2026 4rtofl

SPDX-License-Identifier: MPL-2.0
-->

<p align="center">
  <a href="https://gasho.app">
    <img src="./assets/readme/logo.svg" width="76" height="76" alt="Gasho ロゴ" />
  </a>
</p>

<h1 align="center">Gasho for iOS</h1>

<p align="center">
  <strong>デスクトップ版と同じ GPUI の画面を Swift のアプリの中で動かす、Gasho の iOS アプリ</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/status-TestFlight%20internal-fe9a00" alt="状態: TestFlight で内部テスト中" />
  <img src="https://img.shields.io/badge/license-MPL--2.0-08C" alt="License: MPL-2.0" />
  <img src="https://img.shields.io/badge/iOS%2026%2B-4493F8" alt="対応 OS: iOS 26 以上" />
  <a href="https://github.com/4rtofl/Gasho.iOS"><img src="https://img.shields.io/github/stars/4rtofl/Gasho.iOS?style=flat&label=%E2%98%85&color=08C" alt="GitHub stars" /></a>
</p>

<p align="center">
  <sub><strong>日本語</strong> · <a href="./README.en.md">English</a></sub>
</p>

<p align="center">
  <a href="https://gasho.app"><strong>公式サイト</strong></a> ·
  <a href="https://gasho.app/download/">デスクトップ版のダウンロード</a> ·
  <a href="https://gasho.app/docs/">ドキュメント</a> ·
  <a href="https://github.com/4rtofl/Gasho.Epic/issues">Issues</a>
</p>

[Gasho](https://gasho.app) は、Claude Code や Codex などの AI コーディングエージェントを並行して動かすオープンソースのアプリです。このリポジトリでは、その iOS アプリを開発しています。

> [!NOTE]
> **現在は内部テストの段階です。** iOS 26 以上の iPhone に向けた **Gasho Canary** を、TestFlight の内部テストで検証しています。一般向けにはまだ配布していません。画面はデスクトップ版の Gasho Canary と同じもので、Gasho サーバーに登録すると、エージェントを操作できます。アプリを閉じているあいだと、裏に回して約 25 秒たった後の通知には、まだ対応していません（[4rtofl/Gasho.Epic#1660](https://github.com/4rtofl/Gasho.Epic/issues/1660)）。

## 仕組み

[GPUI](https://www.gpui.rs/) で作ったデスクトップ版の Gasho Canary（[Gasho.GPUI](https://github.com/4rtofl/Gasho.GPUI)）を WebAssembly（wasm32）向けにビルドし、Swift で作ったアプリの WKWebView の中で描画します。通信や通知など iPhone の機能が必要なときは、`gashoHost` という窓口を通して Swift 側に頼みます。

```mermaid
flowchart LR
  subgraph app["Gasho Canary（iOS アプリ）"]
    subgraph swift["Swift シェル"]
      host["gashoHost の Swift 側<br/>通信・設定・ファイル・通知"]
    end
    subgraph webview["WKWebView"]
      bridge["gashoHost のページ側"]
      gpui["Gasho.GPUI の画面<br/>wasm32"]
    end
  end
  host <--> bridge
  bridge <--> gpui
```

## 主な特徴

- **画面は Rust と GPUI で描く。** デスクトップ版の Gasho Canary と同じ Rust のコードを、1 本のスレッドで動く wasm としてアプリに同梱します。
- **iPhone の機能は Swift が受け持つ。** HTTP と WebSocket の通信、Keychain への設定の保存、ファイルの選択と共有、通知、バッジ、クリップボードを `gashoHost` から使えます。
- **プラグインの画面も表示できる。** プラグインのうち、`gasho-daemon` や Gasho サーバーの側で動く部分の画面を描けます。アプリの側で動く部分には、まだ対応していません。

## 検証していること

TestFlight で iPhone に入れ、主に次の点を見ています。

- 登録・会話・許可の確認への答え・添付・共有が、iPhone で一通りできること
- 日本語入力の変換・確定・削除と、キーボードを出したときの表示
- 文字・絵文字・アイコンの描画と、スクロールの滑らかさ
- 起動から最初の描画までの時間と、しばらく使っても止まらないこと
- 通知と、裏に回したアプリに戻ったときのつなぎ直し

確認の手順は [CONTRIBUTING.md の「iPhone で確かめる」](./CONTRIBUTING.md#iphone-で確かめる) にあります。

## Gasho を使うには

いま Gasho を使う場合は、macOS・Windows・Linux で動く[デスクトップ版](https://gasho.app/download/)を利用してください。インストールせずに操作感を試せる[ブラウザー体験](https://gasho.app/start/)もあります。

## ドキュメント

Gasho 全体の使い方は、公式サイトにまとめています。

- [クイックスタート](https://gasho.app/docs/)：導入から最初の指示を送るまで
- [仕組み・プライバシー](https://gasho.app/how-it-works/)：データの流れとセルフホスト構成
- [よくある質問](https://gasho.app/faq/)

## 開発・コントリビュート

Gasho はポリレポ構成です。Issue の管理と全リポジトリ共通の決まりは [4rtofl/Gasho.Epic](https://github.com/4rtofl/Gasho.Epic) にあります。

- アプリの形とディレクトリ構成：[docs/development.md](./docs/development.md)
- 貢献のルールと手元での確認：[CONTRIBUTING.md](./CONTRIBUTING.md)
- CI と TestFlight への配信：[CONTRIBUTING.md の「CI」](./CONTRIBUTING.md#ci)
- `gashoHost` の設計：[CONTRIBUTING.md の「gashoHost」](./CONTRIBUTING.md#gashohost)

## ライセンス

[Mozilla Public License 2.0 (MPL-2.0)](./LICENSE) で公開しています。ロゴは [Twemoji](https://github.com/twitter/twemoji) の絵文字を改変したもので、[CC BY 4.0](./LICENSES/CC-BY-4.0.txt) に従います。各ライセンスの本文は [`LICENSES/`](./LICENSES/) にあります。
