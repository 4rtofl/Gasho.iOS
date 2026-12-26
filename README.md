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
  <strong>GPUI の画面を Swift のアプリの中で動かす、Gasho の iOS アプリ</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/status-TestFlight%20prototype-fe9a00" alt="状態: TestFlight で検証中の試作" />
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
> **現在は試作段階です。** iOS 26 以上の iPhone に向けた **Gasho Canary** を、TestFlight の内部テストで検証しています。一般向けにはまだ配布していません。表示されるのは動作を確かめるための見本の画面で、エージェントの操作はまだできません。

## 仕組み

デスクトップ版と同じ UI フレームワークの [GPUI](https://www.gpui.rs/) を WebAssembly（wasm32）向けにビルドし、Swift で作ったアプリの WKWebView の中で描画します。通信や通知など iPhone の機能が必要なときは、`gashoHost` という窓口を通して Swift 側に頼みます。

```mermaid
flowchart LR
  subgraph app["Gasho Canary（iOS アプリ）"]
    subgraph swift["Swift シェル"]
      host["gashoHost の Swift 側<br/>通信・設定・ファイル・通知"]
    end
    subgraph webview["WKWebView"]
      bridge["gashoHost のページ側"]
      gpui["GPUI の画面<br/>wasm32"]
      plugin["WASM プラグイン<br/>試作"]
    end
  end
  host <--> bridge
  bridge <--> gpui
  gpui <--> plugin
```

## 主な特徴

- **画面は Rust と GPUI で描く。** 画面のコードは Rust で書き、1 本のスレッドで動く wasm としてアプリに同梱します。
- **iPhone の機能は Swift が受け持つ。** HTTP と WebSocket の通信、Keychain への設定の保存、ファイルの選択と共有、通知、バッジ、クリップボードを `gashoHost` から使えます。
- **プラグインも同じ WebView で動く。** WIT と Rust で作った試作の WASM コンポーネントを JavaScript に変換し、画面の部品を描けるか確かめています。

## 検証していること

TestFlight で iPhone に入れ、主に次の点を見ています。

- 日本語入力の変換・確定・削除と、キーボードを出したときの表示
- 文字・絵文字・アイコンの描画と、スクロールの滑らかさ
- メモリーの使用量と、起動から最初の描画までの時間
- 通知と、Keychain への保存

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

- 試作の目的とディレクトリ構成：[docs/development.md](./docs/development.md)
- 貢献のルールと手元での確認：[CONTRIBUTING.md](./CONTRIBUTING.md)
- CI と TestFlight への配信：[CONTRIBUTING.md の「CI」](./CONTRIBUTING.md#ci)
- `gashoHost` の設計：[CONTRIBUTING.md の「gashoHost」](./CONTRIBUTING.md#gashohost)

## ライセンス

[Mozilla Public License 2.0 (MPL-2.0)](./LICENSE) で公開しています。ロゴは [Twemoji](https://github.com/twitter/twemoji) の絵文字を改変したもので、[CC BY 4.0](./LICENSES/CC-BY-4.0.txt) に従います。各ライセンスの本文は [`LICENSES/`](./LICENSES/) にあります。
