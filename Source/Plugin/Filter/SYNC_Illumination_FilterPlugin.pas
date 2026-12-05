unit SYNC_Illumination_FilterPlugin;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// フィルターの登録、エフェクト別の描画資源、設定ボタンとホスト保存の接続。

interface

uses AviUtl2FilterTypes;

const
  ILLUMINATION_REQUIRED_VERSION = 2011600;
  ILLUMINATION_VERSION = 'v1.0.1';

// DLL 所有の登録情報を返す。ホストは解放しない。
function GetIlluminationFilterTable: PFILTER_PLUGIN_TABLE;

implementation

uses System.Generics.Collections, System.SyncObjs, System.SysUtils, Winapi.Windows,
  PluginFilterTable, Illumination_Paths, Illumination_Parameters, Illumination_GPU,
  Illumination_Capture, Illumination_Editor, Illumination_Presets;

type
  TIlluminationSession = class
  private
    FLock: TCriticalSection;
    FGPU: TIlluminationGPU;
    FPathData: string;
    FPaths: TIlluminationPaths;
  public
    constructor Create;
    destructor Destroy; override;
    // コールバック中に限り Video とホスト側の現在値を参照する。
    procedure Render(Video: PFILTER_PROC_VIDEO);
    // UI 所有のコピーを作り、描画コールバックとは独立して使える状態で返す。
    procedure Preview(out Image: TIlluminationPreview);
  end;

var
  TableInitialized: Boolean;
  SessionsLock: TCriticalSection;
  Sessions: TDictionary<Int64,TIlluminationSession>;

constructor TIlluminationSession.Create;
begin
  inherited;
  FLock := TCriticalSection.Create;
  FGPU := TIlluminationGPU.Create;
end;

destructor TIlluminationSession.Destroy;
begin
  FGPU.Free;
  FLock.Free;
  inherited;
end;

procedure TIlluminationSession.Render(Video: PFILTER_PROC_VIDEO);
var
  Serialized: string;
  PresetIndex: Integer;
  CaptureBackground: Boolean;
begin
  Serialized := ReadPathData;
  FLock.Acquire;
  try
    if Serialized <> FPathData then
    begin
      TryReadPaths(Serialized, FPaths);
      FPathData := Serialized;
      FGPU.InvalidateLayout;
    end;
    PresetIndex := ReadPathPresetIndex;
    // 旧プロジェクトも、軌跡データが未設定のときだけ初期の星を描画する。
    if (PresetIndex < 0) and (FPathData = '') then PresetIndex := StarPresetIndex;
    // シーンチェンジやモーションブラーの参照フレームで編集中の背景を上書きしない。
    CaptureBackground := (Video^.Scene = nil) or ((Video^.Scene^.Flag and 1) = 0);
    FGPU.Render(Video, FPaths, PresetIndex, ReadSettings, CaptureBackground);
  finally
    FLock.Release;
  end;
end;

procedure TIlluminationSession.Preview(out Image: TIlluminationPreview);
begin
  FLock.Acquire;
  try
    FGPU.CopyPreview(Image);
  finally
    FLock.Release;
  end;
end;

procedure EditPathButton(Edit: PEDIT_SECTION; Obj: OBJECT_HANDLE;
  Effect, Item: LPCWSTR); cdecl;
const
  LegacyCustomPathOptionName = '手描き（未編集時は星）';
var
  EffectHandle: Pointer;
  EffectID: Int64;
  Info: PEDIT_INFO;
  Session: TIlluminationSession;
  Current: PAnsiChar;
  UseCustomPaths: Boolean;
  CustomOptionText, PresetOptionText: UTF8String;
  Previous, Updated: UTF8String;
  Paths: TIlluminationPaths;
  Background: TIlluminationPreview;
  HostWindow: HWND;
begin
  HostWindow := GetActiveWindow;
  try
    if (Edit = nil) or (Obj = nil) or (Effect = nil) or
      not Assigned(Edit^.GetObjectItemValue) or not Assigned(Edit^.SetObjectItemValue) then
      raise EInvalidOp.Create('編集対象を取得できませんでした。');

    Current := Edit^.GetObjectItemValue(Obj, Effect, PathPresetItemName);
    if Current = nil then
      raise EInvalidOp.Create('軌跡プリセットを取得できませんでした。');
    // 編集 API の select 項目はエイリアスと同じく選択肢名を読み書きする。
    CustomOptionText := UTF8String(CustomPathOptionName);
    PresetOptionText := UTF8String(Current);
    UseCustomPaths := (PresetOptionText = CustomOptionText) or
      (PresetOptionText = UTF8String(LegacyCustomPathOptionName));
    Current := Edit^.GetObjectItemValue(Obj, Effect, PathItemName);
    Previous := UTF8String(Current);
    Paths := nil;
    if UseCustomPaths and (Previous <> '') and
      not TryReadPaths(string(Previous), Paths) then
      raise EInvalidOp.Create('保存済みの軌跡データを読み込めませんでした。');

    Background := Default(TIlluminationPreview);
    if Assigned(Edit^.FindEffect) and Assigned(Edit^.GetEffectID) then
    begin
      EffectHandle := Edit^.FindEffect(Obj, Effect);
      if EffectHandle <> nil then
      begin
        EffectID := Edit^.GetEffectID(EffectHandle);
        SessionsLock.Acquire;
        try
          if Sessions.TryGetValue(EffectID, Session) then Session.Preview(Background);
        finally
          SessionsLock.Release;
        end;
      end;
    end;
    Info := PEDIT_INFO(Edit^.Info);
    if ((Background.CanvasWidth <= 0) or (Background.CanvasHeight <= 0)) and
      (Info <> nil) then
    begin
      Background.CanvasWidth := Info^.Width;
      Background.CanvasHeight := Info^.Height;
    end;

    // プリセットの編集中はホスト値を保ち、閉じたときに空の軌跡も JSON で保存する。
    EditIlluminationPaths(HostWindow, Background, Paths);
    Updated := UTF8String(WritePaths(Paths));
    if (Updated <> Previous) and
      not Edit^.SetObjectItemValue(Obj, Effect, PathItemName, PAnsiChar(Updated)) then
      raise EInvalidOp.Create('軌跡を AviUtl2 へ保存できませんでした。');
    if (PresetOptionText <> CustomOptionText) and
      not Edit^.SetObjectItemValue(Obj, Effect, PathPresetItemName, PAnsiChar(CustomOptionText)) then
    begin
      if (Updated <> Previous) and
        not Edit^.SetObjectItemValue(Obj, Effect, PathItemName, PAnsiChar(Previous)) then
        raise EInvalidOp.Create('「手書き」に切り替えられず、以前の軌跡も復元できませんでした。');
      raise EInvalidOp.Create('軌跡プリセットを「手書き」に切り替えられませんでした。');
    end;
  except
    on E: Exception do
      MessageBox(HostWindow, PWideChar(E.Message), 'イルミネーション', MB_OK or MB_ICONERROR);
  end;
end;

function ProcVideo(Video: PFILTER_PROC_VIDEO): Byte; cdecl;
begin
  // 画像を取得できない場合や描画エラーでも、後続のフィルターは処理させる。
  Result := 1;
  if (Video = nil) or (Video^.Object_ = nil) or (Video^.UserData = nil) then Exit;
  try
    TIlluminationSession(Video^.UserData).Render(Video);
  except
    on E: Exception do OutputDebugString(PWideChar('SYNC_Illumination: '+E.Message));
  end;
end;

function CreateEffect(EffectID: Int64): Pointer; cdecl;
var Session: TIlluminationSession;
begin
  Result := nil;
  try
    Session := TIlluminationSession.Create;
    try
      SessionsLock.Acquire;
      try
        Sessions.Add(EffectID, Session);
      finally
        SessionsLock.Release;
      end;
      Result := Session;
    except
      Session.Free;
      raise;
    end;
  except
    on E: Exception do OutputDebugString(PWideChar('SYNC_Illumination: '+E.Message));
  end;
end;

procedure DestroyEffect(EffectID: Int64; UserData: Pointer); cdecl;
begin
  if UserData = nil then Exit;
  try
    SessionsLock.Acquire;
    try
      Sessions.Remove(EffectID);
    finally
      SessionsLock.Release;
    end;
    TIlluminationSession(UserData).Free;
  except
    on E: Exception do OutputDebugString(PWideChar('SYNC_Illumination: '+E.Message));
  end;
end;

function GetIlluminationFilterTable: PFILTER_PLUGIN_TABLE;
begin
  if not TableInitialized then
  begin
    SetupPluginTable(FILTER_FLAG_VIDEO or FILTER_FLAG_FILTER or FILTER_FLAG_USERDATA,
      'イルミネーション', 'SYNC', 'イルミネーション / SYNC_Illumination ' + ILLUMINATION_VERSION,
      ProcVideo, nil);
    RegisterParameters(EditPathButton);
    GetPluginTable^.Func_Create := CreateEffect;
    GetPluginTable^.Func_Destroy := DestroyEffect;
    TableInitialized := True;
  end;
  Result := GetPluginTable;
end;

initialization
  SessionsLock := TCriticalSection.Create;
  Sessions := TDictionary<Int64,TIlluminationSession>.Create;
finalization
  Sessions.Free;
  SessionsLock.Free;
end.
