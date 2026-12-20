<!--
SPDX-FileCopyrightText: 2026 4rtofl

SPDX-License-Identifier: MPL-2.0
-->

# Gasho.iOS への貢献

貢献の決まり（Issue の立て方、ブランチ、PR、レビューとマージ、リリース）は、Gasho のすべてのリポジトリで共通で、[Gasho.Epic の CONTRIBUTING.md](https://github.com/4rtofl/Gasho.Epic/blob/main/CONTRIBUTING.md) にあります。ここには、このリポジトリだけのことを書きます。

## 必須のチェック

main のルールセットは、PR に次のチェックを求めます。すべて通らないと、マージできません。

- `epic-approved`（承認の要る Epic の sub PR を、その Epic の PR が承認されるまで main に入れない。[4rtofl/Gasho.Epic#894](https://github.com/4rtofl/Gasho.Epic/issues/894)）
  - 承認の要る Epic（Epic の bot が、その Epic の PR に承認を求めるもの）の sub PR では、Epic の PR が承認されるまで pending のままです。承認されると、Epic の bot が success にします
  - ほかの PR（承認の要らない Epic の sub PR、sub PR でない PR）には、Gasho.Epic の sub PR の bot（Gasho Triage の App。`.github/workflows/sub-pr-auto-merge.yml`）が、すぐ success を付けます
  - fork からの PR には付きません。fork からの PR は受け付けません（[Gasho.Epic の CONTRIBUTING.md](https://github.com/4rtofl/Gasho.Epic/blob/main/CONTRIBUTING.md)）
  - 判定と付け方は、[Gasho.Epic の README の「sub PR の自動マージ」](https://github.com/4rtofl/Gasho.Epic/blob/main/README.md#承認の要る-epic-の-sub-prepic-approved)にあります
  - Gasho.iOS には、Gasho Triage の App がまだ入っていません。そのため今は、ルールセットのこのチェックの出どころを限っておらず、`epic-approved` は付きません（下の「組織の管理者が行うこと」）。それまでは、sub PR は自動ではマージされず、人がマージします

CI（`.github/workflows/ci.yml`）の job（`fmt`・`web`・`ios`。下の「[CI](#ci)」）は、まだ必須のチェックではありません。利用者の許しを得てから、ルールセットとここに足します。

必須のチェックや、下の「手元で確かめる」のコマンドを変えたときは、このファイルを同じ PR で直します。[Gasho.Epic の CONTRIBUTING.md](https://github.com/4rtofl/Gasho.Epic/blob/main/CONTRIBUTING.md) の必須のチェックの表も、同じ親の Issue の中で直します（[この決まりを変えるとき](https://github.com/4rtofl/Gasho.Epic/blob/main/CONTRIBUTING.md#この決まりを変えるとき)）。

### 組織の管理者が行うこと

Gasho.iOS を貢献の流れに乗せるには、組織 4rtofl の管理者が、次を行います（[4rtofl/Gasho.Epic#1169](https://github.com/4rtofl/Gasho.Epic/issues/1169)）。

1. GitHub App の Gasho Epic・Gasho Triage・Chusai の Repository access に、Gasho.iOS を足す
2. Actions の secret の `TRIAGE_APP_PRIVATE_KEY`（Gasho Triage の秘密鍵）を、Gasho.iOS に置く。`sub-pr-auto-merge.yml` と `epic-notify.yml` が使う
3. 1 と 2 のあとで、main のルールセットの必須のチェック `epic-approved` の出どころを、Gasho Triage の App に限る

## 手元で確かめる

PR を出す前に、手元で流すのは次の軽い確かめだけです（[Gasho.Epic の CONTRIBUTING.md の「ビルドと試験」](https://github.com/4rtofl/Gasho.Epic/blob/main/CONTRIBUTING.md#ビルドと試験)）。

```sh
pipx run reuse==6.3.0 lint
cargo fmt --all --check
python3 -B -I ci/test_check_events.py
```

Rust（wasm32）と Xcode のビルドと試験（`cargo build`・`cargo clippy`・`cargo test`・`xcodebuild`）は手元で流さず、PR の CI に任せます。落ちたら、次で読んで直します。

```sh
gh pr checks <PR の番号> -R 4rtofl/Gasho.iOS
gh run view <run の ID> -R 4rtofl/Gasho.iOS --log-failed
```

試す前にマージされたくないときは、Draft の PR（`gh pr create --draft`）で CI を回します。sub PR の自動マージは Draft を対象にしませんが、CI の `pull_request` は Draft でも走ります。手元でビルドするのは、利用者が頼んだときと、GitHub Actions が使えないときだけです。

## CI

`.github/workflows/ci.yml` は、PR と main への push のたびに、次の job を流します（[4rtofl/Gasho.iOS#2](https://github.com/4rtofl/Gasho.iOS/issues/2)）。

| job | どこで | すること |
| --- | --- | --- |
| `fmt` | Linux | `reuse lint` と `cargo fmt --all --check`。`ci/test_check_events.py`（`ci/check-events.py` が、シミュレーターの Metal の不具合とほかの落ち方を見分けるかの試験） |
| `web` | Linux | `ci/build-web.sh`：egpui の時計を直した写しを作る（下の「[egpui の時計](#egpui-の時計)」）。プラグインの component（`plugin/`）を wasm32-unknown-unknown に組み、`jco new` で component にし、`jco transpile` で JavaScript に直す。日本語の字体を取る（下の「[字体](#字体)」）。GPUI の画面（`web/`）を Trunk で組む。できたページ（`web/dist`）を Artifact `web-dist` に残す |
| `ios` | macOS（Xcode 26） | `web-dist` を `app/web` に置き、XcodeGen（`app/project.yml`）で作ったプロジェクトをシミュレーター向けに組む。`ci/sim-smoke.sh` で起動し、ページが wasm を動かし始めた知らせ（`main`）と、GPUI を起こす前に出す知らせ（プラグインの部品を画面のモデルの木に組んだ数と、Keychain の往復）を待って、`ci/check-events.py` で確かめる。続けて、「GPUI が窓を開いて最初の描画を求めた」知らせ（`gpui-frame`）を待ってから画面を撮る。続けて、ページが合成の事件で自分を触り（`-GashoExercise`。hover・Tab での focus の輪・スクロール）、そのあいだに壊れない（wasm の panic などが出ない）ことを確かめ、もう 1 枚撮る。描けたか（画面の大きさで描いた最初の絵・撮った画面が白くない・WebKit の GPU の process が落ちない）も確かめる。結果を job の要約に書く。画像（`simulator.png`・`simulator-exercised.png`）・殻の知らせ（`events.jsonl`）・ログ・クラッシュの報告（`crash-reports/`）を Artifact `ios-simulator` に残す |
| `testflight` | macOS（Xcode 26） | main への push と `workflow_dispatch` のときだけ。下の「[TestFlight](#testflight)」の secret がすべてあるときだけ、署名して TestFlight に上げる。無ければ、上げなかったことを job の要約に書いて通る |

殻（`app/Sources`）は、ページから 4 種の知らせ（`notify`・`keychain`・`firstFrame`・`report`）だけを受け、受けた知らせと結果を、アプリの `Documents/events.jsonl` に 1 行 1 つの JSON で書きます。CI はシミュレーターでこのファイルを読みます。`report` には、見せる値のほか、白い画面や遅い起動のわけを探す手がかり（`diagnostics`・`timeline`：起動の段ごとの時刻、canvas の大きさ、描いた直後に読み返した画素、WebGPU を使わなかったわけ、console の警告と誤り）も入ります。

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

### 字体

日本語の字体は git に入れず、`ci/fetch-font.sh` が CI で取ります（版ごとにリポジトリが重くならないように）。取るものと出どころは次のとおりで、版（コミット）と SHA-256 を台本に固定しています。字体を変えるときは、台本の URL と SHA-256 を直し、ここも直します。

- Noto Sans JP の Regular（`NotoSansJP-Regular.otf`、日本語の subset の OTF、約 4.5 MB）：[notofonts/noto-cjk](https://github.com/notofonts/noto-cjk) のタグ `Sans2.004` のコミット `523d033d` の `Sans/SubsetOTF/JP/NotoSansJP-Regular.otf`。太字は入れず、Regular で代わりに描く
- SIL Open Font License 1.1 の文（`NotoSansJP-OFL.txt`）：同じコミットの `LICENSE`。字体と一緒に、アプリのページ（`web/fonts`）に入れる

絵文字は入れません。GPUI の Web 版が、Canvas 2D で WebKit の字体（Apple Color Emoji）から描きます。英字は egpui に入っている Geist と JetBrains Mono です。

### TestFlight

`testflight` の job は、次の secret がすべてあるときだけ、試作を TestFlight の内部のテストに上げます。Apple の側の準備と secret を置くのは、人が行います。

1. App Store Connect に、bundle ID `io.github.fourrtofl.gasho.canary`・名前 Gasho Canary の App を作り、内部のテスターを足す
2. App Store Connect の API キーを、App Manager の役割で作る。「証明書、ID、プロファイル」へのアクセスを付ける。Admin にはしない（足りないと分かったら、上げるかを利用者が決める）
3. Apple Distribution の証明書を作り、秘密鍵ごと p12 に書き出す
4. Gasho.iOS の Actions の secret に、次を置く

| secret | 中身 |
| --- | --- |
| `APPLE_TEAM_ID` | Apple Developer の Team ID。組織の secret に同じ名前で既にあり（Developer ID の署名用）、Gasho.iOS にも渡す |
| `APPLE_ASC_KEY` | API キーの `.p8` の中身（`-----BEGIN PRIVATE KEY-----` から） |
| `APPLE_ASC_KEY_ID` | API キーの Key ID |
| `APPLE_ASC_ISSUER_ID` | API キーの Issuer ID |
| `APPLE_DISTRIBUTION_P12` | Apple Distribution の p12 を base64 にしたもの（`base64 -i distribution.p12 \| pbcopy`） |
| `APPLE_DISTRIBUTION_PASSWORD` | その p12 のパスワード |

```sh
gh secret set APPLE_ASC_KEY -R 4rtofl/Gasho.iOS < AuthKey_XXXXXXXXXX.p8
gh secret set APPLE_DISTRIBUTION_P12 -R 4rtofl/Gasho.iOS --body "$(base64 -i distribution.p12)"
```

上げ方（`ci/testflight.sh`）：p12 を、その run だけの keychain に入れます。`ci/asc-profile.py` が、API キーで App Store の provisioning profile を作り直します（profile の secret は置きません）。archive は、Apple Distribution とその profile で手動で署名します（自動の署名は Apple Development の identity を探し、CI にはそれが無いため）。最後に、同じ API キーで書き出して上げます。ビルドの番号は、run の番号と試行の回数から決めます。

secret を置いたら、main で 1 回流して、上がることを確かめます。

```sh
gh workflow run ci.yml -R 4rtofl/Gasho.iOS --ref main
```

API キーの権限が足りないと、`asc-profile.py` が「App Store Connect API refused the key」と書いて落ちます。

### iPhone で確かめる

TestFlight の内部のテストで iPhone に入れ、次を見ます（[4rtofl/Gasho.Epic#1169](https://github.com/4rtofl/Gasho.Epic/issues/1169) の「確かめ方」）。結果は 4rtofl/Gasho.Epic#1169 に書きます。

1. 日本語の変換：入力欄で、ローマ字入力とかな入力の両方で、変換の候補・確定・削除・カーソルの移動ができるか。「送信」で下の一覧に入るか
2. キーボードが出たときに、入力欄が隠れないか（画面を下までスクロールしてから入力欄に触れる）
3. スクロールと慣性。120Hz（ProMotion）の iPhone で滑らかか
4. 描けているか：画面が白くならず、日本語・絵文字・アイコンが出るか。しばらく触っても、画面が消えない（WebKit の GPU の process が落ちない）か。画面の「描画の方式」が WebGPU か WebGL2 か、「WebGPU」の行（使わなかったわけ）、「secure context」と navigator.gpu の有無。シミュレーターでは描けないため（上の「[シミュレーターで描けないとき](#シミュレーターで描けないとき)」）、ここで見ます
5. 通知と Keychain：「通知を出す」で許可を聞かれ、許すと 1 秒後に通知が出るか。「Keychain」に「書いて読み返した」と出るか
6. メモリーと起動の時間：画面の「メモリー」（wasm と、アプリの殻の footprint）と「最初の絵」（アプリの起動から最初の絵までの ms）。WebKit の側のメモリーは、アプリからは読めないので、Mac の Safari の Web インスペクター（設定の「Web インスペクタ」を入れ、Mac につなぐ）か Xcode の Instruments で見る

## 著作権とライセンスの表示

全てのファイルに、[REUSE](https://reuse.software/) の形で著作権とライセンスを書きます。CI の `fmt` が `reuse lint` で確かめ、表示の無いファイルがあると落ちます。

- ファイルを足したら、先頭に表示を入れます: `pipx run reuse==6.3.0 annotate --copyright 4rtofl --year <今年> --license MPL-2.0 <ファイル>`
- コメントを書けないファイル（JSON・lock ファイルなど）は、`REUSE.toml` に書きます
- 第三者が作ったものを入れるときは、元の著作者とライセンスで書き、そのライセンスの本文を `LICENSES/` に置きます（`pipx run reuse==6.3.0 download <SPDX の ID>`）
