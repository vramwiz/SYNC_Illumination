unit Illumination_Layout;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 軌跡を画像座標へ変換し、弧長で光源位置と配線メッシュを求める。

interface

uses System.Types, Illumination_Paths;

const SequentialLightingMode = 4;

type
  TLightColor = record
    R, G, B, Padding: Single;
  end;

  TIlluminationSettings = record
    Brightness, Spacing, Size, Intensity, Spread: Single;
    Speed, OnTime, HoldTime, OffTime, Offset: Double;
    WireWidth, WindSpeed, WindAngle, WindAmount: Single;
    LampKind, ColorMode, LightingMode, WireKind: Integer;
    ShowOff: Boolean;
    Colors: array[0..2] of TLightColor;
    WireColor: TLightColor;
  end;

  TLampVertex = record
    P, Direction: TPointF;
  end;

  TWireVertex = record
    P: TPointF;
    Distance, Side: Single;
    Normal: TPointF;
  end;

  TIlluminationLayout = record
    Lamps: TArray<TLampVertex>;
    Wires: TArray<TWireVertex>;
  end;

// 正規化された軌跡、論理画像寸法、間隔（px）から、レンダラー所有の固定頂点を返す。
function BuildLayout(const Paths: TIlluminationPaths;
  Width, Height: Integer; Spacing: Single): TIlluminationLayout;

implementation

uses System.Math, System.Generics.Collections;

const
  MaxLamps = 16384;
  MaxWireSteps = 65536;

type
  TPixelPath = record
    Points: TArray<TPointF>;
    Arc: TArray<Single>;
    Length: Single;
    Closed: Boolean;
  end;

function ConvertPath(const Path: TIlluminationPath; Width, Height: Integer): TPixelPath;
var
  I, N: Integer;
  P: TPointF;
begin
  Result := Default(TPixelPath);
  SetLength(Result.Points, Length(Path.Points)+1);
  SetLength(Result.Arc, Length(Result.Points));
  N := 0;
  for I := 0 to High(Path.Points) do
  begin
    P := PointF(Path.Points[I].X * Width, Path.Points[I].Y * Height);
    if (N > 0) and ((P - Result.Points[N-1]).Length < 0.01) then Continue;
    Result.Points[N] := P;
    Inc(N);
  end;
  Result.Closed := Path.Closed and (N > 2);
  if Result.Closed then
  begin
    if (Result.Points[N-1] - Result.Points[0]).Length >= 0.01 then
    begin
      Result.Points[N] := Result.Points[0];
      Inc(N);
    end;
  end;
  SetLength(Result.Points, N);
  SetLength(Result.Arc, N);
  for I := 1 to N-1 do
    Result.Arc[I] := Result.Arc[I-1] + (Result.Points[I] - Result.Points[I-1]).Length;
  if N > 1 then Result.Length := Result.Arc[N-1];
end;

procedure AddLamps(const Path: TPixelPath; Spacing: Single; Lamps: TList<TLampVertex>);
var
  Count, I, Segment, Last: Integer;
  Distance, Step: Single;
  Lamp: TLampVertex;
begin
  if Path.Length <= 0 then Exit;
  Count := Max(1, Round(Path.Length / Spacing));
  Step := Path.Length / Count;
  if not Path.Closed and (Path.Length >= Spacing*0.75) then Inc(Count);
  Segment := 1;
  Last := High(Path.Points);
  for I := 0 to Count-1 do
  begin
    Distance := I * Step;
    if (Count = 1) and not Path.Closed then Distance := Path.Length * 0.5;
    while (Segment < Last) and (Distance > Path.Arc[Segment]) do Inc(Segment);
    Lamp.Direction := (Path.Points[Segment] - Path.Points[Segment-1]).Normalize;
    Lamp.P := Path.Points[Segment-1] + Lamp.Direction * (Distance - Path.Arc[Segment-1]);
    Lamps.Add(Lamp);
  end;
end;

function LeftNormal(const Delta: TPointF): TPointF;
var
  Direction: TPointF;
begin
  Direction := Delta.Normalize;
  Result := PointF(-Direction.Y, Direction.X);
end;

function JoinNormal(const Path: TPixelPath; Index: Integer): TPointF;
var
  A, B: TPointF;
  Last: Integer;
begin
  Last := High(Path.Points);
  if Path.Closed and (Index = Last) then Index := 0;
  if Index = 0 then
  begin
    B := LeftNormal(Path.Points[1] - Path.Points[0]);
    if not Path.Closed then Exit(B);
    A := LeftNormal(Path.Points[Last] - Path.Points[Last-1]);
  end
  else
  begin
    A := LeftNormal(Path.Points[Index] - Path.Points[Index-1]);
    if Index = Last then Exit(A);
    B := LeftNormal(Path.Points[Index+1] - Path.Points[Index]);
  end;
  if A.DotProduct(B) < -0.8 then Exit(B);
  Result := (A+B).Normalize;
  Result := Result * (1 / Max(0.6, Result.DotProduct(B)));
end;

procedure AddWire(const Path: TPixelPath; Step: Single; Vertices: TList<TWireVertex>);
var
  A, B, Normal: TPointF;
  Left, Right, NextLeft, NextRight: TWireVertex;
  Segment, J, Steps: Integer;
  L, T: Single;
begin
  if Path.Length <= 0 then Exit;
  Left.P := Path.Points[0];
  Left.Distance := 0;
  Left.Side := -1;
  Left.Normal := JoinNormal(Path, 0);
  Right := Left;
  Right.Side := 1;
  for Segment := 1 to High(Path.Points) do
  begin
    A := Path.Points[Segment-1];
    B := Path.Points[Segment];
    Normal := LeftNormal(B-A);
    L := Path.Arc[Segment] - Path.Arc[Segment-1];
    Steps := Max(1, Ceil(L / Step));
    for J := 1 to Steps do
    begin
      T := J / Steps;
      NextLeft.P := A + (B-A)*T;
      NextLeft.Distance := Path.Arc[Segment-1] + L*T;
      NextLeft.Side := -1;
      NextLeft.Normal := Normal;
      if J = Steps then NextLeft.Normal := JoinNormal(Path, Segment);
      NextRight := NextLeft;
      NextRight.Side := 1;
      Vertices.Add(Left);
      Vertices.Add(Right);
      Vertices.Add(NextLeft);
      Vertices.Add(NextLeft);
      Vertices.Add(Right);
      Vertices.Add(NextRight);
      Left := NextLeft;
      Right := NextRight;
    end;
  end;
end;

function BuildLayout(const Paths: TIlluminationPaths;
  Width, Height: Integer; Spacing: Single): TIlluminationLayout;
var
  PixelPaths: TArray<TPixelPath>;
  Lamps: TList<TLampVertex>;
  Wires: TList<TWireVertex>;
  I: Integer;
  Total, WireStep: Single;
begin
  SetLength(PixelPaths, Length(Paths));
  Total := 0;
  for I := 0 to High(Paths) do
  begin
    PixelPaths[I] := ConvertPath(Paths[I], Width, Height);
    Total := Total + PixelPaths[I].Length;
  end;
  Spacing := Max(Spacing, Total / (MaxLamps - 2*Length(Paths)));
  WireStep := Max(7, Total / (MaxWireSteps - MaxDocumentPoints));
  Lamps := TList<TLampVertex>.Create;
  try
    Wires := TList<TWireVertex>.Create;
    try
      for I := 0 to High(PixelPaths) do
      begin
        AddLamps(PixelPaths[I], Spacing, Lamps);
        AddWire(PixelPaths[I], WireStep, Wires);
      end;
      Result.Lamps := Lamps.ToArray;
      Result.Wires := Wires.ToArray;
    finally
      Wires.Free;
    end;
  finally
    Lamps.Free;
  end;
end;

end.
