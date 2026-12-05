# SYNC_Illumination 作業ノート

WeatherFX から共通のビルド・開発手順と配布処理のひな形を継承。背景取得と専用 UI の再利用先はローカルの `D:\DelphiProg\MyApp\SYNC_Base\note.md` を参照する。

## ビルド

- Delphi 37.0 / Win64。IDE では `SYNC_Illumination.dproj` を直接開く。
- プロジェクトルートで `rsvars.bat` を呼び、MSBuild で Debug / Release の両方を実行する。警告0・エラー0と AUF2 の更新を確認し、最後に Release を配置する。

```powershell
cmd /c 'call "C:\Program Files (x86)\Embarcadero\Studio\37.0\bin\rsvars.bat" && msbuild SYNC_Illumination.dproj /t:Build /p:Config=Debug /p:Platform=Win64'
cmd /c 'call "C:\Program Files (x86)\Embarcadero\Studio\37.0\bin\rsvars.bat" && msbuild SYNC_Illumination.dproj /t:Build /p:Config=Release /p:Platform=Win64'
```

再ビルドとログ保存には次のコマンドを使う。

```powershell
New-Item -ItemType Directory -Path Win64\BuildLogs -Force | Out-Null
cmd /c 'call "C:\Program Files (x86)\Embarcadero\Studio\37.0\bin\rsvars.bat" && msbuild SYNC_Illumination.dproj /t:Rebuild /p:Config=Debug /p:Platform=Win64 /fl /flp:"logfile=Win64\BuildLogs\Debug.log;verbosity=normal;encoding=UTF-8"'
cmd /c 'call "C:\Program Files (x86)\Embarcadero\Studio\37.0\bin\rsvars.bat" && msbuild SYNC_Illumination.dproj /t:Rebuild /p:Config=Release /p:Platform=Win64 /fl /flp:"logfile=Win64\BuildLogs\Release.log;verbosity=normal;encoding=UTF-8"'
```

## ビルド後イベントとプロジェクト登録

- 出力先は Debug / Release 共通で `C:\ProgramData\aviutl2\Plugin\SYNC_Illumination\`。DLL を `SYNC_Illumination.auf2` へコピーし、成功後に DLL を削除する。Release では RSM も削除する。
- イベントはコピー元の一行の `copy ... && del ...` を維持する。後続コマンドが `if` の条件内へ取り込まれる `&&if errorlevel ...` の連結へ戻さない。
- DCU は `Win64\Debug\DCU` / `Win64\Release\DCU`。AUF2 の更新時刻・サイズと、DLL / Release RSM が残っていないことを確認する。
- デバッガーホストは実際のコピー元 `.dproj` に合わせ、両構成とも `D:\aviutl2_v2.1.16\aviutl2.exe`。WeatherFX の実際のプロジェクト設定を引き継いだ。
- ユニット追加時は `.dpr` の `in` と `.dproj` の `DCCReference` を両方更新する。現在の検索パスは `Source\Common`、`Source\Lib`、`Source\Lib\FilterTable`、`Source\Plugin\Filter`。
- 開いている `.dpr` / `.dproj` を外部更新した場合は、IDE で開き直して参照を読み込む。古い内容で保存して追加ユニットの参照を失わないようにする。
- MSBuild 成功と IDE の Code Insight・メッセージ表示は区別する。IDE 内のビルドを未確認なら、確認済みと報告しない。

## コメント・分割・文字コード

- ユニット先頭に目的と責務を書く。
- 公開処理には入力、出力、重要な副作用を記載する。必要に応じて値の単位、状態の有効範囲、所有権、保存対象も明記する。
- ホストの画像・テーブル・項目ポインター、描画バッファ、キャッシュは、誰が保持・解放するかを書く。コードをそのまま言い換えるコメントは避ける。
- 日本語を含む `.pas` / `.dpr` / Windows PowerShell 用 `.ps1` は UTF-8 BOM 付きとし、改行は CRLF にする。
- 1ユニットは約1,500行を目安に責務で分割する。UI・描画・データ処理を分け、フォームの `.pas` と `.dfm` は同じフォルダーへ置く。
- SDK 型の順序・サイズ・配置を変更する場合は公式定義と照合する。ホスト所有ポインターをコールバックの外へ保存せず、DLL 境界へ例外を漏らさない。

## 検査とアプリ操作

- 通常のビルド・検査では AviUtl2 と IDE を起動・操作しない。画面操作はユーザーから明示依頼がある場合に行う。
- 本体を検査する場合は同じ本番 AUF2 を読み込む。検査用の別プラグインは追加しない。
- コピー元固有の Tests・Sample・Aup2・Thumnail、Win64 の生成物、IDE の個人設定・履歴、Git 履歴はコピーしていない。
- コピー元プロジェクト、ユーザーの AUP2、他のプラグインは変更しない。

## AviUtl2カタログ登録時の共通ルール

1. **概要は35文字以内。** `Setup/*.catalog.json` の `summary` は、JSONのエスケープ表記ではなく実際の表示文字列を数える。機能の詳細や補足は概要に詰め込まず、説明・READMEに記載する。
2. **既存タグを優先する。** [公開カタログの `index.json`](https://github.com/Neosku/aviutl2-catalog-data/blob/main/index.json) で、同じ製品や近い用途に使われているタグの表記を確認し、用途を表すものだけを選ぶ。同義語を重ねたり、製品ごとに新しいタグを量産したりしない。
3. **配布専用フォルダー単位で導入・削除する。** ZIP内を製品専用フォルダーにまとめ、ダウンロード・展開後の配置はフォルダーの `copy` 1件、アンインストールはその専用フォルダーだけを指定する `delete` 1件を基本とする。共有フォルダーや、ユーザー素材・設定を含むフォルダーは一括削除しない。既存パッケージで変更する際は、配布ZIPの配置とセットアップスクリプトの検証条件も確認し、整合しない場合は既存の手順を維持する。

## 配置と操作

- AviUtl ExEdit2 2.1.16 以降で、単体フィルターとして配置するか、画像オブジェクトに「イルミネーション」を追加する。登録グループは「SYNC」。
- 新しく配置すると、中央に星が点灯する。AviUtl2 の「基本設定」にある「軌跡プリセット」で 39 種類から選べる。「軌跡の設定」はプリセット表示中と未編集時に空のキャンバスを開き、手描きの状態では保存済みの軌跡を開く。右上の × や Alt+F4 で閉じると手描きに切り替わり、編集中の軌跡を保存する。
- 上部ツールバーのアイコン、右クリックメニュー、F・P・S で自由線描画、点指定描画、選択を切り替える。自由線はドラッグして描く。点指定は順にクリックし、「軌跡を追加」または Enter で確定する。最初の点を押すか「閉じた軌跡にする」を選ぶと閉じた軌跡になる。画面を閉じる際も、点が 2 つ以上あれば開いた軌跡として確定する。選択ツールでは線をクリックするか、左ドラッグで四角を描き、範囲に触れた軌跡を選ぶ。Delete、右クリックメニュー、ツールバーから選んだ軌跡を削除できる。
- ホイールはカーソル位置を中心に拡大・縮小し、中央ボタンのドラッグで表示範囲を移動する。メニューの「全体を表示」で表示を戻す。「元に戻す」または Ctrl+Z で、点の入力、軌跡の追加・削除、全消去を取り消す。
- 初期の背景の明るさは 80%、電球の間隔は 22 px、大きさは 9 px、点灯は常時点灯、配線は「なし」、風速は 0。点灯速度 1.00 秒を基準に、点灯時間と消灯時間の合計で決まる周期を伸縮する。順次点灯は点灯時間と消灯時間の間に全点灯の維持時間（初期値 1.00 秒）を挟む。維持時間も点灯速度で伸縮する。時間オフセットは正値で位相を進め、負値で戻す。
- Setup は SYNC_Illumination の配布用。既存の Release AUF2 を梱包し、カタログの XXH3-128 を更新する。正式初版は v1.0.0。

## 実装

- 共通の Delphi 用 SDK と項目登録は WeatherFX から継承した。編集ボタンが渡すエフェクト名と SDK の `find_effect`・`get_effect_id` で、そのエフェクトの参照背景を特定する。SDK の ABI は参照プロジェクトの同梱ヘッダーと照合した。
- 軌跡は描画順と閉鎖フラグ、画像座標を正規化した点列を AviUtl2 の非表示文字列項目に JSON で保存する。手描きでは、初期値の空文字列は星、`{"v":1,"paths":[]}` は空の軌跡として扱う。従来の保存済み軌跡も手描きとして読み込む。色、光源、点灯などはホストの通常項目に保存する。
- 39 種類の軌跡プリセットは `Source/IlluminationPresets.json` に格納する。Shader と同じ Windows リソースにまとめ、AUF2 本体から読み込む。選択肢の数値はカタログ順の 1 始まりで、0 は手描き。既存の並び順は保存値との互換性のため維持する。
- 光源と配線の頂点は軌跡・間隔・解像度が変わった時に生成する。灯体はインスタンス描画し、密集している発光は縮小テクスチャへまとめてスクリーン合成する。配線と光源は同じ変位で揺れる。
- Syncroh2 の背景取得資料を参考に、描画前の画像を最大辺 1600 px の GPU スナップショットに保持する。個別画像では入力テクスチャ、単体配置で入力テクスチャがない場合はフレームバッファを使用する。CPU への読み戻しは軌跡設定を開いた時に行う。プレビュー取得前はシーン寸法のキャンバスを表示する。

## 検査結果

- Delphi 37.0 の Win64 Debug・Release を再ビルドし、各構成で警告 0・エラー 0。WeatherFX と比較して、プロジェクト名と出力先の変更を除いたビルドプロパティ群は一致した。
- 検査用ホストは本番 AUF2 を読み込み、D3D11 WARP で初期の星、画素の透明度、画像寸法、配線、点灯パターン、位相、風、複製を確認した。初期の星の描画画像は Debug・Release で一致した。
- 同ホストから専用フォームを開き、ダークモードの操作領域と右クリックメニュー、プリセット、Undo、両描画方式、ズーム、中央ドラッグを確認した。閉じる操作で初回の空状態、既存の軌跡、入力中の点指定が保存されることと、背景の sRGB の色が保たれることを確認した。AviUtl2 本体での操作および再生速度の計測は未実施。
- v1.0.0 の初回公開時の AUF2 は `Win64\Packaging\Release\SYNC_Illumination.auf2` で作成した。サイズは 4,217,856 バイト。SHA-256 は `E390C942EA8854E1E8B300B0AAA59637A1594FBACA48154CAD442F7D9274CBC8`。
- 2026-12-02 の軌跡編集変更では、検査用ホストが配置済み AUF2 を読み込み、D3D11 WARP で初期の星、プリセット切り替え、保存済み軌跡の優先順位を確認した。VCL フォームのイベントを使った検査では、プリセットから空で開始すること、手描きの再編集、閉じた線の選択、Delete とメニューによる削除、Ctrl+Z による復元を確認した。
- v1.0.0 の差し替え版は `setup\SYNC_Illumination.zip` に梱包した。同梱 AUF2 は 4,219,904 バイト。SHA-256 は `A397EB766BA99FF7AC976029F056E7E4CAAC7ED7E004CBB4D3A8A7A08A9815DE`、カタログの XXH3-128 は `650f35620423ae16c48cd2789cd6f5d4`。
- v1.0.1 の配布 AUF2 は 4,331,008 バイト。SHA-256 は 3F30BAB7166BB51647D7AA0565964F9E8E4594FDA74AD309E9258B93FD63F604、カタログの XXH3-128 は e78b2268fc66beb6fa9cf7f83641410f。Win64 Debug・Release の警告・エラーは 0 件。配布 ZIP の AUF2 を検査用ホストに読み込ませ、選択範囲からの削除、ランダム点滅の周期、順次点灯の維持時間を確認した。
