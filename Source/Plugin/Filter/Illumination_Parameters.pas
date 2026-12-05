unit Illumination_Parameters;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// AviUtl2 の標準パラメータを登録し、描画用の値へ変換する。

interface

uses AviUtl2FilterTypes, Illumination_Layout;

const
  PathItemName = '軌跡データ';
  PathPresetItemName = '軌跡プリセット';
  CustomPathOption = 0;
  CustomPathOptionName = '手書き';

procedure RegisterParameters(EditPaths: TFilterItemButtonCallback2);
// 項目はホストがコールバック中に更新する。読み取った値だけを描画側へ渡す。
function ReadSettings: TIlluminationSettings;
function ReadPathData: string;
// カタログ内のインデックスを返す。手描きのときは -1。
function ReadPathPresetIndex: Integer;

implementation

uses System.Math, PluginFilterTable, Illumination_Presets;

var
  BasicGroup, LampGroup, ColorGroup, LightingGroup, WireGroup, WindGroup: TFILTER_ITEM_GROUP;
  EditButton: TFILTER_ITEM_BUTTON;
  PathData: TFILTER_ITEM_STRING;
  HidePathData: TFILTER_ITEM_HIDE_RULE;
  Brightness, Spacing, SizeItem, Intensity, Spread, Speed, OnTime, OffTime, Offset,
    HoldTime, WireWidth, WindSpeed, WindDirection, WindAmount: TFILTER_ITEM_TRACK;
  ShowOff: TFILTER_ITEM_CHECK;
  PathPreset, LampKind, ColorMode, LightingMode, WireKind: TFILTER_ITEM_SELECT;
  // ホストは選択肢と名前を参照するため、どちらも DLL の寿命中は保持する。
  PresetNames: TArray<string>;
  PresetOptions: array of TFILTER_ITEM_SELECT_ITEM;
  Colors: array[0..2] of TFILTER_ITEM_COLOR;
  WireColor: TFILTER_ITEM_COLOR;
  LampOptions: array[0..2] of TFILTER_ITEM_SELECT_ITEM;
  ColorOptions: array[0..5] of TFILTER_ITEM_SELECT_ITEM;
  LightOptions: array[0..8] of TFILTER_ITEM_SELECT_ITEM;
  WireOptions: array[0..4] of TFILTER_ITEM_SELECT_ITEM;

procedure SetOptions(var Entries: array of TFILTER_ITEM_SELECT_ITEM;
  const Names: array of PWideChar);
var I: Integer;
begin
  for I := 0 to High(Names) do
  begin
    Entries[I].Name := Names[I];
    Entries[I].Value := I;
  end;
  Entries[Length(Names)] := Default(TFILTER_ITEM_SELECT_ITEM);
end;

procedure RegisterParameters(EditPaths: TFilterItemButtonCallback2);
var I: Integer;
begin
  LoadPresetNames(PresetNames);
  SetLength(PresetOptions, Length(PresetNames) + 2);
  PresetOptions[CustomPathOption].Name := CustomPathOptionName;
  PresetOptions[CustomPathOption].Value := CustomPathOption;
  // カタログの並び順を保存値に使う。新しいプリセットは末尾に追加する。
  for I := 0 to High(PresetNames) do
  begin
    PresetOptions[I+1].Name := PWideChar(PresetNames[I]);
    PresetOptions[I+1].Value := I+1;
  end;
  PresetOptions[High(PresetOptions)] := Default(TFILTER_ITEM_SELECT_ITEM);

  SetOptions(LampOptions, ['電球','LED']);
  SetOptions(ColorOptions, ['単色','交互2色','交互3色','ランダム色','順送り色変化']);
  SetOptions(LightOptions, ['常時点灯','一斉点滅','ランダム点滅','交互点滅',
    '順次点灯','流れる光','緩やかな明滅','色の循環変化']);
  SetOptions(WireOptions, ['なし','単線','二重線','ねじり線']);

  AddGroup(BasicGroup, '基本設定', 1);
  AddSelect(PathPreset, PathPresetItemName, CustomPathOption, @PresetOptions[0]);
  AddButton(EditButton, '軌跡の設定', EditPaths);
  AddTrack(Brightness, '背景の明るさ', 80, 0, 100, 1);

  AddGroup(LampGroup, '光源設定', 0);
  AddSelect(LampKind, '光源の種類', 0, @LampOptions[0]);
  AddTrack(Spacing, '光源の間隔 (px)', 22, 2, 500, 0.1);
  AddTrack(SizeItem, '光源の大きさ (px)', 9, 1, 100, 0.1);
  AddCheck(ShowOff, '消灯時に光源を表示', 1);
  AddTrack(Intensity, '発光強度', 100, 0, 400, 1);
  AddTrack(Spread, '光の拡散範囲 (px)', 23, 0, 160, 0.1);

  AddGroup(ColorGroup, '色設定', 0);
  AddColor(Colors[0], '光源色1', 108, 197, 255);
  AddColor(Colors[1], '光源色2', 133, 236, 93);
  AddColor(Colors[2], '光源色3', 109, 83, 255);
  AddSelect(ColorMode, '配色パターン', 0, @ColorOptions[0]);

  AddGroup(LightingGroup, '点灯設定', 0);
  AddSelect(LightingMode, '点灯パターン', 0, @LightOptions[0]);
  AddTrack(Speed, '点灯速度 (秒)', 1, 0.01, 20, 0.01);
  AddTrack(OnTime, '点灯時間 (秒)', 0.65, 0, 60, 0.01);
  AddTrack(HoldTime, '順次点灯の維持時間 (秒)', 1, 0, 60, 0.01);
  AddTrack(OffTime, '消灯時間 (秒)', 0.35, 0, 60, 0.01);
  AddTrack(Offset, '時間オフセット (秒)', 0, -60, 60, 0.01);

  AddGroup(WireGroup, '配線設定', 0);
  AddSelect(WireKind, '配線の種類', 0, @WireOptions[0]);
  AddColor(WireColor, '配線の色', 37, 55, 34);
  AddTrack(WireWidth, '配線の太さ (px)', 2, 0, 24, 0.1);

  AddGroup(WindGroup, '風・揺れ設定', 0);
  AddTrack(WindSpeed, '風速', 0, 0, 5, 0.01);
  AddTrack(WindDirection, '風向 (度)', 0, 0, 360, 1);
  AddTrack(WindAmount, '揺れの強さ (px)', 4, 0, 24, 0.1);

  AddString(PathData, PathItemName, '');
  AddAlwaysHideRule(HidePathData, PathItemName);
end;

function Track(const Item: TFILTER_ITEM_TRACK): Double;
begin
  Result := Item.Value;
  if IsNan(Result) then Result := Item.S;
  Result := EnsureRange(Result, Item.S, Item.E);
end;

function Color(const Item: TFILTER_ITEM_COLOR): TLightColor;
begin
  Result.R := Item.R / 255;
  Result.G := Item.G / 255;
  Result.B := Item.B / 255;
  Result.Padding := 0;
end;

function ReadSettings: TIlluminationSettings;
var I: Integer;
begin
  Result.Brightness := Track(Brightness) / 100;
  Result.Spacing := Track(Spacing);
  Result.Size := Track(SizeItem);
  Result.Intensity := Track(Intensity) / 100;
  Result.Spread := Track(Spread);
  Result.Speed := Track(Speed);
  Result.OnTime := Track(OnTime);
  Result.HoldTime := Track(HoldTime);
  Result.OffTime := Track(OffTime);
  Result.Offset := Track(Offset);
  Result.WireWidth := Track(WireWidth);
  Result.WindSpeed := Track(WindSpeed);
  Result.WindAngle := DegToRad(Track(WindDirection));
  Result.WindAmount := Track(WindAmount);
  Result.LampKind := EnsureRange(LampKind.Value, 0, 1);
  Result.ColorMode := EnsureRange(ColorMode.Value, 0, 4);
  Result.LightingMode := EnsureRange(LightingMode.Value, 0, 7);
  Result.WireKind := EnsureRange(WireKind.Value, 0, 3);
  Result.ShowOff := ShowOff.Value <> 0;
  for I := 0 to High(Colors) do Result.Colors[I] := Color(Colors[I]);
  Result.WireColor := Color(WireColor);
end;

function ReadPathData: string;
begin
  Result := string(PathData.Value);
end;

function ReadPathPresetIndex: Integer;
begin
  Result := -1;
  if (PathPreset.Value > CustomPathOption) and
    (PathPreset.Value <= Length(PresetNames)) then
    Result := PathPreset.Value-1;
end;

end.
