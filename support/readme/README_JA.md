# LocalSend

[![CI ステータス][ci-badge]][ci-workflow]
[![翻訳状況][translate-badge]][translate-link]
[![パッケージ状況][packaging-badge]][packaging-link]

[ci-badge]: https://github.com/localsend/localsend/actions/workflows/ci.yml/badge.svg
[ci-workflow]: https://github.com/localsend/localsend/actions/workflows/ci.yml
[translate-badge]: https://hosted.weblate.org/widget/localsend/app/svg-badge.svg
[translate-link]: https://hosted.weblate.org/engage/localsend/
[packaging-badge]: https://repology.org/badge/tiny-repos/localsend.svg
[packaging-link]: https://repology.org/project/localsend/versions

[ホームページ][homepage] • [Discord][discord] • [GitHub][github] • [Codeberg][codeberg]

[English (Default)](/README.md) • [中文](/support/readme/README_ZH.md) • [日本語](/support/readme/README_JA.md)

[homepage]: https://localsend.org
[discord]: https://discord.gg/GSRWmQNP87
[github]: https://github.com/localsend/localsend
[codeberg]: https://codeberg.org/localsend/localsend

LocalSendは、インターネット接続を必要とせず、ローカルネットワーク経由で近くのデバイスとファイルやメッセージを安全に共有できる、無料のオープンソースアプリです。

- [概要](#概要)
- [スポンサー](#スポンサー)
- [スクリーンショット](#スクリーンショット)
- [ダウンロード](#ダウンロード)
- [仕組み](#仕組み)
- [依存関係の階層](#依存関係の階層)
- [はじめに](#はじめに)
- [コマンドラインインターフェース](#コマンドラインインターフェース)
- [貢献](#貢献)
  - [翻訳](#翻訳)
  - [バグ修正と機能改善](#バグ修正と機能改善)
- [トラブルシューティング](#トラブルシューティング)
- [ビルド](#ビルド)
  - [Android](#android)
  - [iOS](#ios)
  - [macOS](#macos)
  - [Windows](#windows)
  - [Linux](#linux)

## 概要

LocalSendは、REST APIとHTTPS暗号化を用いてデバイス間で安全に通信できるクロスプラットフォームアプリです。外部サーバーに依存する他のメッセージングアプリとは異なり、LocalSendはインターネット接続やサードパーティ製サーバーを必要としないため、ローカル環境における高速で信頼性の高い通信手段となります。

## スポンサー

このプロジェクトはBrowserStackでテストされています

TestMu AIの支援を受けています

<a href="https://www.testmuai.com/?utm_medium=sponsor&utm_source=localsend" target="_blank">
    <img src="https://localsend.org/img/sponsors/tesmu.svg" style="vertical-align: middle;" width="250" height="45" />
</a>

## スクリーンショット

<img src="https://localsend.org/img/screenshot-iphone.webp" alt="iPhoneのスクリーンショット" height="300"/> <img src="https://localsend.org/img/screenshot-pc.webp" alt="PCのスクリーンショット" height="300"/>

## ダウンロード

[![パッケージ状況](https://repology.org/badge/tiny-repos/localsend.svg)](https://repology.org/project/localsend/versions)

このアプリには自動アップデート機能がないため、アプリストアまたはパッケージマネージャーからダウンロードすることをおすすめします。

| Windows                   | macOS                     | Linux              | Android        | iOS           | Fire OS    |
|---------------------------|---------------------------|--------------------|----------------|---------------|------------|
| [Winget][]                | [App Store][]             | [Flathub][]        | [Play Store][] | [App Store][] | [Amazon][] |
| [Scoop][]                 | [Homebrew][]              | [Nixpkgs][]        | [F-Droid][]    |               |            |
| [Chocolatey][]            | [DMGインストーラー][latest] | [Snap][]           | [APK][latest]  |               |            |
| [EXEインストーラー][latest] |                           | [AUR][]            |                |               |            |
| [ポータブルZIP][latest]     |                           | [TAR][latest]      |                |               |            |
|                           |                           | [DEB][latest]      |                |               |            |
|                           |                           | [AppImage][latest] |                |               |            |

詳しくは[配布チャネル][distribution channels]をご覧ください。

Windows用バイナリは署名されています。詳しくは[コード署名ポリシー][code signing policy]をご覧ください。

> [!CAUTION]
> **非公式MSIXプレビュー:** 最新コミットのビルドを [localsend.ob-buff.dev](https://localsend.ob-buff.dev/) で試すことができます。安定性は保証されておらず、コードのカスタム変更点はそのサイトにすべて記載されています。

[windows store]: https://www.microsoft.com/store/apps/9NCB4Z0TZ6RR
[app store]: https://apps.apple.com/us/app/localsend/id1661733229
[play store]: https://play.google.com/store/apps/details?id=org.localsend.localsend_app
[f-droid]: https://f-droid.org/packages/org.localsend.localsend_app
[amazon]: https://www.amazon.com/dp/B0BW6MP732
[winget]: https://github.com/microsoft/winget-pkgs/tree/master/manifests/l/LocalSend/LocalSend
[scoop]: https://scoop.sh/#/apps?s=0&d=1&o=true&q=localsend&id=fb88113be361ca32c0dcac423cb4afdeda0b0c66
[chocolatey]: https://community.chocolatey.org/packages/localsend
[homebrew]: https://formulae.brew.sh/cask/localsend
[flathub]: https://flathub.org/apps/details/org.localsend.localsend_app
[nixpkgs]: https://search.nixos.org/packages?show=localsend
[snap]: https://snapcraft.io/localsend
[aur]: https://aur.archlinux.org/packages/localsend-bin
[latest]: https://github.com/localsend/localsend/releases/latest
[distribution channels]: https://github.com/localsend/localsend/blob/main/CONTRIBUTING.md#distribution
[code signing policy]: https://github.com/localsend/localsend/blob/main/CODE_SIGNING.md

**互換性**

| プラットフォーム | 最低バージョン | 備考 |
|----------------|----------------|------|
| Android        | 7.0            | Android 5および6をサポートする最後のバージョンはv1.17.0です。 |
| iOS            | 13.0           | iOS 12をサポートする最後のバージョンはv1.17.0です。他アプリからの共有機能にはiOS 14以降が必要です。 |
| macOS          | 11 Big Sur     | OpenCore Legacy Patcher 2.0.2を使用してください（[#1005](https://github.com/localsend/localsend/issues/1005#issuecomment-2449899384) を参照） |
| Windows        | 10             | Windows 7をサポートする最後のバージョンはv1.15.4です。 |
| Linux          | 該当なし       | 依存関係: Gnomeでは `xdg-desktop-portal` および `xdg-desktop-portal-gtk`、KDEでは `xdg-desktop-portal` および `xdg-desktop-portal-kde` |

## セットアップ

ほとんどの場合、LocalSendは追加設定なしですぐに動作します。ただし、ファイルの送受信に問題がある場合は、ローカルネットワーク上でLocalSendの通信を許可するようファイアウォールの設定が必要になる場合があります。

| 通信方向 | プロトコル | ポート | 操作 |
|----------|------------|--------|------|
| 受信     | TCP, UDP   | 53317  | 許可 |
| 送信     | TCP, UDP   | 任意   | 許可 |

Linuxの場合は、例えば `ufw` なら `sudo ufw allow 53317` を実行します。`firewalld` の場合は `sudo firewall-cmd --permanent --add-port=53317/tcp` と `sudo firewall-cmd --permanent --add-port=53317/udp` を実行したあと、`sudo firewall-cmd --reload` を実行してください。

また、ルーターのAP分離（アクセスポイント分離）が無効になっていることも確認してください。通常はデフォルトで無効になっていますが、一部のルーター（特にゲストネットワーク）では有効になっている場合があります。
詳しくは[トラブルシューティング](#トラブルシューティング)をご覧ください。

**ポータブルモード**

（v1.13.0で導入）

実行ファイルと同じディレクトリに `settings.json` という名前のファイルを作成してください。
このファイルは空でも構いません。
アプリはデフォルトの保存場所の代わりに、このファイルを使用して設定を保存します。

**非表示で起動**

（v1.15.0で更新）

アプリを非表示（トレイ内のみ）で起動するには、`--hidden` フラグを使用します（例: `localsend_app.exe --hidden`）。

v1.14.0以前では、`autostart` フラグが設定されており、かつ非表示設定が有効になっている場合に非表示で起動します。

## 仕組み

LocalSendは、REST APIを使用してデバイス同士が相互に通信できる安全な通信プロトコルを採用しています。すべてのデータはHTTPS経由で安全に送信され、TLS/SSL証明書は各デバイス上で動的に生成されるため、最大限のセキュリティが確保されます。

LocalSendプロトコルの詳細については、[ドキュメント](https://github.com/localsend/protocol)を参照してください。

## 依存関係の階層

![依存関係の階層](/support/docs/dependency-hierarchy.svg)

## はじめに

ソースコードからLocalSendをコンパイルするには、次の手順に従ってください。

1. Flutterを[直接](https://flutter.dev)インストールするか、[fvm](https://fvm.app) を使用してインストールします（[必要なバージョン](/.fvmrc)を参照）
2. [Rust](https://www.rust-lang.org/tools/install) をインストールします
3. `LocalSend` リポジトリをクローンします
4. `cd app` を実行してアプリディレクトリに移動します
5. `flutter pub get` を実行して依存関係をダウンロードします
6. `flutter run` を実行してアプリを起動します

> [!NOTE]
> LocalSendは現在、やや古いバージョンのFlutter（[.fvmrc](/.fvmrc) で指定）を必要とするため、必要なバージョンと（システム全体に）インストールされているFlutterバージョンの不一致によってビルドエラーが発生する場合があります。  
> 開発環境の一貫性を保つため、LocalSendでは [fvm](https://fvm.app) を使用してプロジェクトのFlutterバージョンを管理しています。
> `fvm` をインストールしたあとは、`flutter` の代わりに `fvm flutter` を実行してください。

## コマンドラインインターフェース

LocalSend CLIは、LocalSendプロトコル v2をベースに構築されたターミナルクライアントです。

[リリースページ](https://github.com/localsend/localsend/releases)では、x86-64およびARM64向けのLinux用CLIアーカイブを提供しています。Alpine Linuxでは `-musl.tar.gz` アーカイブ（静的muslバイナリ）を使用してください。その他のLinux用CLIアーカイブはglibcを使用しています。

macOSおよびLinuxでは、[Homebrew](https://brew.sh) を使用してCLIをインストールします。

```shell
brew update
brew install localsend-cli
```

既存のインストールをアップグレードするには、次のように実行します。

```shell
brew update
brew upgrade localsend-cli
```

利用可能なすべてのオプションとホットキーを確認するには、`localsend-cli --help` を実行してください。

1つ以上のファイル、ディレクトリ、またはその両方を組み合わせて送信するには、`send` コマンドを使用します。

```shell
localsend-cli send report.pdf photo.jpg ./project-backup
```

このコマンドを実行すると検出されたデバイスの一覧が開くので、対話形式で送信先を選択し、Enterキーを押して転送を開始してください。

対話形式のデバイス一覧を使わずに送信先を指定するには、相手の正確なエイリアス（デバイス名）またはIPアドレスを渡します。

```shell
localsend-cli send --to "Cute Tomato" report.pdf
localsend-cli send --to 192.168.27.26 report.pdf
```

エイリアスは、検出されたデバイスを一意に特定できるものでなければなりません。IPアドレスを指定した場合は、LocalSendのデフォルトポート（`53317`）を使い、HTTPS経由で直接疎通確認（プローブ）が行われます。

ファイルの代わりにテキストメッセージを送信するには、`--to` と組み合わせて `--text` を使用します。標準入力（stdin）からテキストを読み込むには `-` を渡します。

```shell
localsend-cli send --to "Cute Tomato" --text "https://localsend.org"
echo "Hello" | localsend-cli send --to "Cute Tomato" --text -
```

標準入力の末尾にある改行（1つ分）は取り除かれます。64 KBを超えるテキストは、代わりに `.txt` ファイルとして送信されます。標準入力はUTF-8かつ最大16 MBである必要があります。それ以外のデータはファイルとして送信してください。

ディレクトリは再帰的に収集されます。選択したルートディレクトリ名と入れ子のパス構造は受信側でも保持されます。LocalSendはディレクトリエントリではなくファイルエントリを転送する仕組みのため、空のディレクトリは送信されません。

## 貢献

LocalSendの改善にご協力いただける方からの貢献を歓迎します。参加するにはいくつかの方法があります。

### 翻訳

LocalSendの他言語への翻訳にご協力いただけます。翻訳の管理には [Weblate](https://hosted.weblate.org/projects/localsend/app) プラットフォームを使用しています。

あるいは、このリポジトリをフォークして手動で翻訳を追加することで貢献することもできます。

翻訳ファイルは [app/assets/i18n](https://github.com/localsend/localsend/tree/main/app/assets/i18n) ディレクトリにあります。翻訳を追加するには `_missing_translations_<locale>.json` を、既存の日本語翻訳を修正するには `ja.json`（他言語は `<locale>.json`）を編集してください。

<a href="https://hosted.weblate.org/engage/localsend/">
<img src="https://hosted.weblate.org/widget/localsend/app/multi-auto.svg" alt="翻訳状況" />
</a>

**注意: `@` が付いたフィールドは翻訳対象ではありません。アプリ内では一切使用されず、ファイルに関する補足情報や翻訳者向けの文脈を伝えるためのものです。**

### バグ修正と機能改善

- **バグ修正:** バグを見つけた場合は、問題の内容と修正方法を明確に説明したプルリクエストを作成してください。
- **機能改善:** LocalSendを改善するアイデアをお持ちですか？なぜその改善が必要なのかを議論するため、まずIssueを作成してください。

詳しくは[貢献ガイド](https://github.com/localsend/localsend/blob/main/CONTRIBUTING.md)をご覧ください。

## トラブルシューティング

| 問題                   | プラットフォーム（送信側） | プラットフォーム（受信側） | 解決策 |
|------------------------|----------------------------|----------------------------|--------|
| デバイスが表示されない | すべて                     | すべて                     | ルーターのAP分離（アクセスポイント分離）が無効になっているか確認してください。有効になっていると、デバイス間の接続が遮断されます。 |
| デバイスが表示されない | すべて                     | Windows                    | ネットワークが「プライベート」ネットワークに設定されているか確認してください。ネットワークがパブリックに設定されていると、Windowsの制限が厳しくなる場合があります。 |
| デバイスが表示されない | macOS, iOS                 | すべて                     | OS設定の「プライバシー」配下にある「ローカルネットワーク」権限のオン/オフを切り替えてみてください。 |
| デバイスが表示されない | すべて                     | すべて                     | VPNが有効な場合は、ローカル/LANトラフィックを許可するか、一時的にVPNを無効にしてください。一部のVPNはデフォルトでローカルネットワーク接続をブロックします。 |
| デバイスが表示されない | すべて                     | すべて                     | 手動送信を使用して受信側のIPアドレスを直接入力してください。それで動作する場合は、直接接続できるようそのデバイスをお気に入りに追加してください。 |
| 速度が遅すぎる         | すべて                     | すべて                     | 5 GHz帯を使用してください。また、両方のデバイスで暗号化を無効にしてみてください。 |
| 速度が遅すぎる         | すべて                     | Android                    | 既知の問題です。 https://github.com/flutter-cavalry/saf_stream/issues/4 |

## ビルド

以下のコマンドはメンテナー専用です。必ず `app` ディレクトリから実行してください。

### Android

従来のAPK

```bash
flutter build apk
```

Google Play用AppBundle

```bash
flutter build appbundle
```

### iOS

```bash
flutter build ipa
```

### macOS

```bash
flutter build macos
```

### Windows

**従来形式**

```bash
flutter build windows
```

**ローカルMSIXアプリ**

```bash
flutter pub run msix:create
```

**ストア公開用**

```bash
flutter pub run msix:create --store
```

### Linux

**従来形式**

```bash
flutter build linux
```

**AppImage**

```bash
appimage-builder --recipe AppImageBuilder.yml
```

**Snap**

手順は [localsend/snap/README.md](https://github.com/localsend/snap/blob/main/README.md) を参照してください

## 貢献者

<a href="https://github.com/localsend/localsend/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=localsend/localsend"  alt="LocalSendの貢献者"/>
</a>
