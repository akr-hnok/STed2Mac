# STed2Mac

X68000 用 MIDI シーケンサ **STed2**（v2.07 ベース）を現代の macOS で動かす移植版です。UNIX 版（Daisuke Nagano 氏）と Aqua 版（Toshi Nagata 氏、2003）を土台に、Apple Silicon / 現在の Xcode でビルド・動作するよう復活させました。

**STed2** (the X68000 MIDI sequencer, based on v2.07) running on modern macOS — built on the UNIX port by Daisuke Nagano and the 2003 Aqua port by Toshi Nagata, revived for Apple Silicon and the current Xcode toolchain.

![メイン画面](doc/images/sted2mac-main.png)

![リアルタイム録音画面](doc/images/sted2mac-record.png)

## ダウンロード / Download

ビルド済みアプリ（ユニバーサルバイナリ）は [Releases](https://github.com/akr-hnok/STed2Mac/releases) から。署名・公証はしていないため、初回起動は右クリック →「開く」でお願いします。

Pre-built universal binary is available on the [Releases](https://github.com/akr-hnok/STed2Mac/releases) page. The app is not signed/notarized; right-click → Open on first launch.

## 動作すること / What works

- RCP/R36/MID ファイルの読み込みと再生（CoreMIDI）
- 内蔵 DLS ソフトシンセ、または外部ハードウェアシンセ（`sted2.cnf` の `#midi_device_output=` で選択）
- USB-MIDI 鍵盤からのリアルタイム録音（録音画面で演奏すると自動スタート、ESC で終了）
- MIDI THRU（録音画面で `O` キー）、画面キーボード
- IAC Driver 経由で AU インストゥルメントを音源にすることも可能
- ユニバーサルバイナリ（arm64 + x86_64）

## ビルド / Building

```sh
xcodebuild -project STed2Mac.xcodeproj -target STed2Mac -configuration Release
```

成果物は `build/Release/STed2.app`。詳細は [README.aqua](README.aqua) を参照してください。

## ドキュメント / Documents

- [README.aqua](README.aqua) — ビルド方法、MIDI デバイス設定、録音・THRU の手順
- [README.jp](README.jp) — UNIX 版 README（日本語）
- [README](README) — UNIX 版 README（英語、ライセンス上の注意を含む）
- [ChangeLog.aqua](ChangeLog.aqua) — 2026 年復活作業の変更履歴
- [doc/audit-2026-11-29.md](doc/audit-2026-11-29.md) — 旧コード総点検レポート
- `sted2/doc/original_docs/` — オリジナル X68000 版のドキュメント群

## ライセンス / License

- UNIX 移植部分（Daisuke Nagano 氏）および Aqua 移植部分（Toshi Nagata 氏）: GPL2
- オリジナル X68000 版 STed2（TURBO 氏）: 最終版 v2.07 のソースは公開されていますが GPL ではありません。詳しくは [README](README) の DISCLAIMER を参照してください
