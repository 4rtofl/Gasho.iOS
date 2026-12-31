<!--
SPDX-FileCopyrightText: 2026 4rtofl

SPDX-License-Identifier: MPL-2.0
-->

# Gasho.iOS への貢献

貢献の決まり（Issue の立て方、ブランチ、PR、レビューとマージ、リリース）は、Gasho のすべてのリポジトリで共通で、[Gasho.Epic の CONTRIBUTING.md](https://github.com/4rtofl/Gasho.Epic/blob/main/CONTRIBUTING.md) にあります。ここには、このリポジトリだけのことを書きます。

## 必須のチェック

main のルールセットは、PR に次のチェックを求めます。すべて通らないと、マージできません。

- `fmt`・`web`・`ios`（CI の job。出どころは GitHub Actions。`.github/workflows/ci.yml`。することは下の「[CI](#ci)」）
- `epic-approved`（出どころは Gasho Triage の App。承認の要る Epic の sub PR を、その Epic の PR が承認されるまで main に入れない。[4rtofl/Gasho.Epic#894](https://github.com/4rtofl/Gasho.Epic/issues/894)）
  - 承認の要る Epic（Epic の bot が、その Epic の PR に承認を求めるもの）の sub PR では、Epic の PR が承認されるまで pending のままです。承認されると、Epic の bot が success にします
  - ほかの PR（承認の要らない Epic の sub PR、sub PR でない PR）には、Gasho.Epic の sub PR の bot（Gasho Triage の App。`.github/workflows/sub-pr-auto-merge.yml`）が、すぐ success を付けます
  - fork からの PR には付きません。fork からの PR は受け付けません（[Gasho.Epic の CONTRIBUTING.md](https://github.com/4rtofl/Gasho.Epic/blob/main/CONTRIBUTING.md)）
  - 判定と付け方は、[Gasho.Epic の README の「sub PR の自動マージ」](https://github.com/4rtofl/Gasho.Epic/blob/main/README.md#承認の要る-epic-の-sub-prepic-approved)にあります

`testflight` の job は、PR では流れないので、必須のチェックではありません。`release.yml`（下の「[リリースの追いかけ](#リリースの追いかけ)」）も、必須のチェックではありません。Gasho Triage の App と、bot の workflow が使う secret の `TRIAGE_APP_PRIVATE_KEY` は、Gasho.iOS に入っています（2026-12-21）。

必須のチェックや、下の「手元で確かめる」のコマンドを変えたときは、このファイルを同じ PR で直します。[Gasho.Epic の CONTRIBUTING.md](https://github.com/4rtofl/Gasho.Epic/blob/main/CONTRIBUTING.md) の必須のチェックの表も、同じ親の Issue の中で直します（[この決まりを変えるとき](https://github.com/4rtofl/Gasho.Epic/blob/main/CONTRIBUTING.md#この決まりを変えるとき)）。

### 組織の管理者が行うこと

残っているのは、次の 1 つです（[4rtofl/Gasho.Epic#1169](https://github.com/4rtofl/Gasho.Epic/issues/1169)）。

- GitHub App の Gasho Epic の Repository access に、Gasho.iOS を足す。まだ入っていません。Repository access を変えられるのは、組織 4rtofl のオーナーだけです

## 手元で確かめる

PR を出す前に、手元で流すのは次の軽い確かめだけです（[Gasho.Epic の CONTRIBUTING.md の「ビルドと試験」](https://github.com/4rtofl/Gasho.Epic/blob/main/CONTRIBUTING.md#ビルドと試験)）。

```sh
pipx run reuse==6.3.0 lint
python3 -B -I ci/test_check_events.py
node --test web/host.test.mjs
node --test ci/release-plan.test.mjs ci/workflows.test.mjs
```

Gasho.GPUI のアプリ（wasm32）と Xcode のビルドと試験（`ci/build-web.sh`・`xcodebuild`）は手元で流さず、PR の CI に任せます。落ちたら、次で読んで直します。

```sh
gh pr checks <PR の番号> -R 4rtofl/Gasho.iOS
gh run view <run の ID> -R 4rtofl/Gasho.iOS --log-failed
```

試す前にマージされたくないときは、Draft の PR（`gh pr create --draft`）で CI を回します。sub PR の自動マージは Draft を対象にしませんが、CI の `pull_request` は Draft でも走ります。手元でビルドするのは、利用者が頼んだときと、GitHub Actions が使えないときだけです。

## CI

`.github/workflows/ci.yml` は、PR と main への push のたびに、次の job を流します（[4rtofl/Gasho.iOS#2](https://github.com/4rtofl/Gasho.iOS/issues/2)・[4rtofl/Gasho.iOS#14](https://github.com/4rtofl/Gasho.iOS/issues/14)）。`testflight` だけは、手で流したときと、`release.yml` から呼ばれたときに流れます。

| job | どこで | すること |
| --- | --- | --- |
| `fmt` | Linux | `reuse lint`。`ci/test_check_events.py`（`ci/check-events.py` が、シミュレーターの Metal の不具合とほかの落ち方を見分けるか、wasm が動き始めないときとログに秘密が出たとき、`Documents` に記録のほかのものがあるときに落ちるかの試験）。`ci/release-plan.test.mjs`・`ci/workflows.test.mjs`：`release.yml` の決め方と、workflow がいつ TestFlight に上げるかの試験（下の「[リリースの追いかけ](#リリースの追いかけ)」） |
| `web` | Linux | `node --test web/host.test.mjs`：`gashoHost` のページの側の試験（下の「[gashoHost](#gashohost)」）。`gasho-gpui.commit` に記録した Gasho.GPUI を取り（`ci/fetch-gpui.sh`。下の「[組み込む Gasho.GPUI](#組み込む-gashogpui)」）、アプリを wasm32 に組み、ページとライセンスの文を合わせて `web/dist` にする（`ci/build-web.sh`）。`web/dist` を Artifact `web-dist` に残す。できたページを Chromium（402×874）で開き、登録の画面・セッションの一覧・止まったときの画面を確かめる（`ci/check-page.mjs`）。画像を Artifact `web-shots` に残す |
| `ios` | macOS（Xcode 26、Intel） | `web-dist` を `app/web` に置き、XcodeGen（`app/project.yml`）で作ったプロジェクトをシミュレーター向けに組む。`ci/sim-test.sh` で、`app/Tests` の試験（`gashoHost` の Swift の側と、アプリに入っているページとライセンスの文）を流す。`ci/sim-smoke.sh` でアプリを起動し、ページが wasm を動かし始め、試験が Keychain に残した設定を読めたことを、`ci/check-events.py` で確かめる。最初の画面を描いたか・止まらなかったかも見るが、シミュレーターの Metal の不具合のときは warning にする（下の「[シミュレーターで描けないとき](#シミュレーターで描けないとき)」）。結果を job の要約に書く。画像（`simulator.png`）・アプリの記録（`events.jsonl`）・ログ・クラッシュの報告（`crash-reports/`）・Swift の試験の結果（`tests.log`・`tests.xcresult`）を Artifact `ios-simulator` に残す |
| `testflight` | macOS（Xcode 26、Intel） | 手で流したとき（`workflow_dispatch`）と、`release.yml` から呼ばれたときだけ。PR と main への push では流れない。`web` と `ios` が通ってから流れる（手で流すときだけ、`ios` を飛ばせる）。下の「[TestFlight](#testflight)」の secret がすべてあるときだけ、署名して TestFlight に上げる。無ければ、手で流したときは、上げなかったことを job の要約に書いて通り、`release.yml` のときは落ちる |

Swift の側（`app/Sources`）は、したことと結果を、アプリの `Documents/events.jsonl` に 1 行 1 つの JSON で書きます（`EventLog.swift`）。`at` は、アプリの起動からの ms です。起動の速さは、`host-running`（wasm が動き始めた）と `host-ready`（最初の画面を描いた）の `at` で比べます。端末のトークン・Cookie・設定の中身・会話の文は書きません。

### 組み込む Gasho.GPUI

アプリの画面は、Gasho.GPUI のアプリ（Gasho Canary）を wasm32 に組んだものです。組み込むのは、Gasho.GPUI の Gasho Canary のリリース（`gpui-v<x.y.z>` のタグ）です。CI が `ci/fetch-gpui.sh` で指定のコミットを取って、Gasho.GPUI の台本（`scripts/web.ts`）で組みます。crate のバージョンは、Gasho.GPUI の `Cargo.lock` のままで、デスクトップと同じです。submodule にしないのは、Gasho.Epic の submodule の中に、また submodule ができるためです。

- PR と main への push の CI は `gasho-gpui.commit` のコミットを使います。`sync-gpui.yml` は毎日 9:17 と 21:17（日本時間）に公開済みの最新の Canary と比べ、差があれば `sync/gpui-canary` から main への PR を作成または更新します。Actions から main を指定して手動でも実行できます。PR の作成には Gasho Triage の Contents と Pull requests の書き込み権限を使います。何を組んだかは、`web` の job の要約に出ます
- 手で流すときは、タグ（`gpui-v1.142.1`）か、コミット（40 桁のハッシュ。Gasho.GPUI の作業の途中のものを試すとき）を指定できます（下の「[main に入る前のものを、iPhone で試すとき](#main-に入る前のものをiphone-で試すとき)」）
- アプリのバージョン（`CFBundleShortVersionString`）は、組み込んだタグのバージョンです。コミットを指定したときは、いちばん新しいタグのバージョンにします。Gasho.GPUI のソースのバージョンは、リリースのときだけ書き込まれる（タグのコミットのソースは古いまま）ので、`ci/fetch-gpui.sh` が、Gasho.GPUI の `scripts/release.ts apply` で同じバージョンを書き込んでから組みます
- 組んだもの（`target/gasho-gpui-web`）は、CI のキャッシュに残します。同じコミット・同じバージョン・同じ台本なら、組み直しません
- 組んだページは、ビルドせずに Artifact で受け取れます。`ci/fetch-gpui.sh` で Gasho.GPUI を取っておくと、手元の Chromium でも `ci/check-page.mjs` を流せます（先頭のコメントを見る）

  ```sh
  gh run download <run の ID> -R 4rtofl/Gasho.iOS -n web-dist -D web/dist
  ```

ページ（`web/index.html`・`web/index.js`）は、`gashoHost` を置いてアプリを始めるだけです。始められなかったときと、アプリが `failed` を呼んだときは、アプリの画面の代わりに、理由と「読み込み直す」のボタンを出します。WebKit のプロセスが落ちたときは、`PageView.swift` がページを読み込み直します。

### ライセンスの文

`ci/licenses.mjs` が、組んだコミットから、アプリに入るほかの人の著作物のライセンスの文を集めます。アプリの中の `web/licenses` に入ります。

- `gen-interface-jp-OFL.txt` など、フォントの名前のもの：フォントとアイコン（Gasho.GPUI の `assets/licenses`）
- `gasho-gpui.txt`：Gasho.GPUI のソースに取り込んだもの（アイコン・部品など）。ファイルごとの REUSE の表示から作る
- `rust-crates.txt`：wasm に入る Rust の crate。crate の中のファイルから作る

### gashoHost

ページ（Gasho.GPUI のアプリ）は、通信・設定の保存・ファイル・通知・バッジを、`globalThis.gashoHost` に頼みます。形は [Gasho.GPUI の `docs/web-host.md`](https://github.com/4rtofl/Gasho.GPUI/blob/main/docs/web-host.md) が正で、変えるときは、Gasho.GPUI と合わせます（[4rtofl/Gasho.iOS#13](https://github.com/4rtofl/Gasho.iOS/issues/13)）。

- ページの側は `web/host.mjs`。ページ（`web/index.js`）は、アプリを始める前に `connectHost()` を待って `globalThis.gashoHost` に置く。Swift とやり取りする知らせの一覧は、このファイルの先頭にある
- Swift の側は `app/Sources/Host`。`Host.swift` が、メッセージハンドラー `gashoHost` で知らせを受け、`HostHTTP`・`HostSockets`・`HostStore`・`HostFiles`・`HostNotifications` に渡す。受けるのは、`gasho://app` のメインフレームからだけ
- バイナリは base64 の文字列で渡す（WebKit のメッセージは、型付きの配列を渡せない）
- 設定の JSON・`cookie` のヘッダー・応答には、端末のトークンが入る。`EventLog` とログには、種類と結果だけを書き、値・ヘッダー・URL を書かない。CI は、試験のトークンに入れた `gasho-secret` を、`events.jsonl` とシミュレーターのログから探し、あれば落とす（`ci/check-events.py --secrets`）
- 接続の時間の制限：`URLSession` は、接続できたことを知らせない。1 秒（制限が 2 秒より短ければその半分）たっても応答が始まらないときだけ、同じ相手に TCP でもう 1 本つなぎ、制限までにそれもつながらなければ、`http` を reject する（`HostHTTP.swift` の `ConnectWatch`）
- WebSocket：アプリが裏に回っても 25 秒は開いたままにして、届いた文をページに渡す。25 秒たつか、iOS が期限を先に知らせると閉じ、前に戻ったときに `close`（1006）をページに渡す。iOS が裏のアプリに許す時間は約 30 秒で、そのあとはソケットを知らせずに止めるため。閉じる前に戻れば、同じ接続を使い続ける（`HostSockets.swift`）
- 裏のページ：WebKit は、見えなくなったページのプロセスを止める。返事を待っている `callAsyncJavaScript` があるあいだは止めないので、WebSocket を開いておくあいだだけ、待つだけの Promise を 1 つ呼んでおく（`Host.swift` の `keepRunning`）
- 通知の許可：利用者が「この端末に通知する」をオンにしたときと、オンのままアプリを開いたときに、アプリが `allowNotifications()` を呼び、まだ聞いていなければ iPhone の許可を聞く。許可の前に渡されたバッジの数は iPhone に出ないので、許されたら出し直す。まだ渡されていなければ、いまのバッジのままにする
- 裏にいるあいだの記録（`events.jsonl`）：接続を閉じたときに `host-sockets-suspended`（開いていた数 `sockets`、裏で届いた文の数 `texts`、裏に回ってからの `backgroundMs`、iOS の期限が先に来たか `expired`）、通知を頼まれたときに `host-notify`（出せたか `posted`、裏なら `backgroundMs`）を書く
- `navigator.clipboard`：ページの側で差し替え、`UIPasteboard` につなぐ。WebKit のものは、指の操作のすぐあとでないと、読むのも書くのも断られるため（`NotAllowedError`。シミュレーターで測った）
- `document.hasFocus()`：ページの側で差し替え、画面が見えているあいだは `true` を返す。WKWebView は、指で触るまで `false` を返し、GPUI はそれを「使っていないウィンドウ」とみなすため（同じく測った）
- リンク：`window.open` と、`gasho://app` の外へ移る操作は、ページを動かさず、`http`・`https`・`mailto` だけを iPhone の既定のアプリで開く（`PageView.swift`・`PageLinks.swift`）

試験は 2 つに分けています。`web/host.test.mjs` は、WebKit の代わりを置いて、ページの側だけを Node で確かめます（手元でも `node --test web/host.test.mjs` で流せます）。`app/Tests` は、シミュレーターのアプリの中で動く XCTest で、Mac の側で立てた `ci/test-server.mjs` を相手に、通信・設定・ファイルと、WKWebView の中のページから Swift までを確かめます。WebKit がそのままで返す値（上の 2 つ）は、試験のたびに測り、job の要約に出します。通知の許可を聞く画面・通知を押す操作と、写真・ファイル・共有の画面は、実機で見ます（下の「[iPhone で確かめる](#iphone-で確かめる)」）。

### シミュレーターで描けないとき

GitHub の macOS のランナー（準仮想の GPU の VM）では、シミュレーターの Metal を Mac の側で受け持つ SimMetalHost が、WebGL の shader の draw で落ちます。GPUI に関わらず、WebGL2 で三角を 1 つ描くだけのページでも落ち、Xcode 26.2・26.4.1・26.6 のどれでも同じでした（[4rtofl/Gasho.iOS#4](https://github.com/4rtofl/Gasho.iOS/pull/4) の run 50630252357・50632255010）。同じランナーの macOS の Safari でも、WebGL の context を失います（run 50635507754）。そのため、シミュレーターでは、アプリの画面は描けません。

いま使っている Intel の Mac では、落ちる所が違います。SimMetalHost は落ちず、WebKit の GPU の process が、シミュレーターの Metal のドライバー（`MTLSimDriver` の `MTLSimIndirectArgumentBufferLayout`）の中の null で落ちます。これも GPUI に関わらず、三角を描くだけのページでも同じ所で落ち、塗りつぶすだけのページでは落ちません（run 51656689568）。

`ci/check-events.py` は、最初の画面を描いた知らせが無いか、アプリが止まったとき、`crash-reports/` の報告がこの不具合だけ（`simulator_metal_bug`：SimMetalHost の `MTLReportFailure` の assert と、立ち直ったあとの `MTLSimApplicationContext` の中の null、WebKit の GPU の process の XPC の誤り。Intel の Mac では、上の null）なら、job を落とさずに要約に warning を書きます。画面が描けることは、`web` の job の Chromium と、実機で確かめます（下の「[iPhone で確かめる](#iphone-で確かめる)」）。報告が無いのに描けないとき、ほかの所で落ちたときは、job を落とします。Intel の Mac では、落ちた process の番号をログから取り、そのすべてに、この null を示す報告があるときだけ warning にします。

Intel の Mac では、はじめのクラッシュの報告が書かれるまでに 6〜10 分かかり、2 つめからは 10 秒ほどで書かれます。そのため `ci/sim-test.sh` は、試験の前にアプリを 1 度開いて落とし、はじめの報告を試験のあいだに書かせます。

シミュレーターの画像やアプリを手元で見るときは、ビルドせずに Artifact を受け取ります。

```sh
gh run download <run の ID> -R 4rtofl/Gasho.iOS -n ios-simulator
```

### 前の試作

GPUI の見本の画面と、プラグインの部品（component）を同じ WebView で動かす試し（`plugin/`。WIT・Rust・jco）は、[4rtofl/Gasho.iOS#14](https://github.com/4rtofl/Gasho.iOS/issues/14) で外しました。最後にあったコミットは `8ceb560` です（`git show 8ceb560:plugin/src/lib.rs`）。

### TestFlight

TestFlight の内部のテストに上げるのは、`testflight` の job です。Gasho.GPUI のリリースを追いかける `release.yml`（下の「[リリースの追いかけ](#リリースの追いかけ)」）と、ブランチを手で上げるとき（下の「[main に入る前のものを、iPhone で試すとき](#main-に入る前のものをiphone-で試すとき)」）に流れます。Gasho.iOS の main に入っただけでは、上げません（[4rtofl/Gasho.iOS#30](https://github.com/4rtofl/Gasho.iOS/issues/30)）。グループ「Canary」は自動配信なので、新しいビルドはテスターに届きます。job が上げるのは、下の表の secret がすべてあるときだけです。Apple の側の準備と secret を置くのは、人が行います。

準備は、次のすべてが済んでいます（2026-12-23）。最初のアップロードは、[ビルド 194](https://github.com/4rtofl/Gasho.Epic/issues/1457#issuecomment-7982861227) です。bundle ID は、どこでも大文字の A を含めて `org.Artofl.gasho.canary` と書きます（`ci/asc-profile.py` は、大文字と小文字を区別して探します）。

- Certificates, Identifiers & Profiles の App ID：`org.Artofl.gasho.canary`（Description は Gasho Canary）
- App Store Connect の App：名前 Gasho Canary、SKU `gasho-canary`、言語は日本語
- TestFlight の内部のテストのグループ「Canary」（自動配信は有効）と、テスター 1 人
- App Store Connect API のチームキー（役割は App Manager）。`ci/asc-profile.py` が provisioning profile を作るのも、ビルドを上げるのも、この役割で足ります。キーを作る画面で選ぶのは役割だけで、「証明書、ID、プロファイル」へのアクセスを付ける欄はありません
- Apple Distribution の証明書と、秘密鍵ごと書き出した p12
- 次の secret

| secret | 中身 |
| --- | --- |
| `APPLE_TEAM_ID` | Apple Developer の Team ID。組織の secret（Developer ID の署名と同じもの）から渡る。ほかの 5 つは、Gasho.iOS の Actions の secret に置いてある |
| `APPLE_ASC_KEY` | API キーの `.p8` の中身（`-----BEGIN PRIVATE KEY-----` から） |
| `APPLE_ASC_KEY_ID` | API キーの Key ID |
| `APPLE_ASC_ISSUER_ID` | API キーの Issuer ID |
| `APPLE_DISTRIBUTION_P12` | Apple Distribution の p12 を base64 にしたもの |
| `APPLE_DISTRIBUTION_PASSWORD` | その p12 のパスワード |

上げ方（`ci/testflight.sh`）：p12 を、その run だけの keychain に入れます。`ci/asc-profile.py` が、API キーで App Store の provisioning profile を作り直します（profile の secret は置きません）。archive は、Apple Distribution とその profile で手動で署名します（自動の署名は Apple Development の identity を探し、CI にはそれが無いため）。最後に、同じ API キーで書き出して上げます。

バージョンとビルド番号（[4rtofl/Gasho.iOS#26](https://github.com/4rtofl/Gasho.iOS/issues/26)）：

- バージョン（`CFBundleShortVersionString`）は、組み込んだ Gasho.GPUI のバージョンです（`gpui-v1.142.1` なら 1.142.1）。`app/project.yml` の 0.1.0 は、シミュレーター向けだけのものです
- ビルド番号（`CFBundleVersion`）は、上げるときの時刻（UTC）の分までを並べた 12 桁です（2026-12-29 15:30 なら `202612291530`）。`release.yml` でも手で流したときでも、あとに上げたものほど大きくなります。時計が前に上げたときより前を指していても、`release.yml` は、前のビルド番号より 1 大きい番号にします（`ci/release-plan.mjs` の `buildNumber`）
- 2026-12-28 までのビルドは、バージョン 0.1.0 で、ビルド番号は run の番号と試行の回数から決めていました（最後は 671）

#### リリースの追いかけ

Gasho.GPUI の Gasho Canary のリリース（`gpui-v*` のタグ）が出ると、人が何もしなくても、同じ中身のアプリが TestFlight に上がります（[4rtofl/Gasho.Epic#1950](https://github.com/4rtofl/Gasho.Epic/issues/1950)）。CI 用の同期 PR のマージは待ちません。

`.github/workflows/release.yml` が行います。Gasho.Epic のリリースの Worker（`infra/release-trigger`）が、ほかのリポジトリの `release.yml` と同じく 15 分ごとに `workflow_dispatch` で起動します。同時に走るのは 1 つだけです。

1. `plan`：上げるかどうかと、何から組むかを決める。GitHub に聞くのは `ci/release-inputs.sh` で、決めるのは、計算だけの `ci/release-plan.mjs`（試験は `ci/release-plan.test.mjs`）
   - Gasho.GPUI の側：公開されているいちばん新しい `gpui-v*` のリリース。途中のバージョンは飛ばす
   - Gasho.iOS の側：Gasho.Epic の main の submodule が指すコミット（gitlink）。ほかのリポジトリのリリースと同じです（[4rtofl/Gasho.Epic#232](https://github.com/4rtofl/Gasho.Epic/issues/232)）。Gasho.iOS の main に入った PR は、gitlink を進める Gasho.Epic の PR が入ってから、TestFlight に出ます
   - 前に上げたときの印：Gasho.iOS のタグ `ios-v<バージョン>-<ビルド番号>`（`ios-v1.142.1-202612291530` など）。ビルド番号のいちばん大きいものが、前に上げたもの
   - Gasho.GPUI のバージョンが前より新しいか、同じバージョンで gitlink が前に上げたコミットより先に進んでいれば、上げる。どちらも同じなら、何もせずに成功で終わる。gitlink が `release.yml` の入る前のコミットのあいだも、何もしない
2. 上げると決めたら、`ci.yml` の `web`・`ios`・`testflight` を、そのタグとコミットで流す。PR と同じ確かめが落ちたら、上げずに、実行は失敗で終わる。iPhone には前のビルドが残る
3. `tag`：上げたあと、組んだ Gasho.iOS のコミットにタグ `ios-v<バージョン>-<ビルド番号>` を打つ（タグだけを push する）。タグの名前から Gasho.GPUI のタグ（`gpui-v<バージョン>`）が、タグの指すコミットから Gasho.iOS のコミットが分かる。タグの文にも、両方を書く

落ちた実行（次の 2 つは、親のセッションの判断で入れたものです。[4rtofl/Gasho.Epic#1954](https://github.com/4rtofl/Gasho.Epic/issues/1954)）：

- `plan` のあとの job の名前は、`release gpui-v1.142.1 @ abc1234`（Gasho.GPUI のタグと、Gasho.iOS のコミットの頭 7 桁）で始まります（`ci.yml` の job は `release gpui-v1.142.1 @ abc1234 / web` など）。Gasho.Epic の見張りが、落ちた実行の組を、この名前で見分けます。実行の題（`run-name`）には入れられません（組が決まるのは `plan` のあとのため）
- 同じ組（同じタグと同じコミット）が 3 回落ちたら、4 回目からは、何も組まずに成功で終わります。Mac のランナーを 15 分ごとに取り続けないためです。新しいリリースが出るか、gitlink が進むと、また組みます。直してすぐ試すときは、手で流します

  ```sh
  gh workflow run release.yml -R 4rtofl/Gasho.iOS -f retry=true
  ```

`release.yml` を手で流すと（`retry` を付けなくても）、Worker の起動と同じことをします。`release.yml` や決め方の台本を変える PR では、`plan` だけが試しに流れます（何も組まず、何も上げません）。`workflow_dispatch` の workflow は、main に入るまで起動できないためです。

#### main に入る前のものを、iPhone で試すとき

`ci.yml` を、ブランチを指して手で流すと、そのブランチのビルドが上がります。組み込む Gasho.GPUI は、`gpui` で指定できます。タグ（`gpui-v1.142.1`）か、コミット（40 桁のハッシュ）です。指定しなければ、いちばん新しい `gpui-v*` のタグです。`skip_ios=true` を付けると、`ios` の job（Swift の試験と、シミュレーターでの起動）を飛ばし、`web` が通ったら上げます。付けなければ、`ios` も通ってから上げます。

```sh
gh workflow run ci.yml -R 4rtofl/Gasho.iOS --ref <ブランチ> -f gpui=<タグかコミット> -f skip_ios=true
```

手で上げたビルドには、タグを打ちません。バージョンは、組み込んだタグのもの（コミットを指定したときは、いちばん新しいタグのもの）なので、TestFlight では、`release.yml` が上げた同じバージョンのビルドより新しいビルドになります。次に `release.yml` が上げるまで、iPhone にはこのビルドが残ります。

飛ばすのは、直してすぐ iPhone で見たいときだけにします。飛ばした分は、PR の `ios` の job で確かめます。

必須のチェックは、どの run のものかに関わらず、コミットに付いた job の名前で決まり、飛ばした job も通った扱いになります。手で流した run の結果で PR がマージできるようにならないよう、PR と違うものを確かめる job は、別の名前にしています（`gpui` を指定したときの `web` と `ios` は `web (by hand)`・`ios (by hand)`。飛ばした `ios` は、GitHub が名前の式を計算しないので、`ci.yml` の式がそのまま名前になる）。`release.yml` から呼ばれた job は、名前の頭に `release gpui-v… @ … / ` が付きます。

#### 使う Mac

`ios` と `testflight` は、Intel の Mac（`macos-26-intel`）で流します。arm64 の Mac（`macos-26`）は、待ちが長く、15 分待っても割り当てられずに job が落ちることがあるためです（2026-12-24 の run 51474431821・51646191928）。Xcode の既定は、どちらも 26.6 です。

App Store Connect は、2027 年 4 月から、iOS 27 の SDK（Xcode 27 以降）で組んだアプリだけを受け付けます。Xcode 27 の入ったランナーは arm64 にしか無いので、それまでに、2 つとも arm64 の Mac に戻します。

#### p12 を作り直すとき

証明書を作り直したときなどは、次のように p12 を作り、secret を置き直します（Linux か、Windows の Git Bash）。`distribution.key` は証明書の秘密鍵、`distribution.pem` は証明書（PEM）です。

```sh
P12_PASS=$(openssl rand -hex 16 | tr -d '\r\n'); export P12_PASS
openssl pkcs12 -export -inkey distribution.key -in distribution.pem -out distribution.p12 \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -passout env:P12_PASS
openssl pkcs12 -in distribution.p12 -noout -passin env:P12_PASS && echo "p12 OK"
gh secret set APPLE_DISTRIBUTION_P12 -R 4rtofl/Gasho.iOS --body "$(base64 -w0 distribution.p12)"
gh secret set APPLE_DISTRIBUTION_PASSWORD -R 4rtofl/Gasho.iOS --body "$P12_PASS"
unset P12_PASS
```

- パスワードは、手で打たず、上のようにコマンドで作ります（半角の英数字だけになります）。手で打ったパスワードで作った p12 は、CI の Mac の `security import` に `The user name or passphrase you entered is not correct.` と断られ、上の手順で作り直すと通りました。前のパスワードのどこが読めなかったのかは、確かめていません
- 暗号は、Mac の `security import` が読める古い形（`PBE-SHA1-3DES` と `sha1`）を指定します
- `APPLE_DISTRIBUTION_P12` と `APPLE_DISTRIBUTION_PASSWORD` は、いつも一緒に置き直します

#### API キーを置き直すとき

`APPLE_ASC_KEY`・`APPLE_ASC_KEY_ID`・`APPLE_ASC_ISSUER_ID` の 3 つを、同じキーのものにそろえます。役割は App Manager にします。

```sh
gh secret set APPLE_ASC_KEY -R 4rtofl/Gasho.iOS < AuthKey_XXXXXXXXXX.p8
```

secret を置き直したら、main で 1 回流して、上がることを確かめます（TestFlight に、main のビルドが上がります）。

```sh
gh workflow run ci.yml -R 4rtofl/Gasho.iOS --ref main
```

#### API キーが断られたとき

App Store Connect API がキーを断ると（HTTP 401 か 403）、`asc-profile.py` が「The App Store Connect API refused the key」と書いて落ちます。App Manager のキーで通っていたので、役割ではなく、次を順に見ます。

1. ログのその文のあとに出る、Apple が返した誤りの文（`Apple's answer:` から）
2. キーが App Store Connect の Users and Access の Integrations で有効（Active）か（取り消したキーは使えない）
3. `APPLE_ASC_KEY`・`APPLE_ASC_KEY_ID`・`APPLE_ASC_ISSUER_ID` が、同じキーのものか

### iPhone で確かめる

シミュレーターでは描けず、Chromium では iPhone の機能を使えないので、次は TestFlight の内部のテストで iPhone に入れて見ます。結果は、画面のスクリーンショットを付けて [4rtofl/Gasho.Epic#1663](https://github.com/4rtofl/Gasho.Epic/issues/1663) に書きます。

1. 登録：はじめて開くと登録の画面が出て、Gasho サーバーの URL と登録コードで登録できるか。アプリを終わらせて開き直すと、そのままつながるか
2. 会話：セッションの一覧と会話が出て、指で滑らかにスクロールできるか。文字がデスクトップと同じフォントで、日本語・絵文字・アイコンが出るか
3. 入力：ローマ字入力とかな入力の両方で、変換の候補・確定・削除・カーソルの移動ができるか。キーボードが出ても入力欄が隠れず、閉じると元の広さに戻るか。長い文の貼り付けができるか
4. 答え：許可の確認と質問に答えられるか
5. 添付と共有：写真とファイルを添えて送れるか。選ぶ画面を下へのスワイプで閉じたあとも、また添付できるか。会話のファイルを、ほかのアプリに共有できるか。リンクが iPhone のブラウザーで開くか
6. 通知：設定の「この端末に通知する」をオンにすると、許可を聞かれるか。すでにオンなら、アプリを開いたときに聞かれるか（アプリを消して入れ直すと、設定は残り、許可は消える）。会話で短い指示を送ってすぐホーム画面に戻り、応答が約 25 秒のうちに終わると、通知が出るか。押すと、その会話が開くか。アイコンのバッジの数が合うか。それより長く裏にいるあいだの通知は、まだ無い（APNs は後の親で作る）。出ないときは、アプリを開き直す前に `events.jsonl` を取り出し、`host-sockets-suspended` の `texts`（0 なら文が届いていない）と、`host-notify`（無ければアプリが頼んでいない、`posted` が `false` なら出せなかった）を見る
7. 裏からの復帰：裏に回して 10 秒ほどで戻ると、つなぎ直さずに続くか。1 分ほど待って戻ると、つなぎ直して、そのあいだの会話が出るか
8. 起動：開いてから最初の画面までが、試作（ビルド 251 で 556 ms）と比べて遅くないか（下の「[起動の記録を取り出す](#起動の記録を取り出す)」）。白い画面がはさまらないか。しばらく使っても、止まったり、読み込み直しになったりしないか

滑らかさの上限は約 60 fps です。120Hz（ProMotion）の iPhone でも、WebKit の既定の設定が WKWebView の描画を約 60 fps に抑え、公開の API では外せません。低電力モードがオンのあいだは、約 30 fps です。

#### 起動の記録を取り出す

起動の時間などの記録（`events.jsonl`）は、iPhone の「ファイル」アプリに出ます。アプリを開くたびに空から書き直すので、見たい起動のあと、アプリを開き直す前に取り出します。

- Gasho から送る：入力欄の添付で「ファイル」を選び、「この iPhone 内」の「Gasho Canary」にある `events.jsonl` を選んで送る
- ほかへ移す：「ファイル」アプリで同じファイルを開き、共有する

起動の時間は、`"event":"host-ready"` の行の `at`（アプリの起動から最初の画面までの ms）です。トークン・Cookie・設定の中身・会話の文は入りません。フォルダーの中身はすべて「ファイル」アプリに出るので、`Documents` には、ほかのものを書きません（CI の `ci/check-events.py --documents` が確かめる）。

画面がおかしいときは、Mac の Safari の Web インスペクターで、ページの console とメモリーを見られます（iPhone の設定の Safari の詳細で「Web インスペクタ」を入れ、Mac につなぐ）。

### 審査に出す前に外すもの

TestFlight の内部のテストのあいだだけ、次を入れています。App Store の審査に出す前に外します。

- `app/project.yml` の `UIFileSharingEnabled` と `LSSupportsOpeningDocumentsInPlace`：`Documents/events.jsonl` を「ファイル」アプリから取り出すため。外すときは、`app/Tests/BundledPageTests.swift` の `testTheFilesAppShowsTheEventLog` と、上の「[起動の記録を取り出す](#起動の記録を取り出す)」も消す
- `app/Sources/PageView.swift` の `isInspectable = true`：Mac の Safari の Web インスペクターで、ページを調べるため

## 著作権とライセンスの表示

全てのファイルに、[REUSE](https://reuse.software/) の形で著作権とライセンスを書きます。CI の `fmt` が `reuse lint` で確かめ、表示の無いファイルがあると落ちます。

- ファイルを足したら、先頭に表示を入れます: `pipx run reuse==6.3.0 annotate --copyright 4rtofl --year <今年> --license MPL-2.0 <ファイル>`
- コメントを書けないファイル（JSON・lock ファイルなど）は、`REUSE.toml` に書きます
- 第三者が作ったものを入れるときは、元の著作者とライセンスで書き、そのライセンスの本文を `LICENSES/` に置きます（`pipx run reuse==6.3.0 download <SPDX の ID>`）
