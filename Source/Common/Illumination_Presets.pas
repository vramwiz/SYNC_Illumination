unit Illumination_Presets;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 埋め込み JSON から輪郭プリセットを読み出し、入力画像の縦横比に合わせて配置する。

interface

uses Illumination_Paths;

const StarPresetIndex = 2;

// 呼出側が編集できる独立した軌跡を返す。
procedure LoadPresetNames(out Names: TArray<string>);
function MakePreset(Index, Width, Height: Integer): TIlluminationPaths;

implementation

uses System.Classes, System.JSON, System.Math, System.SysUtils, System.Generics.Collections,
  Winapi.Windows;

function PresetCatalog: TJSONArray;
var
  Data: TResourceStream;
  Buffer: TBytes;
  Value: TJSONValue;
begin
  Data := TResourceStream.CreateFromID(HInstance, 102, RT_RCDATA);
  try
    SetLength(Buffer, Data.Size);
    if Length(Buffer) > 0 then Data.ReadBuffer(Buffer[0], Length(Buffer));
  finally
    Data.Free;
  end;
  Value := TJSONObject.ParseJSONValue(TEncoding.UTF8.GetString(Buffer));
  if not (Value is TJSONArray) then
  begin
    Value.Free;
    raise EInvalidOp.Create('軌跡プリセット JSON を読み込めませんでした。');
  end;
  Result := TJSONArray(Value);
end;

procedure LoadPresetNames(out Names: TArray<string>);
var
  Catalog: TJSONArray;
  I: Integer;
begin
  Catalog := PresetCatalog;
  try
    SetLength(Names, Catalog.Count);
    for I := 0 to Catalog.Count-1 do
      Names[I] := TJSONObject(Catalog.Items[I]).GetValue('name').Value;
  finally
    Catalog.Free;
  end;
end;

function MakePreset(Index, Width, Height: Integer): TIlluminationPaths;
var
  Catalog: TJSONArray;
  Entry: TJSONObject;
  XScale, YScale: Single;
  I, J, Side: Integer;
begin
  Result := nil;
  if (Width <= 0) or (Height <= 0) then Exit;
  Catalog := PresetCatalog;
  try
    if (Index < 0) or (Index >= Catalog.Count) then Exit;
    Entry := TJSONObject(Catalog.Items[Index]);
    if not TryReadPaths(Entry.GetValue('shape').ToJSON, Result) then
      raise EInvalidOp.Create('軌跡プリセットが不正です。');
  finally
    Catalog.Free;
  end;
  if Index in [20, 21, 24..30] then Exit;
  Side := Min(Width, Height);
  XScale := Side / Width;
  YScale := Side / Height;
  for I := 0 to High(Result) do
    for J := 0 to High(Result[I].Points) do
    begin
      Result[I].Points[J].X := 0.5 + (Result[I].Points[J].X - 0.5) * XScale;
      Result[I].Points[J].Y := 0.5 + (Result[I].Points[J].Y - 0.5) * YScale;
    end;
end;

end.
