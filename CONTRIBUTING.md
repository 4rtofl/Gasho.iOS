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

`testflight` の job は、PR では流れないので、必須のチェックではありません。Gasho Triage の App と、bot の workflow が使う secret の `TRIAGE_APP_PRIVATE_KEY` は、Gasho.iOS に入っています（2026-12-21）。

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
node --test ci/workflows.test.mjs
node --test ci/light.test.mjs
```

Gasho.GPUI のアプリ（wasm32）と Xcode のビルドと試験（`ci/build-web.sh`・`xcodebuild`）は手元で流さず、PR の CI に任せます。落ちたら、次で読んで直します。

```sh
gh pr checks <PR の番号> -R 4rtofl/Gasho.iOS
gh run view <run の ID> -R 4rtofl/Gasho.iOS --log-failed
```

試す前にマージされたくないときは、Draft の PR（`gh pr create --draft`）で CI を回します。sub PR の自動マージは Draft を対象にしませんが、CI の `pull_request` は Draft でも走ります。手元でビルドするのは、利用者が頼んだときと、GitHub Actions が使えないときだけです。

## CI

`.github/workflows/ci.yml` は、PR と main への push のたびに、次の job を流します（[4rtofl/Gasho.iOS#2](https://github.com/4rtofl/Gasho.iOS/issues/2)・[4rtofl/Gasho.iOS#14](https://github.com/4rtofl/Gasho.iOS/issues/14)）。Draft を外したときにも流れます。`testflight` だけは、手で流したときに流れます。製品コードに触れない PR では、`web` と `ios` の重い手順を省きます（下の「[重い手順を省く PR](#重い手順を省く-pr)」）。

| job | どこで | すること |
| --- | --- | --- |
| `fmt` | Linux | `reuse lint`。`ci/test_check_events.py`（`ci/check-events.py` が、シミュレーターの Metal の不具合とほかの落ち方を見分けるか、wasm が動き始めないときとログに秘密が出たとき、`Documents` に記録のほかのものがあるときに落ちるかの試験）。`ci/gpui-on-main.sh`：固定した Gasho.GPUI のコミットが、Gasho.GPUI の main にあるか（下の「[組み込む Gasho.GPUI](#組み込む-gashogpui)」）。`ci/workflows.test.mjs`：workflow がいつ TestFlight に上げるかと、何を省くかの試験。`ci/light.test.mjs`：重い手順を省く PR の判定の試験。`ci/redact-copy.sh`：伏せ字の例の写しが、Gasho.Daemon のものと同じか（下の「[実行ログ](#実行ログ)」） |
| `web` | Linux | `node --test web/host.test.mjs`：`gashoHost` のページの側の試験（下の「[gashoHost](#gashohost)」）。固定したコミットの Gasho.GPUI を取り（`ci/fetch-gpui.sh`）、アプリを wasm32 に組み、ページとライセンスの文を合わせて `web/dist` にする（`ci/build-web.sh`）。`web/dist` を Artifact `web-dist` に残す。できたページを Chromium（402×874）で開き、登録の画面・セッションの一覧・止まったときの画面を確かめる（`ci/check-page.mjs`）。画像を Artifact `web-shots` に残す |
| `ios` | macOS（Xcode 26、Intel） | `web-dist` を `app/web` に置き、XcodeGen（`app/project.yml`）で作ったプロジェクトをシミュレーター向けに組む。`ci/sim-test.sh` で、`app/Tests` の試験（`gashoHost` の Swift の側と、アプリに入っているページとライセンスの文）を流す。`ci/sim-smoke.sh` でアプリを起動し、ページが wasm を動かし始め、試験が Keychain に残した設定を読めたことを、`ci/check-events.py` で確かめる。最初の画面を描いたか・止まらなかったかも見るが、シミュレーターの Metal の不具合のときは warning にする（下の「[シミュレーターで描けないとき](#シミュレーターで描けないとき)」）。結果を job の要約に書く。画像（`simulator.png`）・アプリの記録（`events.jsonl`）・実行ログ（`run-log/`）・ログ・クラッシュの報告（`crash-reports/`）・Swift の試験の結果（`tests.log`・`tests.xcresult`）を Artifact `ios-simulator` に残す |
| `testflight` | macOS（Xcode 26、Intel） | 手で流したとき（`workflow_dispatch`）だけ。PR と main への push では流れない。`web` と `ios` が通ってから流れる（`ios` は飛ばせる）。下の「[TestFlight](#testflight)」の secret がすべてあるときだけ、署名して TestFlight に上げる。無ければ、上げなかったことを job の要約に書いて通る |

Swift の側（`app/Sources`）は、したことと結果を、アプリの `Documents/events.jsonl` に 1 行 1 つの JSON で書きます（`EventLog.swift`）。`at` は、アプリの起動からの ms です。起動の速さは、`host-running`（wasm が動き始めた）と `host-ready`（最初の画面を描いた）の `at` で比べます。端末のトークン・Cookie・設定の中身・会話の文は書きません。

### 重い手順を省く PR

main への PR で、変えたファイルがすべて次の一覧に入るときは、アプリのビルドと試験を省きます（[4rtofl/Gasho.Epic#2221](https://github.com/4rtofl/Gasho.Epic/issues/2221)）。1 つでも外れるときは、すべて流します。名前を変えたファイルは、前と後の両方の名前を見ます。

- 根の `*.md`、`docs/`、`assets/readme/`（README のロゴ）
- `LICENSE`、`LICENSES/`、`REUSE.toml`
- `.github/ISSUE_TEMPLATE/`、`.github/chusai.json`、`.github/workflows/chusai.yml`、`.github/workflows/sub-pr-auto-merge.yml`

| job | 省いたとき |
| --- | --- |
| `fmt` | 何も省かない |
| `web` | `web/host.test.mjs` だけを流す。Gasho.GPUI のビルドと Chromium の確かめを省き、Artifact `web-dist`・`web-shots` は残さない |
| `ios` | 手順をすべて省き、Mac を使わずに `ubuntu-latest` で終える。Artifact `ios-simulator` は残さない |

- 必須のチェックの名前は変わらず、どれも成功で付きます。省いたわけと変えたファイルは、`web` の job の要約に出ます
- 判定は `web` の手順 `light` で、main の側にある `ci/light.mjs` を使います。そのため、`ci/light.mjs` を書き換えた PR は、書き換える前の一覧で判定されます。判定が落ちたとき、変えたファイルを決められないときは、すべて流します
- main への push、手で流したとき（TestFlight に上げるときも）、main のほかのブランチへの PR では、何も省きません
- 一覧（`ci/light.mjs` の `LISTED`）に足すのは、省く手順と、その手順が動かすもの（`ci/`・`app/`・`web/`）のどれからも読まれていないと確かめたものだけにします。`ci/` と `ci.yml` は足しません。一覧にあるファイルを読むビルドや試験を足すときは、そのファイルを一覧から外します
- `web` と `ios` に手順を足すときは、`if` に `light != 'true'` を付けます（`ci/workflows.test.mjs` が確かめる）

### 組み込む Gasho.GPUI

アプリの画面は、Gasho.GPUI のアプリ（Gasho Canary）を wasm32 に組んだものです。組み込むコミットを `gasho-gpui.commit` に 40 桁のハッシュで固定し、CI がそのコミットを取って、Gasho.GPUI の台本（`scripts/web.ts`）で組みます。crate のバージョンは、Gasho.GPUI の `Cargo.lock` のままで、デスクトップと同じです。submodule にしないのは、Gasho.Epic の submodule の中に、また submodule ができるためです。

- main に入れるコミットは、Gasho.GPUI の main にあるものだけにします。`fmt` の `ci/gpui-on-main.sh` が確かめ、無ければ落とします。Draft の PR と `workflow_dispatch` では、warning だけにします（Gasho.GPUI の作業の途中のものを、先に試すため）
- 進めるときは、次のようにします。Gasho.GPUI の main を自動では追いかけません

  ```sh
  git ls-remote https://github.com/4rtofl/Gasho.GPUI refs/heads/main | cut -f1 > gasho-gpui.commit
  ```

- 組んだもの（`target/gasho-gpui-web`）は、CI のキャッシュに残します。同じコミットと同じ台本なら、組み直しません
- 組んだページは、ビルドせずに Artifact で受け取れます。`ci/fetch-gpui.sh` で Gasho.GPUI を取っておくと、手元の Chromium でも `ci/check-page.mjs` を流せます（先頭のコメントを見る）

  ```sh
  gh run download <run の ID> -R 4rtofl/Gasho.iOS -n web-dist -D web/dist
  ```

ページ（`web/index.html`・`web/index.js`）は、`gashoHost` を置いてアプリを始めるだけです。始められなかったときと、アプリが `failed` を呼んだときは、アプリの画面の代わりに、理由と「読み込み直す」のボタンを出します。WebKit のプロセスが落ちたときは、`PageView.swift` がページを読み込み直します。

### ライセンスの文

`ci/licenses.mjs` が、組んだコミットから、アプリに入るほかの人の著作物のライセンスの文を集めます。アプリの中の `web/licenses` に入ります。

- `gen-interface-jp-OFL.txt` など、フォントの名前のもの：フォントとアイコン（Gasho.GPUI の `assets/licenses`）
- `gasho-gpui.txt`：Gasho.GPUI のソースに取り込んだもの（アイコン・部品など）。ファイルごとの REUSE の表示から作る
- `rust-crates.txt`：wasm に入る Rust の crate（Gasho.GPUI 自身の crate を除く）。crate の中のファイルから作る

### gashoHost

ページ（Gasho.GPUI のアプリ）は、通信・設定の保存・ファイル・通知・バッジ・実行ログの保存を、`globalThis.gashoHost` に頼みます。形は [Gasho.GPUI の `docs/web-host.md`](https://github.com/4rtofl/Gasho.GPUI/blob/main/docs/web-host.md) が正で、変えるときは、Gasho.GPUI と合わせます（[4rtofl/Gasho.iOS#13](https://github.com/4rtofl/Gasho.iOS/issues/13)）。

- ページの側は `web/host.mjs`。ページ（`web/index.js`）は、アプリを始める前に `connectHost()` を待って `globalThis.gashoHost` に置く。Swift とやり取りする知らせの一覧は、このファイルの先頭にある
- Swift の側は `app/Sources/Host`。`Host.swift` が、メッセージハンドラー `gashoHost` で知らせを受け、`HostHTTP`・`HostSockets`・`HostStore`・`HostFiles`・`HostNotifications` に渡す。受けるのは、`gasho://app` のメインフレームからだけ
- バイナリは base64 の文字列で渡す（WebKit のメッセージは、型付きの配列を渡せない）
- 設定の JSON・`cookie` のヘッダー・応答には、端末のトークンが入る。`EventLog` とログには、種類と結果だけを書き、値・ヘッダー・URL を書かない。アプリが止まったわけ（`host-failed`）だけは文から取るが、残すのは、panic したソースの場所（`place`）と、ふつうの英単語と小さい数（`reason`）だけにする。引用された中身・URL・トークンらしい語・日本語は落とす（`app/Sources/Host/StopReason.swift`）。CI は、試験のトークンに入れた `gasho-secret` を、`events.jsonl` と実行ログとシミュレーターのログから探し、あれば落とす（`ci/check-events.py --secrets`）
- 接続の時間の制限：`URLSession` は、接続できたことを知らせない。1 秒（制限が 2 秒より短ければその半分）たっても応答が始まらないときだけ、同じ相手に TCP でもう 1 本つなぎ、制限までにそれもつながらなければ、`http` を reject する（`HostHTTP.swift` の `ConnectWatch`）
- WebSocket：アプリが裏に回っても 25 秒は開いたままにして、届いた文をページに渡す。25 秒たつか、iOS が期限を先に知らせると閉じ、前に戻ったときに `close`（1006）をページに渡す。iOS が裏のアプリに許す時間は約 30 秒で、そのあとはソケットを知らせずに止めるため。閉じる前に戻れば、同じ接続を使い続ける（`HostSockets.swift`）
- 裏のページ：WebKit は、見えなくなったページのプロセスを止める。返事を待っている `callAsyncJavaScript` があるあいだは止めないので、WebSocket を開いておくあいだだけ、待つだけの Promise を 1 つ呼んでおく（`Host.swift` の `keepRunning`）
- 通知の許可：利用者が「この端末に通知する」をオンにしたときと、オンのままアプリを開いたときに、アプリが `allowNotifications()` を呼び、まだ聞いていなければ iPhone の許可を聞く。許可の前に渡されたバッジの数は iPhone に出ないので、許されたら出し直す。まだ渡されていなければ、いまのバッジのままにする
- 裏にいるあいだの記録（`events.jsonl`）：接続を閉じたときに `host-sockets-suspended`（開いていた数 `sockets`、裏で届いた文の数 `texts`、裏に回ってからの `backgroundMs`、iOS の期限が先に来たか `expired`）、通知を頼まれたときに `host-notify`（出せたか `posted`、裏なら `backgroundMs`）を書く
- `navigator.clipboard`：ページの側で差し替え、`UIPasteboard` につなぐ。WebKit のものは、指の操作のすぐあとでないと、読むのも書くのも断られるため（`NotAllowedError`。シミュレーターで測った）
- `document.hasFocus()`：ページの側で差し替え、画面が見えているあいだは `true` を返す。WKWebView は、指で触るまで `false` を返し、GPUI はそれを「使っていないウィンドウ」とみなすため（同じく測った）
- リンク：`window.open` と、`gasho://app` の外へ移る操作は、ページを動かさず、`http`・`https`・`mailto` だけを iPhone の既定のアプリで開く（`PageView.swift`・`PageLinks.swift`）

試験は 2 つに分けています。`web/host.test.mjs` は、WebKit の代わりを置いて、ページの側だけを Node で確かめます（手元でも `node --test web/host.test.mjs` で流せます）。`app/Tests` は、シミュレーターのアプリの中で動く XCTest で、Mac の側で立てた `ci/test-server.mjs` を相手に、通信・設定・ファイルと、WKWebView の中のページから Swift までを確かめます。WebKit がそのままで返す値（上の 2 つ）は、試験のたびに測り、job の要約に出します。通知の許可を聞く画面・通知を押す操作と、写真・ファイル・共有の画面は、実機で見ます（下の「[iPhone で確かめる](#iphone-で確かめる)」）。

### 実行ログ

アプリに起きたことを、起動をまたいで残します（[4rtofl/Gasho.iOS#46](https://github.com/4rtofl/Gasho.iOS/issues/46)）。`events.jsonl`（起動のたびに空から書き直す、CI が読む記録）とは別のものです。

- 書くもの：アプリが `gashoHost.log({ level, from, text })` で渡す行（起動・gasho-hub から切れた理由・panic・依存の crate の警告）と、Swift の側の行（`from` が `shell`。起動と版、アプリが止まったこと、WebKit のプロセスが落ちたこと、ページや設定を読めなかったこと）。`debug` の行は書かない
- アプリが起動したときに gasho-hub に届かないあいだは、アプリが行を渡さないので、理由は残らない。残るのは、1 度つながったあとに切れた理由と、そのあとつなぎ直せない理由。起動したときから届かない理由は、`gasho-gpui.commit` を 4rtofl/Gasho.GPUI#1258 の入ったコミットに進めたときから残る
- 場所：アプリのコンテナーの `Library/Application Support/logs/`。「ファイル」アプリには出ず、バックアップにも入らない。`Documents` には書かない
- 形：1 行 1 つの JSON（`at`・`level`・`from`・`text`）。時刻と日付は UTC。ファイルは `<YYYYMMDD>-<連番>.jsonl` で、日付が替わるか 10 MiB に達すると次に移り、前のものを `.jsonl.gz` に圧縮する。30 日を過ぎたものと、合計が 50 MiB を超えた分の古いものを消す。書けないあいだは行を捨てて数え、30 秒ごとに開き直す。形と決まりは、Gasho.Daemon の crate `gasho-log` と同じ（`app/Sources/RunLog.swift`）
- 伏せ字：書く前に、設定の中のトークンと、URL のクエリ・`Authorization`・`Cookie`・トークンの形の語を `…` にする（`app/Sources/Redactor.swift`）。会話の文は伏せられないので、ログに渡さない
- 伏せ字の例（`app/Tests/Resources/redact.json`）は、Gasho.Daemon の `log/testdata/redact.json` の写しで、写した元のコミットを `redact.rev` に書く。手で直さず、決まりを変えるときは Gasho.Daemon から始めて、次で写す

  ```sh
  ci/redact-copy.sh --update <Gasho.Daemon のコミット>
  ```

本物のアプリ（wasm）の起動・切れた理由・panic の行がファイルに入ることは、`app/Tests/AppLogTests.swift` が確かめます。シミュレーターでは描けないので、ページの WebGL の描画を、試験が先に空にします。panic は、WebGL のプログラムを作れないようにして起こします。

取り出すには、Mac の Xcode の「Devices and Simulators」で Gasho Canary のコンテナーをダウンロードします（TestFlight のビルドからは取り出せません）。アプリの中で見る画面は、[4rtofl/Gasho.Epic#2233](https://github.com/4rtofl/Gasho.Epic/issues/2233) で作ります。

### シミュレーターで描けないとき

GitHub の macOS のランナー（準仮想の GPU の VM）では、シミュレーターの Metal を Mac の側で受け持つ SimMetalHost が、WebGL の shader の draw で落ちます。GPUI に関わらず、WebGL2 で三角を 1 つ描くだけのページでも落ち、Xcode 26.2・26.4.1・26.6 のどれでも同じでした（[4rtofl/Gasho.iOS#4](https://github.com/4rtofl/Gasho.iOS/pull/4) の run 50630252357・50632255010）。同じランナーの macOS の Safari でも、WebGL の context を失います（run 50635507754）。そのため、シミュレーターでは、アプリの画面は描けません。

いま使っている Intel の Mac では、落ちる所が違います。SimMetalHost は落ちず、WebKit の GPU の process が、シミュレーターの Metal のドライバー（`MTLSimDriver` の `MTLSimIndirectArgumentBufferLayout`）の中の null で落ちます。これも GPUI に関わらず、三角を描くだけのページでも同じ所で落ち、塗りつぶすだけのページでは落ちません（run 51656689568）。

`ci/check-events.py` は、最初の画面を描いた知らせが無いか、アプリが止まったとき、`crash-reports/` の報告がこの不具合だけ（`simulator_metal_bug`：SimMetalHost の `MTLReportFailure` の assert と、立ち直ったあとの `MTLSimApplicationContext` の中の null、WebKit の GPU の process の XPC の誤り。Intel の Mac では、上の null）なら、job を落とさずに要約に warning を書きます。画面が描けることは、`web` の job の Chromium と、実機で確かめます（下の「[iPhone で確かめる](#iphone-で確かめる)」）。報告が無いのに描けないとき、ほかの所で落ちたときは、job を落とします。Intel の Mac では、落ちた process の番号をログから取り、そのすべてに、この null を示す報告があるときだけ warning にします。

次の報告は、判定の妨げにしません。これだけでは warning にもなりません（[4rtofl/Gasho.iOS#47](https://github.com/4rtofl/Gasho.iOS/issues/47)）。

- Mac の Spotlight などが、Metal の読み込みの assert で落ちた報告
- シミュレーターに初めから入っているアプリ（カレンダーなど）が、起動の時間切れ（watchdog、`0x8BADF00D` の `process-launch` と `scene-create`）で iOS に止められた報告。遅いランナーで起きます。ほかの理由で落ちた報告と、Gasho Canary と WebKit の process の報告は、時間切れでも許しません

Intel の Mac では、はじめのクラッシュの報告が書かれるまでに 6〜17 分かかり、そのあとは 10 秒〜3 分ほどで書かれます。はじめの報告を待つあいだに起きたクラッシュは、10 分待っても報告が書かれないことがありました（run 53118334058 の 3 回目）。そのため、次のようにします。

- `ci/sim-test.sh` は、試験の前にアプリを 1 度開いて落とし、はじめの報告を試験のあいだに書かせます。試験が終わっても書かれていなければ、手順が始まってから 22 分まで待ちます
- `ci/sim-smoke.sh` は、起動の確かめのクラッシュの報告を、手順が始まってから 17 分まで待ちます。それでもそろわなければ、job を落とします

WebKit は、GPU の process の返事を 15 秒だけ待ち、過ぎると、ページから WebGL を取り上げます（`WebProcess::gpuProcessTimeoutDuration`）。遅いランナーでは、はじめのシェーダーのコンパイルに 5〜15 秒以上かかるので、アプリが `Unable to create program object` で止まる回がありました。そのため、シミュレーター向けのビルドだけ、WebKit の内部の設定（`ChildProcessDebuggabilityEnabled`）でこの制限を外します（`app/Sources/SimulatorWebKit.swift`）。iPhone 向けのビルドには、このコードは入りません。GPU の process が落ちた記録の無いまま、アプリが止まったときは、わけによらず job を落とします。わけは、job の要約と `events.jsonl` の `host-failed` に出ます。

シミュレーターの画像やアプリを手元で見るときは、ビルドせずに Artifact を受け取ります。

```sh
gh run download <run の ID> -R 4rtofl/Gasho.iOS -n ios-simulator
```

### 前の試作

GPUI の見本の画面と、プラグインの部品（component）を同じ WebView で動かす試し（`plugin/`。WIT・Rust・jco）は、[4rtofl/Gasho.iOS#14](https://github.com/4rtofl/Gasho.iOS/issues/14) で外しました。最後にあったコミットは `8ceb560` です（`git show 8ceb560:plugin/src/lib.rs`）。

### TestFlight

TestFlight の内部のテストに上げるのは、`testflight` の job です。`ci.yml` を手で流したとき（`workflow_dispatch`）にだけ流れ、`web` と `ios` が通ると、指したブランチのビルドを上げます。Gasho.iOS の main に入っただけでは、上げません（[4rtofl/Gasho.iOS#30](https://github.com/4rtofl/Gasho.iOS/issues/30)）。

```sh
gh workflow run ci.yml -R 4rtofl/Gasho.iOS --ref <ブランチ>
```

グループ「Canary」は自動配信なので、新しいビルドはテスターに届きます。job が上げるのは、下の表の secret がすべてあるときだけです。Apple の側の準備と secret を置くのは、人が行います。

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

上げ方（`ci/testflight.sh`）：p12 を、その run だけの keychain に入れます。`ci/asc-profile.py` が、API キーで App Store の provisioning profile を作り直します（profile の secret は置きません）。archive は、Apple Distribution とその profile で手動で署名します（自動の署名は Apple Development の identity を探し、CI にはそれが無いため）。最後に、同じ API キーで書き出して上げます。ビルドの番号は、run の番号と試行の回数から決めます。

#### main に入る前のものを、iPhone で試すとき

ブランチを指して手で流すと、そのブランチのビルドが上がります。`skip_ios=true` を付けると、`ios` の job（Swift の試験と、シミュレーターでの起動）を飛ばし、`web` が通ったら上げます。付けなければ、`ios` も通ってから上げます。

```sh
gh workflow run ci.yml -R 4rtofl/Gasho.iOS --ref <ブランチ> -f skip_ios=true
```

飛ばすのは、直してすぐ iPhone で見たいときだけにします。飛ばした分は、PR の `ios` の job で確かめます。

必須のチェックは、どの run のものかに関わらず、コミットに付いた job の名前で決まり、飛ばした job も通った扱いになります。手で流した run の結果で PR がマージできるようにならないよう、PR より確かめることの少ない job は、別の名前にしています（手で流したときの `fmt` は `fmt (by hand)`。飛ばした `ios` は、GitHub が名前の式を計算しないので、`ci.yml` の `inputs.skip_ios && …` の式がそのまま名前になる）。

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

secret を置き直したら、main で 1 回流して、上がることを確かめます。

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
