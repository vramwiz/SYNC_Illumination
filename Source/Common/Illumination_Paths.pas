unit Illumination_Paths;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 軌跡の保存形式と編集時の補間。座標の原点は画像左上で、各軸を画像寸法で正規化する。

interface

uses System.Types;

const
  MaxPathCount = 128;
  MaxPathPoints = 8192;
  MaxDocumentPoints = 32768;

type
  TIlluminationPath = record
    Points: TArray<TPointF>;
    Closed: Boolean;
  end;
  TIlluminationPaths = TArray<TIlluminationPath>;

// 保存形式を検証し、全項目が有効な場合に呼出元所有の軌跡を返す。
function TryReadPaths(const Json: string; out Paths: TIlluminationPaths): Boolean;
// 点列、順序、閉鎖状態をロケールに依存しない JSON として返す。
function WritePaths(const Paths: TIlluminationPaths): string;
// P と線分 AB の最短距離を、渡された座標と同じ単位で返す。
function SegmentDistance(const P, A, B: TPointF): Single;
// 正規化座標の入力を実画像のピクセル間隔で平滑化・簡略化する。
function FreehandPath(const Points: TArray<TPointF>; Width, Height: Integer;
  Closed: Boolean): TIlluminationPath;
// 指定点を通る曲線を生成し、急に向きが変わる点を角として残す。
function PointPath(const Points: TArray<TPointF>; Width, Height: Integer;
  Closed: Boolean): TIlluminationPath;

implementation

uses System.Math, System.JSON, System.SysUtils, System.Generics.Collections;

function TryReadPaths(const Json: string; out Paths: TIlluminationPaths): Boolean;
var
  Root, Value, Element, Pair: TJSONValue;
  List, Coordinates: TJSONArray;
  Path: TIlluminationPath;
  Parsed: TArray<TIlluminationPath>;
  X, Y: Double;
  Format: TFormatSettings;
  I, J, Total: Integer;
begin
  Result := False;
  Paths := nil;
  if (Json = '') or (Length(Json) > 1 shl 20) then Exit;
  Format := TFormatSettings.Invariant;
  Root := TJSONObject.ParseJSONValue(Json);
  try
    if not (Root is TJSONObject) then Exit;
    Value := TJSONObject(Root).GetValue('v');
    if not (Value is TJSONNumber) or (Value.Value <> '1') then Exit;
    Value := TJSONObject(Root).GetValue('paths');
    if not (Value is TJSONArray) then Exit;
    List := TJSONArray(Value);
    if List.Count > MaxPathCount then Exit;
    SetLength(Parsed, List.Count);
    Total := 0;
    for I := 0 to List.Count - 1 do
    begin
      Element := List.Items[I];
      if not (Element is TJSONObject) then Exit;
      Value := TJSONObject(Element).GetValue('closed');
      if not (Value is TJSONBool) then Exit;
      Path.Closed := TJSONBool(Value).AsBoolean;
      Value := TJSONObject(Element).GetValue('points');
      if not (Value is TJSONArray) then Exit;
      Coordinates := TJSONArray(Value);
      Inc(Total, Coordinates.Count);
      if (Coordinates.Count < 2 + Ord(Path.Closed)) or
        (Coordinates.Count > MaxPathPoints) or (Total > MaxDocumentPoints) then Exit;
      Path.Points := nil;
      SetLength(Path.Points, Coordinates.Count);
      for J := 0 to Coordinates.Count - 1 do
      begin
        Pair := Coordinates.Items[J];
        if not (Pair is TJSONArray) or (TJSONArray(Pair).Count <> 2) then Exit;
        if not (TJSONArray(Pair).Items[0] is TJSONNumber) or
          not (TJSONArray(Pair).Items[1] is TJSONNumber) then Exit;
        if not TryStrToFloat(TJSONArray(Pair).Items[0].Value, X, Format) or
          not TryStrToFloat(TJSONArray(Pair).Items[1].Value, Y, Format) then Exit;
        if IsNan(X) or IsNan(Y) or (X < 0) or (X > 1) or (Y < 0) or (Y > 1) then Exit;
        Path.Points[J] := PointF(X, Y);
      end;
      Parsed[I] := Path;
    end;
    Paths := Parsed;
    Result := True;
  finally
    Root.Free;
  end;
end;

function WritePaths(const Paths: TIlluminationPaths): string;
var
  Json: TStringBuilder;
  I, J: Integer;
  P: TPointF;
  Format: TFormatSettings;
begin
  Format := TFormatSettings.Invariant;
  Json := TStringBuilder.Create;
  try
    Json.Append('{"v":1,"paths":[');
    for I := 0 to High(Paths) do
    begin
      if I > 0 then Json.Append(',');
      if Paths[I].Closed then Json.Append('{"closed":true,"points":[')
      else Json.Append('{"closed":false,"points":[');
      for J := 0 to High(Paths[I].Points) do
      begin
        if J > 0 then Json.Append(',');
        P := Paths[I].Points[J];
        Json.Append('[').Append(FloatToStrF(P.X, ffFixed, 8, 6, Format)).
          Append(',').Append(FloatToStrF(P.Y, ffFixed, 8, 6, Format)).Append(']');
      end;
      Json.Append(']}');
    end;
    Result := Json.Append(']}').ToString;
  finally
    Json.Free;
  end;
end;

function PixelPoint(const P: TPointF; Width, Height: Integer): TPointF;
begin
  Result := PointF(P.X * Width, P.Y * Height);
end;

function SegmentDistance(const P, A, B: TPointF): Single;
var
  D: TPointF;
  T: Single;
begin
  D := B - A;
  if D.Length < 0.001 then Exit((P - A).Length);
  T := EnsureRange((P - A).DotProduct(D) / D.DotProduct(D), 0.0, 1.0);
  Result := (P - (A + D * T)).Length;
end;

function FreehandPath(const Points: TArray<TPointF>; Width, Height: Integer;
  Closed: Boolean): TIlluminationPath;
var
  Smooth: TArray<TPointF>;
  Keep: TArray<Boolean>;
  Stack: TStack<TPoint>;
  Span: TPoint;
  A, B, P: TPointF;
  I, J, Split, Last: Integer;
  D, Furthest: Single;
begin
  Result := Default(TIlluminationPath);
  Last := High(Points);
  if Last < 1 then Exit;
  Smooth := Copy(Points);
  // 小さな揺れだけを平均化し、屋根の折れなどの急な方向変化は残す。
  for I := 1 to Last - 1 do
  begin
    A := PixelPoint(Points[I] - Points[I-1], Width, Height);
    B := PixelPoint(Points[I+1] - Points[I], Width, Height);
    if A.DotProduct(B) > 0.5 * A.Length * B.Length then
      Smooth[I] := Points[I] * 0.62 + (Points[I-1] + Points[I+1]) * 0.19;
  end;
  SetLength(Keep, Length(Smooth));
  Keep[0] := True;
  Keep[Last] := True;
  Stack := TStack<TPoint>.Create;
  try
    Stack.Push(Point(0, Last));
    while Stack.Count <> 0 do
    begin
      Span := Stack.Pop;
      A := PixelPoint(Smooth[Span.X], Width, Height);
      B := PixelPoint(Smooth[Span.Y], Width, Height);
      Furthest := 1.35;
      Split := -1;
      for I := Span.X + 1 to Span.Y - 1 do
      begin
        P := PixelPoint(Smooth[I], Width, Height);
        D := SegmentDistance(P, A, B);
        if D > Furthest then
        begin
          Furthest := D;
          Split := I;
        end;
      end;
      if Split >= 0 then
      begin
        Keep[Split] := True;
        Stack.Push(Point(Span.X, Split));
        Stack.Push(Point(Split, Span.Y));
      end;
    end;
  finally
    Stack.Free;
  end;
  J := 0;
  for I := 0 to Last do
    if Keep[I] then
    begin
      Smooth[J] := Smooth[I];
      Inc(J);
    end;
  SetLength(Smooth, J);
  if Closed and (J > 2) and
    (PixelPoint(Smooth[J-1] - Smooth[0], Width, Height).Length < 0.75) then
    SetLength(Smooth, J-1);
  Result.Points := Smooth;
  Result.Closed := Closed and (Length(Smooth) >= 3);
end;

function PointPath(const Points: TArray<TPointF>; Width, Height: Integer;
  Closed: Boolean): TIlluminationPath;
var
  Pixels, Tangents: TArray<TPointF>;
  Output: TList<TPointF>;
  A, B, C1, C2, P: TPointF;
  I, J, K, N, Segments, Steps: Integer;
  T, U, L: Single;
begin
  Result := Default(TIlluminationPath);
  N := Length(Points);
  if N < 2 then Exit;
  Result.Closed := Closed and (N >= 3);
  SetLength(Pixels, N);
  SetLength(Tangents, N);
  for I := 0 to N - 1 do Pixels[I] := PixelPoint(Points[I], Width, Height);
  for I := 0 to N - 1 do
  begin
    if not Result.Closed and ((I = 0) or (I = N-1)) then Continue;
    A := Pixels[I] - Pixels[(I+N-1) mod N];
    B := Pixels[(I+1) mod N] - Pixels[I];
    // 進行方向が60度以上変わる頂点は両側の制御点を頂点に置く。
    if A.DotProduct(B) > 0.5 * A.Length * B.Length then
      Tangents[I] := (A + B).Normalize * (Min(A.Length, B.Length) / 3);
  end;
  Segments := N - 1 + Ord(Result.Closed);
  Output := TList<TPointF>.Create;
  try
    Output.Add(Points[0]);
    for I := 0 to Segments - 1 do
    begin
      J := (I+1) mod N;
      A := Pixels[I];
      B := Pixels[J];
      C1 := A + Tangents[I];
      C2 := B - Tangents[J];
      L := (B - A).Length;
      if (SegmentDistance(C1, A, B) < 0.4) and
        (SegmentDistance(C2, A, B) < 0.4) then Steps := 1
      else Steps := EnsureRange(Ceil(L / 8), 3, 24);
      Steps := Min(Steps, Max(1, (MaxPathPoints - Output.Count) div (Segments - I)));
      for K := 1 to Steps do
      begin
        if K = Steps then
        begin
          if J <> 0 then Output.Add(Points[J]);
          Continue;
        end;
        T := K / Steps;
        U := 1-T;
        P := A*(U*U*U) + C1*(3*U*U*T) + C2*(3*U*T*T) + B*(T*T*T);
        Output.Add(PointF(EnsureRange(P.X / Width, 0.0, 1.0),
          EnsureRange(P.Y / Height, 0.0, 1.0)));
      end;
    end;
    Result.Points := Output.ToArray;
  finally
    Output.Free;
  end;
end;

end.
