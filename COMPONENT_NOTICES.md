# ライセンスと共通基盤の由来

イルミネーション（SYNC_Illumination）

Copyright (c) 2026 VRAMの魔術師

本体、シェーダー、軌跡プリセット、自作の Delphi 用 SDK、配布スクリプトは GNU General Public License v3.0（GPL-3.0-only）です。対応するソースは [SYNC_Illumination の v1.0.0 タグ](https://github.com/vramwiz/SYNC_Illumination/tree/v1.0.0) から入手できます。[ライセンス全文](LICENSE)

- **SYNC_WeatherFX** から Delphi プロジェクト、DLL の公開関数、フィルターテーブルの登録処理と配布のひな形を継承しています。
- **AviUtl2FilterTypes.pas** は VRAMの魔術師が作成した Delphi 用 SDK 型定義です。
- **PluginFilterTable.pas** は Syncroh2 / SYNC_Lyrics に由来する SYNC 系列の共通処理です。
- **軌跡プリセットと README のサンプル画像** は本プラグインのために作成したものです。

本体は Delphi RTL / VCL と、Windows の Direct3D 11、D3DCompiler、DWM を使用します。
