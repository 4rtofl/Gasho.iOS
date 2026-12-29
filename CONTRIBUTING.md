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
cargo fmt --all --check
python3 -B -I ci/test_check_events.py
node --test ci/workflows.test.mjs
```

Rust（wasm32）と Xcode のビルドと試験（`cargo build`・`cargo clippy`・`cargo test`・`xcodebuild`）は手元で流さず、PR の CI に任せます。落ちたら、次で読んで直します。

```sh
gh pr checks <PR の番号> -R 4rtofl/Gasho.iOS
gh run view <run の ID> -R 4rtofl/Gasho.iOS --log-failed
```

試す前にマージされたくないときは、Draft の PR（`gh pr create --draft`）で CI を回します。sub PR の自動マージは Draft を対象にしませんが、CI の `pull_request` は Draft でも走ります。手元でビルドするのは、利用者が頼んだときと、GitHub Actions が使えないときだけです。

## CI

`.github/workflows/ci.yml` は、PR と main への push のたびに、次の job を流します（[4rtofl/Gasho.iOS#2](https://github.com/4rtofl/Gasho.iOS/issues/2)）。`testflight` だけは、手で流したときに流れます。

| job | どこで | すること |
| --- | --- | --- |
| `fmt` | Linux | `reuse lint` と `cargo fmt --all --check`。`ci/test_check_events.py`（`ci/check-events.py` が、シミュレーターの Metal の不具合とほかの落ち方を見分けるか、設定が残らないときとログに秘密が出たときに落ちるかの試験）。`ci/workflows.test.mjs`：workflow がいつ TestFlight に上げるかの試験 |
| `web` | Linux | `node --test web/host.test.mjs`：`gashoHost` のページの側の試験（下の「[gashoHost](#gashohost)」）。`ci/build-web.sh`：egpui の時計を直した写しを作る（下の「[egpui の時計](#egpui-の時計)」）。プラグインの component（`plugin/`）を wasm32-unknown-unknown に組み、`jco new` で component にし、`jco transpile` で JavaScript に直す。フォントを取る（下の「[フォント](#フォント)」）。GPUI の画面（`web/`）を Trunk で組む。できたページ（`web/dist`）を Artifact `web-dist` に残す。画面の試験（`web/src/lib.rs`・`web/src/scroll_stats.rs`）を `cargo test --locked -p gasho-ios-web --lib` で流す。GPUI の試験用のウィンドウで、次を確かめる：指を横に動かしても画面が動かず、縦に動かすと縦に動く（指を離したあとの慣性まで）。キーボードの分だけ見えている範囲を縮めると、フォーカスのある入力欄がその中に入り、戻すと画面も元の広さに戻る。長い値が右端を越えずに折り返す。ウィンドウの設定が描画を間引かない。スクロールの fps と描画の時間の計算が合っている |
| `ios` | macOS（Xcode 26） | `web-dist` を `app/web` に置き、XcodeGen（`app/project.yml`）で作ったプロジェクトをシミュレーター向けに組む。`ci/sim-test.sh` で、`gashoHost` の Swift の側の試験（`app/Tests`）を流す（下の「[gashoHost](#gashohost)」）。`ci/sim-smoke.sh` でアプリを 2 回起動し（1 回目に保存した設定が、2 回目に残っているかを見る）、ページが wasm を動かし始めた知らせ（`main`）と、GPUI を起こす前に出す知らせ（プラグインの部品を画面のモデルの木に組んだ数と、設定の Keychain の往復）を待って、`ci/check-events.py` で確かめる。続けて、「GPUI が窓を開いて最初の描画を求めた」知らせ（`gpui-frame`）を待ってから画面を撮る。続けて、ページが合成の事件で自分を触り（`-GashoExercise`。hover・Tab での focus の輪・スクロール）、そのあいだに壊れない（wasm の panic などが出ない）ことを確かめ、もう 1 枚撮る。描けたか（画面の大きさで描いた最初の絵・撮った画面が白くない・WebKit の GPU の process が落ちない）も確かめる。結果を job の要約に書く。画像（`simulator.png`・`simulator-exercised.png`）・殻の知らせ（`events.jsonl`）・ログ・クラッシュの報告（`crash-reports/`）・Swift の試験の結果（`tests.log`・`tests.xcresult`）を Artifact `ios-simulator` に残す |
| `testflight` | macOS（Xcode 26） | 手で流したとき（`workflow_dispatch`）だけ。PR と main への push では流れない。下の「[TestFlight](#testflight)」の secret がすべてあるときだけ、署名して TestFlight に上げる。無ければ、上げなかったことを job の要約に書いて通る |

殻（`app/Sources`）は、見本のページから、CI のための 2 種の知らせ（`firstFrame`・`report`。`Adapter.swift`）を受けます。iPhone の機能は、下の `gashoHost` だけを通して使います。受けた知らせと結果は、アプリの `Documents/events.jsonl` に 1 行 1 つの JSON で書きます。CI はシミュレーターでこのファイルを読みます。`report` には、見せる値のほか、白い画面や遅い起動のわけを探す手がかり（`diagnostics`・`timeline`：起動の段ごとの時刻、canvas の大きさ、描いた直後に読み返した画素、WebGPU を使わなかったわけ、console の警告と誤り）も入ります。

### gashoHost

ページ（Gasho.GPUI のアプリ）は、通信・設定の保存・ファイル・通知・バッジを、`globalThis.gashoHost` に頼みます。形は [Gasho.GPUI の `docs/web-host.md`](https://github.com/4rtofl/Gasho.GPUI/blob/main/docs/web-host.md) が正で、変えるときは、Gasho.GPUI と合わせます（[4rtofl/Gasho.iOS#13](https://github.com/4rtofl/Gasho.iOS/issues/13)）。

- ページの側は `web/host.mjs`。ページは、アプリを始める前に `globalThis.gashoHost = await connectHost({ onReady, onFailed })` を実行する。Swift とやり取りする知らせの一覧は、このファイルの先頭にある
- Swift の側は `app/Sources/Host`。`Host.swift` が、メッセージハンドラー `gashoHost` で知らせを受け、`HostHTTP`・`HostSockets`・`HostStore`・`HostFiles`・`HostNotifications` に渡す。受けるのは、`gasho://app` のメインフレームからだけ
- バイナリは base64 の文字列で渡す（WebKit のメッセージは、型付きの配列を渡せない）
- 設定の JSON・`cookie` のヘッダー・応答には、端末のトークンが入る。`EventLog` とログには、種類と結果だけを書き、値・ヘッダー・URL を書かない。CI は、試験と見本のトークンに入れた `gasho-secret` を、`events.jsonl` とシミュレーターのログから探し、あれば落とす（`ci/check-events.py --secrets`）
- 接続の時間の制限：`URLSession` は、接続できたことを知らせない。1 秒（制限が 2 秒より短ければその半分）たっても応答が始まらないときだけ、同じ相手に TCP でもう 1 本つなぎ、制限までにそれもつながらなければ、`http` を reject する（`HostHTTP.swift` の `ConnectWatch`）
- WebSocket：アプリが裏に回ると、1 秒待ってから閉じ、前に戻ったときに `close`（1006）をページに渡す。iOS は、裏のアプリのソケットを知らせずに止めるため
- `navigator.clipboard`：ページの側で差し替え、`UIPasteboard` につなぐ。WebKit のものは、指の操作のすぐあとでないと、読むのも書くのも断られるため（`NotAllowedError`。シミュレーターで測った）
- `document.hasFocus()`：ページの側で差し替え、画面が見えているあいだは `true` を返す。WKWebView は、指で触るまで `false` を返し、GPUI はそれを「使っていないウィンドウ」とみなすため（同じく測った）
- リンク：`window.open` と、`gasho://app` の外へ移る操作は、ページを動かさず、`http`・`https`・`mailto` だけを iPhone の既定のアプリで開く（`PageView.swift`・`PageLinks.swift`）

試験は 2 つに分けています。`web/host.test.mjs` は、WebKit の代わりを置いて、ページの側だけを Node で確かめます（手元でも `node --test web/host.test.mjs` で流せます）。`app/Tests` は、シミュレーターのアプリの中で動く XCTest で、Mac の側で立てた `ci/test-server.mjs` を相手に、通信・設定・ファイルと、WKWebView の中のページから Swift までを確かめます。WebKit がそのままで返す値（上の 2 つ）は、試験のたびに測り、job の要約に出します。通知を押す操作と、写真・ファイル・共有の画面は、実機で見ます（下の「[iPhone で確かめる](#iphone-で確かめる)」）。

### シミュレーターで描けないとき

GitHub の macOS のランナー（準仮想の GPU の VM）では、シミュレーターの Metal を Mac の側で受け持つ SimMetalHost が、WebGL の shader の draw で落ちます。GPUI に関わらず、WebGL2 で三角を 1 つ描くだけのページでも落ち、Xcode 26.2・26.4.1・26.6 のどれでも同じでした（[4rtofl/Gasho.iOS#4](https://github.com/4rtofl/Gasho.iOS/pull/4) の run 50630252357・50632255010）。同じランナーの macOS の Safari でも、WebGL の context を失います（run 50635507754）。そのため、シミュレーターの画面は白いままです。

`ci/check-events.py` は、描けたかの確かめが落ちたとき、`crash-reports/` の報告がこの不具合だけ（`simulator_metal_bug`：SimMetalHost の `MTLReportFailure` の assert と、立ち直ったあとの `MTLSimApplicationContext` の中の null、WebKit の GPU の process の XPC の誤り）なら、job を落とさずに要約に warning を書きます。画面が描けることは、実機で確かめます（下の「[iPhone で確かめる](#iphone-で確かめる)」）。報告が無いのに白いとき、ほかの所で落ちたときは、job を落とします。

シミュレーターの画像やアプリを手元で見るときは、ビルドせずに Artifact を受け取ります。

```sh
gh run download <run の ID> -R 4rtofl/Gasho.iOS -n ios-simulator
```

### egpui の時計

egpui 0.3.5 は `std::time::Instant` を持ち、GPUI の時計（`cx.background_executor().now()`。Web では `web_time::Instant`）と比べるので、wasm32 では組めません。組めても、`std::time::Instant::now()` は wasm では動いたときに panic します。egpui が GPUI の時計にそろえるまでの仮の手として、次のようにしています。

- `ci/patch-egpui.sh` が、crates.io から egpui 0.3.5 の crate を取り（SHA-256 を固定。Cargo.lock の checksum と同じ）、`ci/patch-egpui.py` で `std::time::Instant` だけを `web_time::Instant` に置き換えて、`vendor/egpui`（git に入れない）に置く。`std::time::Instant` が残ると落ちる。`Duration` などはそのまま
- 足す web-time の版は、gpui_scheduler 0.3.0 と同じ 1.1.0。Cargo.lock の web-time が 1 つの版でないと、台本が落ちる（型がまた合わなくなるため）
- `Cargo.toml` の `[patch.crates-io]` が `vendor/egpui` を指し、Cargo.lock もその形で記している。CI は `--locked` で組む。cargo で組む前に `ci/patch-egpui.sh` を流す（`cargo fmt` は要らない）

egpui が GPUI の時計にそろえた版を出したら、次の手順で外します。

1. `Cargo.toml` の `[patch.crates-io]` と `exclude = ["vendor"]`、`ci/patch-egpui.sh`・`ci/patch-egpui.py`、`ci/build-web.sh` の呼び出し、`.gitignore` の `/vendor/`、この節を消す
2. `web/Cargo.toml` の egpui をその版に上げ、`cargo update -p egpui` で Cargo.lock を直す

### フォント

フォントは git に入れず、`ci/fetch-font.sh` が CI で取ります（バージョンごとにリポジトリが重くならないように）。デスクトップ（Gasho.GPUI）と同じ、Gen Interface JP v0.8.0 です。取るものと出どころは次のとおりで、コミットと SHA-256 をスクリプトに固定しています。フォントを変えるときは、スクリプトのコミットと SHA-256 を直し、ここも直します。

- Gen Interface JP の Regular・Medium・SemiBold（`GenInterfaceJP-*.ttf`、1 つ約 6.2 MB）：[4rtofl/Gasho.GPUI](https://github.com/4rtofl/Gasho.GPUI) のコミット `eb28ba8b` の `assets/fonts/`。配布元の [yamatoiizuka/gen-interface-jp](https://github.com/yamatoiizuka/gen-interface-jp) のリリースは 59 MB の zip 1 つなので、要るファイルだけをここから取る
- SIL Open Font License 1.1 の文（`GenInterfaceJP-OFL.txt`）：同じコミットの `assets/licenses/gen-interface-jp-OFL.txt`。フォントと一緒に、アプリのページ（`web/fonts`）に入れる

画面の文字は、egpui の部品も含めて、英字も日本語もこのフォントで出します。3 つのうち 1 つでも読めなければ、画面の「フォントの読み込み」と `report` に誤りを出し、egpui に入っている Geist のままにします。

絵文字は入れません。GPUI の Web 版が、Canvas 2D で WebKit のフォント（Apple Color Emoji）から描きます。

### TestFlight

TestFlight の内部のテストに上げるのは、`testflight` の job です。`ci.yml` を手で流したとき（`workflow_dispatch`）にだけ流れ、指したブランチの試作のビルドを上げます。Gasho.iOS の main に入っただけでは、上げません（[4rtofl/Gasho.iOS#30](https://github.com/4rtofl/Gasho.iOS/issues/30)）。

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

TestFlight の内部のテストで iPhone に入れ、次を見ます。結果は、画面のスクリーンショットを付けて [4rtofl/Gasho.Epic#1572](https://github.com/4rtofl/Gasho.Epic/issues/1572) に書きます。

1. 日本語の変換：入力欄で、ローマ字入力とかな入力の両方で、変換の候補・確定・削除・カーソルの移動ができるか。「送信」で下の一覧に入るか
2. キーボードが出たときに、入力欄が隠れないか（入力欄が画面の下のほうに来るまでスクロールしてから触れる）。出したまま指でスクロールでき、閉じると画面が元の広さに戻るか。隠れるときは、キーボードを出したまま画面の上へスクロールし、「スクロール」の欄の「見えている範囲」を撮る
3. スクロールと慣性。指を縦に動かすと縦に動き、横に動かしても画面が縦に動かないか。滑らかか。数字は下の「[「スクロール」の欄の見方](#スクロールの欄の見方)」で見る
4. 描けているか：画面が白くならず、日本語・絵文字・アイコンが出るか。文字がデスクトップと同じフォントで、日本語の太字（いちばん上の題など）も太いか。長い値（「secure context」など）が右端で切れずに折り返すか。しばらく触っても、画面が消えない（WebKit の GPU の process が落ちない）か。画面の「描画の方式」が WebGPU か WebGL2 か、「WebGPU」の行（使わなかったわけ）、「secure context」と navigator.gpu の有無。シミュレーターでは描けないため（上の「[シミュレーターで描けないとき](#シミュレーターで描けないとき)」）、ここで見ます
5. 通知と Keychain：「通知を出す」で許可を聞かれ、許すとすぐに通知が出るか。「Keychain」に「書いて読み返した」と出るか。写真・ファイル・共有の画面と、通知を押したときの動きは、見本の画面からは呼べないので、[4rtofl/Gasho.Epic#1663](https://github.com/4rtofl/Gasho.Epic/issues/1663) のビルドで見る
6. メモリーと起動の時間：画面の「メモリー」（wasm と、アプリの殻の footprint）と「最初の絵」（アプリの起動から最初の絵までの ms）。WebKit の側のメモリーは、アプリからは読めないので、Mac の Safari の Web インスペクター（設定の「Web インスペクタ」を入れ、Mac につなぐ）か Xcode の Instruments で見る

#### 「スクロール」の欄の見方

画面のいちばん上の「スクロール」の欄は、最後のスクロールの値を出します。設定の「バッテリー」で低電力モードを切り、次のようにします。

1. 画面を強くはじき、指を離したあとの慣性で流れて止まるまで待つ。欄はいちばん上にあるので、下まで行ってから、上へ戻るようにはじくと、そのスクロールの値がそのまま読める
2. 止まってから 1〜2 秒で、値が変わる。スクリーンショットを撮って、4rtofl/Gasho.Epic#1572 に貼る

| 行 | 意味 |
| --- | --- |
| fps | スクロールで画面が動いているあいだに、GPUI が実際に描いたフレームの数（1 秒あたり）。0.25 秒より長く止まると、別のスクロールとして数える |
| いちばん長い間隔 | フレームとフレームのあいだのうち、いちばん長いもの。60 fps なら約 17 ms。指を画面に置いたまま止めたあいだも入るので、はじいて測る |
| 描画の時間 | 1 フレームを描くのに wasm が使った時間（CPU の分だけ。GPU の分は入らない） |
| 低電力モード | 殻が 1 秒ごとに渡す。オンのあいだ、WebKit は描画を約 30 fps に抑える |
| 見えている範囲 | safe area とキーボードを除いた、画面の高さと上下の端 |

上限は約 60 fps です。120Hz（ProMotion）の iPhone でも、WebKit の既定の設定が WKWebView の描画を約 60 fps に抑え、公開の API では外せません。滑らかでないときは、次のように見分けます。

- 描画の時間の平均が 16 ms に近いか、それより長い：wasm の描画が重い
- 描画の時間は短いのに、fps が 60 よりずっと低い：WebKit の上限（低電力モードなど）か、GPU の側
- fps は約 60 で、いちばん長い間隔だけが長い：ときどき引っかかっている。描画の時間の最大も長ければ wasm、短ければ WebKit か GPU の側

## 著作権とライセンスの表示

全てのファイルに、[REUSE](https://reuse.software/) の形で著作権とライセンスを書きます。CI の `fmt` が `reuse lint` で確かめ、表示の無いファイルがあると落ちます。

- ファイルを足したら、先頭に表示を入れます: `pipx run reuse==6.3.0 annotate --copyright 4rtofl --year <今年> --license MPL-2.0 <ファイル>`
- コメントを書けないファイル（JSON・lock ファイルなど）は、`REUSE.toml` に書きます
- 第三者が作ったものを入れるときは、元の著作者とライセンスで書き、そのライセンスの本文を `LICENSES/` に置きます（`pipx run reuse==6.3.0 download <SPDX の ID>`）
