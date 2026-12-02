# SYNC_Illumination の配布 ZIP

`make_release_zip.bat` は本番 AUF2 を `SYNC_Illumination.zip` にまとめ、`SYNC_Illumination.catalog.json` の末尾バージョンに AUF2 の XXH3-128 を設定します。

- AUF2 の参照先は既定で `C:\ProgramData\aviutl2\Plugin\SYNC_Illumination\` です。別のフォルダーを指定する場合は `-ReleaseDirectory` を使用します。
- ハッシュ計算には [xxHash 公式 v0.8.4 の Windows 版](https://github.com/Cyan4973/xxHash/releases/download/v0.8.4/xxhsum_win64_v0_8_4.zip)の `xxhsum.exe` を使います。`Win64\Dependencies\xxHash-0.8.4\` に置くか、PATH または `-XxhsumPath` で指定してください。
- カタログには先頭の公開バージョン `v1.0.0` と各バージョンの公開日を記入します。

```bat
setup\make_release_zip.bat
```

ZIP 内の `SYNC_Illumination` フォルダーに AUF2、README、LICENSE、COMPONENT_NOTICES.md が入ります。README の画像は該当するリリースタグ内のサンプルを参照します。GitHub リリースには ZIP とカタログ JSON を添付します。
