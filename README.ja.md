<p align="center">
  <img src="design/readme/app-icon.png" width="96" alt="NB 音声入力のアイコン">
</p>

<h1 align="center">NB Voice Input</h1>

<p align="center">
  押して話し、離すと入力。Mac でもリモート先の Windows でも、いつもの音声入力キーを使えます。<br>
  <b>RustDesk で Windows の文章を選び、声で修正。Mac でプレビューを確認してから反映できます。</b>
</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README.zh.md">简体中文</a> · <b>日本語</b>
</p>

<p align="center">
  <img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-111111?style=flat-square&logo=apple&logoColor=white">
  <img alt="Swift / AppKit" src="https://img.shields.io/badge/Swift-AppKit-111111?style=flat-square&logo=swift&logoColor=white">
  <img alt="依存なし" src="https://img.shields.io/badge/dependencies-none-111111?style=flat-square">
  <img alt="MIT ライセンス" src="https://img.shields.io/badge/license-MIT-111111?style=flat-square">
</p>

<p align="center">
  <a href="#rustdesk-で-windows-に音声入力">リモートデスクトップ</a> ·
  <a href="#スキンとインターフェース">スキン・UI</a> ·
  <a href="#ai-エージェントに渡す">AI と使う</a> ·
  <a href="#アーキテクチャ">構成</a> ·
  <a href="#詳細メモと実測">技術メモ</a> ·
  <a href="#クレジットとライセンス">ライセンス</a>
</p>

<br>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/skins-showcase-en-dark.png">
    <img src="design/readme/skins-showcase-en.png" width="880" alt="4種類のネイティブ macOS カプセルスキン：Antigravity、AI Glow、Frosted Glass、Minimal Flat">
  </picture>
</p>

## RustDesk で Windows に音声入力

**マイクは Mac のまま。** RustDesk のクリップボード同期を有効にし、リモート先の入力欄にカーソルを置きます。いつものキーを押して話し、離すと入力できます。通常の音声入力には、Windows 側への NB のインストールもマイクの転送も不要です。

**直したい箇所を選んで話す。** [Windows 用の選択範囲ヘルパー](windows-selection/README.md)を設定し、Windows で「我们明天下午三点开会。」（明日の会議は午後3時です）を選択します。キーを長押しして Mac に原文と「你想怎么改？」が表示されたら、「把三点改成五点」（3時を5時に変更）と話します。キーを離すと Mac に修正案が表示され、Windows の原文はそのまま残ります。

<p align="center">
  <img src="design/readme/rustdesk-voice-edit.png" width="418" alt="Mac のプレビュー画面。変更後の時刻を青で表示し、短押しまたは Return で確定、長押しで再編集できます。">
</p>

さらに時間を変更するなら、**もう一度長押し**して、5時を6時に変更するよう伝えます。**キーを短く押すか、Return で確定**すると、Windows の選択範囲が置き換わります。ウィンドウ、選択範囲、本文が変わっていれば書き込みを中止します。

リモート編集には Windows 11 への SSH 接続と、編集可能な選択範囲を取得できる入力欄が必要です。現在は1行の修正案に対応しています。「正在听」と表示されている間は通常の音声入力です。

---

## なぜ自作したのか

> これからの個人向けツールは、ワンクリックで入れる完成品ではなく、AI に渡せるリポジトリかもしれない。

- **プライバシー重視のセルフホスト** — 音声は SSH トンネル経由で LAN 内の GPU マシンへ送り、ローカル認識（`CapsWriter-Offline` + `Qwen3-ASR-1.7B`）と Q4 整形を実行。DeepSeek Flash 選択時もテキストのみ送信し、音声は外に出ません。
- **入力までの待ち時間を短縮** — 適応テール短縮、先頭無音トリミング、128 窓 LRU エンコーダキャッシュ（長文で 100–345ms 短縮）、決定的な `temperature = 0.0`（一致率 100%）、きれいな短文の直出し高速パスを搭載。
- **文脈認識と自動辞書学習** — キー押下時にアクティブなアプリ・ウィンドウ名・カーソル前文を読み取って技術ホットワードを動的補完し、修正履歴（`edits.jsonl`）から頻出修正を自動提案します。
- **外部依存ゼロの純 Swift / AppKit** — メニューバー常駐、同心角丸・ベースライン揃え・臨界減衰モーションまで細部を磨き上げています。

---

## 選択した文章を音声で編集する

文章を選択して音声入力キーを長押しし、**「你想怎么改？」** と表示されたら、置き換える文章を話すか、「精简这段话」（短くまとめて）などと指示します。キーを離してプレビューを確認し、短押しまたは Return で確定します。長押しでさらに修正できます。何も話さずに離すと原文や直前の修正案が残ります。

「换个更文艺的词，给三个我挑」（もっと詩的な言葉を三つ提案して）と頼むこともできます。番号で候補を選び、プレビューを見てから確定します。D で原文と比較、← で一つ前の案に戻り、Esc でキャンセルできます。60 秒経つと原文を変更せずにプレビューを閉じます。

明示的な文字列の置換は Mac で処理します。モデルが必要な場合は、音声入力で Flash を選んでいても、選択範囲と音声指示を自前の Q4 サーバーに送ります。Mac 上のエディタで選択範囲が 24 文字以内の場合、語句の選択に役立つよう、同じ文の前後各 20 文字までを一緒に送ることがあります。

選択範囲は最大 1,500 文字、編集欄全体は UTF-16 で最大 32,768 コード単位です。フォーカス、選択範囲、原文が変わると編集を中止します。リモートデスクトップなどで **「正在听」** のままなら通常の音声入力です。「通用」の「语音编辑选区」をオフにすると、選択範囲に直接入力できます。

## スキンとインターフェース

常駐デスクトップコンパニオンの **Little Ghost（小幽灵）**（待機中は半透明で好きな隅にドラッグ固定・右クリックでメニュー表示、話すと入力カーソルの上へ弧を描いて移動し、入力完了時にテキスト先頭から末尾へ駆け抜けて緑の `✓` リップルを弾かせたあと元の位置へ帰還）に加え、**Antigravity**（音量に合わせてアーチ状の光が中央から左右に広がる）、**AI Glow**（Liquid Glass + 連続周回エッジ光）、**Frosted Glass**（実 `NSVisualEffectView` すりガラス + フレネル光沢縁）、**Minimal Flat**（1px 精密輪郭 + ライブ赤ドット）の 5 スキンを、サイドバー型のミニマルな設定画面でリアルタイムに切り替えられます。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/ghost-showcase-en-dark.png">
    <img src="design/readme/ghost-showcase-en.png" width="880" alt="Little Ghost デスクトップコンパニオン：半透明待機、カーソル追従録音、星軌認識、書き抜きダッシュ、完了リップル">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/settings-showcase-en-dark.png">
    <img src="design/readme/settings-showcase-en.png" width="880" alt="サイドバーとライブスキンプレビューを備えたネイティブ AppKit 設定ウィンドウ">
  </picture>
</p>

- **メニューバーがそのまま状態表示** — 録音中は赤、認識中は点滅、オフラインはグレー。最新履歴のクリックで再入力、過去項目はコピー。
- **3 回短押しで即再入力** — 1 秒以内にホットキーを 3 回短押しすると、入力フォーカスを確認したうえで直前の結果を再入力。
- **発話中の自動ダッキング** — 押下中に他アプリの再生音量を滑らかに下げ、離すと自然に戻します。

> [!NOTE]
> 実行時のデフォルト UI 文言や `docs/` の記録は中国語です（RustDesk の例は中国語の実際の画面です）。最新の AI コーディングツールならそのまま読んでローカライズできます。

---

## AI エージェントに渡す

そのまま clone しても私の環境（macOS 26 + LAN の Windows GPU マシン）向けなので動きません。Claude Code、Codex、Cursor などにリポジトリごと渡して自分の環境用を作らせてください：

```text
https://github.com/libin1528/nb-ime は個人環境向けに作られた macOS ネイティブ音声入力です
（キーを押して話し、離すと入力）。まず clone して README.md と docs/setup-with-agent.md を読み、
必要な確認を一度にまとめて質問してください。GPU マシンがない場合は macOS 26 標準のオフライン音声認識を選び、
ビルド・設定・検証まで自動で進めて、権限許可やホットキー確認など手動が必要な部分だけ私に渡してください。
```

> GPU マシン不要：macOS 26 内蔵のオフライン音声認識は日本語・英語・中国語などに対応しています。組み込み方は [`docs/setup-with-agent.md`](docs/setup-with-agent.md) にまとめてあります。

### 読む順番（人間・AI 共通）

| 入口 | 内容 |
|---|---|
| [`docs/setup-with-agent.md`](docs/setup-with-agent.md) | AI 向け構築ガイド：質問項目、構成選択、検証手順、ハマりどころ |
| [`docs/`](docs/) | 各イテレーションの設計判断、A/B 実測データ、原因記録 |
| [`client-mac/Sources/`](client-mac/Sources/) | 機能ごとに分かれた Swift / AppKit クライアント（依存ゼロ） |
| [`server/`](server/) | セルフホスト認識・エンコーダキャッシュ・整形サーバー手順 |

---

## アーキテクチャ

Mac クライアントが録音・プレビュー・後処理ガード・フォーカス確認付きペーストを担当し、SSH トンネル経由で LAN 内 GPU マシンの認識・整形サーバーと通信します。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/arch-ja-dark.png">
    <img src="design/readme/arch-ja.png" width="840" alt="Mac クライアントが SSH トンネル経由で LAN 内 GPU マシンの CapsWriter-Offline (Qwen3-ASR) と llama.cpp (Qwen3.5-4B) に接続">
  </picture>
</p>

---

## 詳細メモと実測

<details>
<summary><b>コードマップ・実測の知見・ビルド手順</b></summary>

<br>

詳細なモジュール一覧、実測ベンチマーク（`Qwen3-ASR temperature=0.0`、`AVAudioEngine` / `CGEventTap` / Windows `llama.cpp --no-mmap` の落とし穴）、およびデバッグ CLI は英語版 [README.md](README.md#deep-dives) または中国語版 [README.zh.md](README.zh.md#工程细节与踩坑记录) にまとめています。

**ソースからビルド（macOS 26 + Xcode Command Line Tools）**

```bash
cd client-mac && ./build.sh
```

`~/Applications/NB 输入法.app` へインストールして起動します。再ビルド時にアクセシビリティ権限を維持したい場合は、`client-mac/sign-identity.local` にキーチェーンの開発証明書名を 1 行書いてください。

</details>

---

## クレジットとライセンス

[CapsWriter-Offline](https://github.com/HaujetZhao/CapsWriter-Offline) (MIT)、[Qwen3-ASR](https://github.com/QwenLM/Qwen3-ASR) (Apache-2.0)、[Qwen3.5-4B](https://huggingface.co/Qwen/Qwen3.5-4B) (Apache-2.0)、[llama.cpp](https://github.com/ggml-org/llama.cpp) (MIT) を利用しています（本リポジトリには同梱していません）。

[MIT ライセンス](LICENSE)で公開しています。コードもドキュメントも自由に改変してください。
