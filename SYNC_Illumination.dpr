library SYNC_Illumination;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only

// イルミネーションの AviUtl2 DLL 境界。登録と終了の入口を公開する。
// Delphi 例外は C コールバックの外へ漏らさない。

{$ALIGN 8}

uses
  AviUtl2FilterTypes in 'Source\Lib\AviUtl2FilterTypes.pas',
  PluginFilterTable in 'Source\Lib\FilterTable\PluginFilterTable.pas',
  Illumination_Paths in 'Source\Common\Illumination_Paths.pas',
  Illumination_Presets in 'Source\Common\Illumination_Presets.pas',
  Illumination_Layout in 'Source\Common\Illumination_Layout.pas',
  Illumination_Capture in 'Source\Common\Illumination_Capture.pas',
  Illumination_GPU in 'Source\Common\Illumination_GPU.pas',
  Illumination_Parameters in 'Source\Plugin\Filter\Illumination_Parameters.pas',
  Illumination_Editor in 'Source\Plugin\Filter\Illumination_Editor.pas',
  SYNC_Illumination_FilterPlugin in 'Source\Plugin\Filter\SYNC_Illumination_FilterPlugin.pas';

{$R *.res}
{$R IlluminationAssets.res}

// ホストのバージョンを確認し、DLL 所有の登録テーブルを初期化する。
// 非対応バージョンと初期化失敗は 0 を返す。
function InitializePlugin(Version: Cardinal): Byte; cdecl;
begin
  Result := 0;
  try
    if Version < ILLUMINATION_REQUIRED_VERSION then Exit;
    GetIlluminationFilterTable;
    Result := 1;
  except
    // 初期化失敗は戻り値でホストへ伝える。
  end;
end;

// 描画資源はホストのfunc_destroyでエフェクトごとに解放する。
procedure UninitializePlugin; cdecl;
begin
end;

// 公式 SDK 形式の最低対応バージョン番号を返す。
function RequiredVersion: Cardinal; cdecl;
begin
  Result := ILLUMINATION_REQUIRED_VERSION;
end;

// DLL 所有の登録テーブルを返す。取得失敗時は nil を返す。
function GetFilterPluginTable: PFILTER_PLUGIN_TABLE; cdecl;
begin
  Result := nil;
  try
    Result := GetIlluminationFilterTable;
  except
    // 登録失敗時はテーブルを返さずホスト側へ判断を委ねる。
  end;
end;

exports
  RequiredVersion name 'RequiredVersion',
  InitializePlugin name 'InitializePlugin',
  UninitializePlugin name 'UninitializePlugin',
  GetFilterPluginTable name 'GetFilterPluginTable';

begin
end.
