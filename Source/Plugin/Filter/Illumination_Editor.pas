unit Illumination_Editor;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 背景を見ながら軌跡を編集する VCL フォーム。閉じる時に変更を呼出側へ返す。

interface

uses Winapi.Windows, Illumination_Paths, Illumination_Capture;

// Preview から表示を作り、閉じる時に確定した軌跡を返す。ホストへの保存は呼出側が行う。
procedure EditIlluminationPaths(OwnerWindow: HWND; const Preview: TIlluminationPreview;
  var Paths: TIlluminationPaths);

implementation

uses System.Classes, System.Types, System.Math, System.SysUtils,
  System.Generics.Collections, Vcl.Controls, Vcl.StdCtrls, Vcl.ExtCtrls,
  Vcl.Forms, Vcl.Graphics, Vcl.Dialogs, Vcl.Menus, Vcl.Buttons, System.UITypes,
  Winapi.Dwmapi;

const
  MaxUndo = 40;
  MaxPickedPoints = 1024;
  MaxFreehandPoints = 4096;
  SelectionDragThreshold = 4;
  WorkspaceColor = TColor($1F1A16);
  StatusColor = TColor($26211D);
  MenuColor = TColor($302B26);
  MenuSelection = TColor($544237);
  MenuSeparator = TColor($49423C);
  ActiveToolColor = TColor($A86019);
  ActiveToolBorder = TColor($FFC078);
  TextColor = TColor($F1EBE4);
  SecondaryTextColor = TColor($BEB3A9);
  DisabledTextColor = TColor($8A837B);
  HighlightColor = TColor($EBCA81);
  PathColor = TColor($E5D86B);
  SelectedPathColor = TColor($70ACFF);

type
  TPathTool = (ptFreehand, ptPoints, ptSelect);
  TPathCommand = (pcFinish, pcClose, pcDelete, pcUndo, pcClear, pcFit);
  TPathIndex = 0..MaxPathCount-1;
  TPathSelection = set of TPathIndex;

const
  ToolNames: array[TPathTool] of string = ('自由線描画', '点指定描画', '選択');
  ToolKeys: array[TPathTool] of Word = (Ord('F'), Ord('P'), Ord('S'));
  CommandNames: array[TPathCommand] of string = ('軌跡を追加', '閉じた軌跡にする',
    '選択した軌跡を削除', '元に戻す', '全消去', '全体を表示');
  CommandCaptions: array[TPathCommand] of string = ('軌跡を追加', '軌跡を閉じる',
    '選択を削除', '元に戻す', '全消去', '全体を表示');
  CommandWidths: array[TPathCommand] of Integer = (80, 88, 80, 64, 56, 80);

type
  TUndoState = record
    // 確定軌跡は編集時に配列を取り替えるため、履歴との共有中は要素を書き換えない。
    Paths: TIlluminationPaths;
    Pending: TArray<TPointF>;
    DraftTool: TPathTool;
  end;

  TPathCanvas = class(TCustomControl)
  private
    FPaths: TIlluminationPaths;
    FUndo: TList<TUndoState>;
    FPending: TList<TPointF>;
    FBitmap: TBitmap;
    FImageWidth, FImageHeight: Integer;
    FTool: TPathTool;
    FSelection: TPathSelection;
    FFreeDrawing, FPanning, FSelecting: Boolean;
    FSelectOrigin, FSelectCurrent: TPoint;
    FLastMouse: TPoint;
    FPan: TPointF;
    FZoom: Single;
    FOnChange: TNotifyEvent;
    function ImageRect: TRectF;
    function ImagePoint(const Position: TPoint): TPointF;
    function ScreenPoint(const P: TPointF; const View: TRectF): TPoint;
    function CanCloseAt(const Position: TPoint): Boolean;
    function FindPathAt(const Position: TPointF): Integer;
    function SelectionRect: TRect;
    function IsSelectionDrag: Boolean;
    function SelectionCount: Integer;
    procedure FinishSelection;
    procedure UpdateCursor;
    procedure AddSample(const Position: TPoint; MinDistance: Single);
    procedure Remember(KeepDraft: Boolean);
    procedure RefreshEditor;
    procedure DrawChecker(const Dest: TRect);
    procedure DrawPath(const Points: TArray<TPointF>; const View: TRectF;
      Closed: Boolean; Color: TColor);
    procedure DrawPoints(const Points: TArray<TPointF>; const View: TRectF; Color: TColor);
  protected
    procedure Paint; override;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X,Y: Integer); override;
    procedure MouseMove(Shift: TShiftState; X,Y: Integer); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; X,Y: Integer); override;
    procedure DoExit; override;
    function DoMouseWheel(Shift: TShiftState; WheelDelta: Integer;
      MousePos: TPoint): Boolean; override;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    // 入力プレビューを自前の DIB に写し、正規化座標を論理寸法に対応付ける。
    procedure Load(const Preview: TIlluminationPreview; const Paths: TIlluminationPaths);
    // 表示位置と倍率を戻す。軌跡の座標は表示変換から独立する。
    procedure ResetView;
    procedure SetTool(Value: TPathTool);
    function AddPaths(const Paths: TIlluminationPaths): Boolean;
    // 入力中の点を補間して独立した軌跡に変換し、確定できた時だけ下書きを消す。
    function CommitDraft(Closed: Boolean): Boolean;
    procedure DeleteSelected;
    procedure Undo;
    procedure Clear;
    property Paths: TIlluminationPaths read FPaths;
  end;

  TPathToolbarButton = class(TSpeedButton)
  private
    FToolIcon, FActiveTool: Boolean;
    procedure DrawToolIcon;
  protected
    procedure Paint; override;
  public
    procedure SetActiveTool(Value: Boolean);
  end;

  TPathEditor = class(TForm)
  private
    FOwnerWindow: HWND;
    FCanvas: TPathCanvas;
    FMenu: TPopupMenu;
    FMenuBrush: HBRUSH;
    FTools: array[TPathTool] of TMenuItem;
    FCommands: array[TPathCommand] of TMenuItem;
    FToolButtons: array[TPathTool] of TPathToolbarButton;
    FCommandButtons: array[TPathCommand] of TPathToolbarButton;
    FHint, FStatus: TLabel;
    function AddMenuItem(Parent: TMenuItem; const Name: string;
      Click: TNotifyEvent = nil): TMenuItem;
    procedure BuildMenu;
    procedure BuildToolbar;
    procedure MenuOpening(Sender: TObject);
    procedure MeasureMenuItem(Sender: TObject; ACanvas: TCanvas; var Width, Height: Integer);
    procedure DrawMenuItem(Sender: TObject; ACanvas: TCanvas; ARect: TRect;
      State: TOwnerDrawState);
    procedure ModeChanged(Sender: TObject);
    procedure StateChanged(Sender: TObject);
    procedure CommandClicked(Sender: TObject);
    procedure EditorKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure EditorCloseQuery(Sender: TObject; var CanClose: Boolean);
  protected
    procedure CreateParams(var Params: TCreateParams); override;
    procedure CreateWnd; override;
  public
    destructor Destroy; override;
    constructor CreateEditor(OwnerWindow: HWND; const Preview: TIlluminationPreview;
      const Paths: TIlluminationPaths);
  end;

constructor TPathCanvas.Create(AOwner: TComponent);
begin
  inherited;
  Align := alClient;
  ControlStyle := ControlStyle + [csOpaque, csCaptureMouse];
  DoubleBuffered := True;
  TabStop := True;
  Cursor := crCross;
  FZoom := 1;
  FUndo := TList<TUndoState>.Create;
  FPending := TList<TPointF>.Create;
  FBitmap := TBitmap.Create;
end;

destructor TPathCanvas.Destroy;
begin
  FBitmap.Free;
  FPending.Free;
  FUndo.Free;
  inherited;
end;

procedure TPathCanvas.Load(const Preview: TIlluminationPreview;
  const Paths: TIlluminationPaths);
var
  X, Y, RowBytes: Integer;
  Source: PByte;
  Destination: PRGBQuad;
begin
  FPaths := Copy(Paths);
  FImageWidth := Preview.CanvasWidth;
  FImageHeight := Preview.CanvasHeight;
  if (FImageWidth <= 0) or (FImageHeight <= 0) then
  begin
    FImageWidth := 1920;
    FImageHeight := 1080;
  end;
  if (Preview.Width <= 0) or (Preview.Height <= 0) or
    (Length(Preview.Pixels) <> NativeInt(Preview.Width) * Preview.Height * 4) then Exit;
  FBitmap.PixelFormat := pf32bit;
  FBitmap.SetSize(Preview.Width, Preview.Height);
  FBitmap.AlphaFormat := afPremultiplied;
  RowBytes := Preview.Width * 4;
  for Y := 0 to Preview.Height-1 do
  begin
    Destination := FBitmap.ScanLine[Y];
    Source := @Preview.Pixels[Y*RowBytes];
    for X := 0 to Preview.Width-1 do
    begin
      Destination^.rgbBlue := Source[2];
      Destination^.rgbGreen := Source[1];
      Destination^.rgbRed := Source[0];
      Destination^.rgbReserved := Source[3];
      Inc(Destination);
      Inc(Source, 4);
    end;
  end;
end;

procedure TPathCanvas.RefreshEditor;
begin
  Invalidate;
  if Assigned(FOnChange) then FOnChange(Self);
end;

function TPathCanvas.ImageRect: TRectF;
var Scale, W, H, X, Y: Single;
begin
  Scale := Min(Max(1, ClientWidth-36) / FImageWidth,
    Max(1, ClientHeight-36) / FImageHeight) * FZoom;
  W := FImageWidth * Scale;
  H := FImageHeight * Scale;
  X := (ClientWidth-W)*0.5 + FPan.X;
  Y := (ClientHeight-H)*0.5 + FPan.Y;
  Result := RectF(X,Y,X+W,Y+H);
end;

function TPathCanvas.ScreenPoint(const P: TPointF; const View: TRectF): TPoint;
begin
  Result := Point(Round(View.Left + P.X*View.Width), Round(View.Top + P.Y*View.Height));
end;

function TPathCanvas.ImagePoint(const Position: TPoint): TPointF;
var View: TRectF;
begin
  View := ImageRect;
  Result := PointF(EnsureRange((Position.X-View.Left)/View.Width, 0.0, 1.0),
    EnsureRange((Position.Y-View.Top)/View.Height, 0.0, 1.0));
end;

procedure TPathCanvas.ResetView;
begin
  FZoom := 1;
  FPan := PointF(0,0);
  RefreshEditor;
end;

procedure TPathCanvas.DrawChecker(const Dest: TRect);
const Cell = 16;
var
  VisibleArea: TRect;
  FirstX, FirstY, X, Y: Integer;
begin
  if not IntersectRect(VisibleArea, Dest, ClientRect) then Exit;
  Canvas.Brush.Color := TColor($342E29);
  Canvas.FillRect(VisibleArea);
  Canvas.Brush.Color := TColor($413A33);
  FirstX := (VisibleArea.Left - Dest.Left) div Cell;
  FirstY := (VisibleArea.Top - Dest.Top) div Cell;
  for Y := FirstY to (VisibleArea.Bottom - Dest.Top - 1) div Cell do
    for X := FirstX to (VisibleArea.Right - Dest.Left - 1) div Cell do
      if Odd(X+Y) then
        Canvas.FillRect(Rect(Max(VisibleArea.Left, Dest.Left+X*Cell),
          Max(VisibleArea.Top, Dest.Top+Y*Cell),
          Min(VisibleArea.Right, Dest.Left+(X+1)*Cell),
          Min(VisibleArea.Bottom, Dest.Top+(Y+1)*Cell)));
end;

procedure TPathCanvas.DrawPath(const Points: TArray<TPointF>; const View: TRectF;
  Closed: Boolean; Color: TColor);
var
  ScreenPoints: TArray<TPoint>;
  I: Integer;
begin
  if Length(Points) = 0 then Exit;
  SetLength(ScreenPoints, Length(Points)+Ord(Closed));
  for I := 0 to High(Points) do ScreenPoints[I] := ScreenPoint(Points[I], View);
  if Closed then ScreenPoints[High(ScreenPoints)] := ScreenPoints[0];
  if Length(ScreenPoints) > 1 then
  begin
    Canvas.Pen.Style := psSolid;
    Canvas.Pen.Color := TColor($191919);
    Canvas.Pen.Width := 4;
    Canvas.Polyline(ScreenPoints);
    Canvas.Pen.Color := Color;
    Canvas.Pen.Width := 2;
    Canvas.Polyline(ScreenPoints);
  end;
end;

procedure TPathCanvas.DrawPoints(const Points: TArray<TPointF>; const View: TRectF;
  Color: TColor);
var
  P: TPointF;
  S: TPoint;
begin
  Canvas.Pen.Width := 1;
  Canvas.Pen.Color := TColor($191919);
  Canvas.Brush.Color := Color;
  for P in Points do
  begin
    S := ScreenPoint(P, View);
    Canvas.Ellipse(S.X-3,S.Y-3,S.X+4,S.Y+4);
  end;
end;

procedure TPathCanvas.Paint;
var
  View: TRectF;
  Dest: TRect;
  Blend: BLENDFUNCTION;
  I: Integer;
  Draft: TIlluminationPath;
  Points: TArray<TPointF>;
begin
  Canvas.Brush.Color := WorkspaceColor;
  Canvas.FillRect(ClientRect);
  if FImageWidth <= 0 then Exit;
  View := ImageRect;
  Dest := Rect(Round(View.Left), Round(View.Top), Round(View.Right), Round(View.Bottom));
  DrawChecker(Dest);
  if not FBitmap.Empty and (Dest.Width > 0) and (Dest.Height > 0) then
  begin
    Blend.BlendOp := AC_SRC_OVER;
    Blend.BlendFlags := 0;
    Blend.SourceConstantAlpha := 255;
    Blend.AlphaFormat := AC_SRC_ALPHA;
    Winapi.Windows.AlphaBlend(Canvas.Handle, Dest.Left, Dest.Top, Dest.Width, Dest.Height,
      FBitmap.Canvas.Handle, 0, 0, FBitmap.Width, FBitmap.Height, Blend);
  end;
  for I := 0 to High(FPaths) do
    if not (I in FSelection) then
      DrawPath(FPaths[I].Points, View, FPaths[I].Closed, PathColor);
  for I := 0 to High(FPaths) do
    if I in FSelection then
      DrawPath(FPaths[I].Points, View, FPaths[I].Closed, SelectedPathColor);
  Points := FPending.ToArray;
  if FTool = ptPoints then
  begin
    if Length(Points) > 1 then
    begin
      Draft := PointPath(Points, FImageWidth, FImageHeight, False);
      DrawPath(Draft.Points, View, False, TColor($6FCBFF));
    end;
    DrawPoints(Points, View, TColor($6FCBFF));
  end
  else
    DrawPath(Points, View, False, TColor($6FCBFF));
  if FSelecting and IsSelectionDrag then
  begin
    Dest := SelectionRect;
    Canvas.Brush.Style := bsClear;
    Canvas.Pen.Width := 1;
    Canvas.Pen.Style := psSolid;
    Canvas.Pen.Color := WorkspaceColor;
    Canvas.Rectangle(Dest.Left-1, Dest.Top-1, Dest.Right+2, Dest.Bottom+2);
    Canvas.Pen.Style := psDash;
    Canvas.Pen.Color := HighlightColor;
    Canvas.Rectangle(Dest.Left, Dest.Top, Dest.Right+1, Dest.Bottom+1);
    Canvas.Pen.Style := psSolid;
    Canvas.Brush.Style := bsSolid;
  end;
end;

function TPathCanvas.DoMouseWheel(Shift: TShiftState; WheelDelta: Integer;
  MousePos: TPoint): Boolean;
var
  At: TPoint;
  View: TRectF;
  Rel: TPointF;
  NewZoom: Single;
begin
  At := ScreenToClient(MousePos);
  Result := PtInRect(ClientRect, At) and (FImageWidth > 0);
  if not Result or FSelecting then Exit;
  View := ImageRect;
  Rel := PointF((At.X-View.Left)/View.Width, (At.Y-View.Top)/View.Height);
  NewZoom := EnsureRange(FZoom*Power(1.2, WheelDelta/WHEEL_DELTA), 0.15, 24.0);
  if NewZoom = FZoom then Exit;
  FZoom := NewZoom;
  View := ImageRect;
  FPan := FPan + PointF(At.X-View.Left-Rel.X*View.Width,At.Y-View.Top-Rel.Y*View.Height);
  RefreshEditor;
end;

procedure TPathCanvas.UpdateCursor;
begin
  if FPanning then Cursor := crSizeAll
  else if FTool = ptSelect then Cursor := crArrow
  else Cursor := crCross;
end;

procedure TPathCanvas.SetTool(Value: TPathTool);
begin
  if (Value = FTool) or FFreeDrawing or FPanning or FSelecting then Exit;
  if (FPending.Count > 1) and not CommitDraft(False) then Exit;
  FPending.Clear;
  FSelection := [];
  FTool := Value;
  UpdateCursor;
  RefreshEditor;
end;

function TPathCanvas.FindPathAt(const Position: TPointF): Integer;
var
  View: TRectF;
  Path: TIlluminationPath;
  A, B: TPointF;
  I, J, PointCount: Integer;
  Distance, Nearest: Single;
begin
  Result := -1;
  View := ImageRect;
  Nearest := ScaleValue(8);
  // 表示座標で判定し、線が重なったときは手前に描いた軌跡を選ぶ。
  for I := 0 to High(FPaths) do
  begin
    Path := FPaths[I];
    PointCount := Length(Path.Points);
    if PointCount < 2 then Continue;
    A := ScreenPoint(Path.Points[0], View);
    for J := 1 to PointCount - 1 + Ord(Path.Closed) do
    begin
      B := ScreenPoint(Path.Points[J mod PointCount], View);
      Distance := SegmentDistance(Position, A, B);
      if Distance <= Nearest then
      begin
        Nearest := Distance;
        Result := I;
      end;
      A := B;
    end;
  end;
end;

// 矩形を横切る線分も選択する。両端の座標が矩形の外でも交差し得る。
function SegmentIntersectsRect(const A, B: TPointF; const Area: TRect): Boolean;
var
  First, Last: Single;

  function ClipAxis(Origin, Delta, LowEdge, HighEdge: Single): Boolean;
  var FromEdge, ToEdge: Single;
  begin
    if Delta = 0 then Exit((Origin >= LowEdge) and (Origin <= HighEdge));
    FromEdge := (LowEdge-Origin) / Delta;
    ToEdge := (HighEdge-Origin) / Delta;
    First := Max(First, Min(FromEdge, ToEdge));
    Last := Min(Last, Max(FromEdge, ToEdge));
    Result := First <= Last;
  end;

begin
  First := 0;
  Last := 1;
  Result := ClipAxis(A.X, B.X-A.X, Area.Left, Area.Right) and
    ClipAxis(A.Y, B.Y-A.Y, Area.Top, Area.Bottom);
end;

function TPathCanvas.SelectionRect: TRect;
begin
  Result := Rect(Min(FSelectOrigin.X, FSelectCurrent.X), Min(FSelectOrigin.Y, FSelectCurrent.Y),
    Max(FSelectOrigin.X, FSelectCurrent.X), Max(FSelectOrigin.Y, FSelectCurrent.Y));
end;

function TPathCanvas.IsSelectionDrag: Boolean;
begin
  Result := Max(Abs(FSelectOrigin.X-FSelectCurrent.X),
    Abs(FSelectOrigin.Y-FSelectCurrent.Y)) >= ScaleValue(SelectionDragThreshold);
end;

function TPathCanvas.SelectionCount: Integer;
var I: Integer;
begin
  Result := 0;
  for I := 0 to High(FPaths) do
    if I in FSelection then Inc(Result);
end;

procedure TPathCanvas.FinishSelection;
var
  Area: TRect;
  View: TRectF;
  Path: TIlluminationPath;
  A, B: TPointF;
  I, J, PointCount: Integer;
begin
  FSelection := [];
  if not IsSelectionDrag then
  begin
    I := FindPathAt(FSelectCurrent);
    if I >= 0 then Include(FSelection, I);
    Exit;
  end;

  Area := SelectionRect;
  View := ImageRect;
  for I := 0 to High(FPaths) do
  begin
    Path := FPaths[I];
    PointCount := Length(Path.Points);
    if PointCount < 2 then Continue;
    A := ScreenPoint(Path.Points[0], View);
    for J := 1 to PointCount-1+Ord(Path.Closed) do
    begin
      B := ScreenPoint(Path.Points[J mod PointCount], View);
      if SegmentIntersectsRect(A, B, Area) then
      begin
        Include(FSelection, I);
        Break;
      end;
      A := B;
    end;
  end;
end;

function TPathCanvas.CanCloseAt(const Position: TPoint): Boolean;
var
  Start: TPoint;
begin
  Result := False;
  if FPending.Count < 3 then Exit;
  Start := ScreenPoint(FPending[0], ImageRect);
  Result := Sqr(Position.X-Start.X) + Sqr(Position.Y-Start.Y) <= 9*9;
end;

procedure TPathCanvas.AddSample(const Position: TPoint; MinDistance: Single);
var
  P: TPointF;
  Prior: TPoint;
begin
  P := ImagePoint(Position);
  if FPending.Count > 0 then
  begin
    Prior := ScreenPoint(FPending.Last, ImageRect);
    if (P = FPending.Last) or
      (Sqr(Position.X-Prior.X) + Sqr(Position.Y-Prior.Y) < Sqr(MinDistance)) then Exit;
  end;
  FPending.Add(P);
end;

procedure TPathCanvas.MouseDown(Button: TMouseButton; Shift: TShiftState; X,Y: Integer);
begin
  inherited;
  if Button = mbMiddle then
  begin
    if FFreeDrawing or FSelecting then Exit;
    SetFocus;
    FPanning := True;
    FLastMouse := Point(X,Y);
    UpdateCursor;
    MouseCapture := True;
    Exit;
  end;
  if (Button <> mbLeft) or FPanning or FSelecting then Exit;
  SetFocus;
  if FTool = ptSelect then
  begin
    FSelectOrigin := Point(X,Y);
    FSelectCurrent := FSelectOrigin;
    FSelecting := True;
    MouseCapture := True;
    RefreshEditor;
    Exit;
  end;
  if not ImageRect.Contains(PointF(X,Y)) then Exit;
  if FTool = ptPoints then
  begin
    if CanCloseAt(Point(X,Y)) then CommitDraft(True)
    else if ssDouble in Shift then CommitDraft(False)
    else if FPending.Count < MaxPickedPoints then AddSample(Point(X,Y), 2);
  end
  else
  begin
    FFreeDrawing := True;
    FPending.Clear;
    AddSample(Point(X,Y), 0);
    MouseCapture := True;
  end;
  RefreshEditor;
end;

procedure TPathCanvas.MouseMove(Shift: TShiftState; X,Y: Integer);
begin
  inherited;
  if FSelecting then
  begin
    if ssLeft in Shift then
    begin
      FSelectCurrent := Point(X,Y);
      Invalidate;
    end
    else
    begin
      FSelecting := False;
      MouseCapture := False;
      RefreshEditor;
    end;
    Exit;
  end;
  if FPanning then
  begin
    if not (ssMiddle in Shift) then
    begin
      FPanning := False;
      UpdateCursor;
    end else
    begin
      FPan := FPan + PointF(X-FLastMouse.X,Y-FLastMouse.Y);
      FLastMouse := Point(X,Y);
    end;
    Invalidate;
  end else if FFreeDrawing and (ssLeft in Shift) and
    (FPending.Count < MaxFreehandPoints) then
  begin
    AddSample(Point(X,Y), 2.5);
    Invalidate;
  end;
end;

procedure TPathCanvas.MouseUp(Button: TMouseButton; Shift: TShiftState; X,Y: Integer);
var Closed: Boolean;
begin
  inherited;
  if FPanning and (Button = mbMiddle) then
  begin
    FPanning := False;
    MouseCapture := False;
    UpdateCursor;
  end;
  if FSelecting and (Button = mbLeft) then
  begin
    FSelecting := False;
    MouseCapture := False;
    FSelectCurrent := Point(X,Y);
    FinishSelection;
    RefreshEditor;
    Exit;
  end;
  if FFreeDrawing and (Button = mbLeft) then
  begin
    FFreeDrawing := False;
    MouseCapture := False;
    Closed := CanCloseAt(Point(X,Y));
    if not Closed and (FPending.Count < MaxFreehandPoints) then AddSample(Point(X,Y), 1);
    if not CommitDraft(Closed) then FPending.Clear;
    RefreshEditor;
  end;
end;

procedure TPathCanvas.DoExit;
begin
  FSelecting := False;
  if FFreeDrawing then
  begin
    FFreeDrawing := False;
    FPending.Clear;
  end;
  if FPanning then
  begin
    FPanning := False;
    UpdateCursor;
  end;
  MouseCapture := False;
  inherited;
  RefreshEditor;
end;

procedure TPathCanvas.Remember(KeepDraft: Boolean);
var State: TUndoState;
begin
  State.Paths := FPaths;
  if KeepDraft then
  begin
    State.Pending := FPending.ToArray;
    State.DraftTool := FTool;
  end;
  if FUndo.Count = MaxUndo then FUndo.Delete(0);
  FUndo.Add(State);
end;

function TPathCanvas.AddPaths(const Paths: TIlluminationPaths): Boolean;
var
  Path: TIlluminationPath;
  Count: Integer;
begin
  Result := False;
  if Length(Paths) = 0 then Exit;
  Count := 0;
  for Path in FPaths do Inc(Count, Length(Path.Points));
  for Path in Paths do Inc(Count, Length(Path.Points));
  if (Length(FPaths)+Length(Paths) > MaxPathCount) or (Count > MaxDocumentPoints) then
  begin
    MessageDlg('軌跡または座標の上限に達しました。', mtInformation, [mbOK], 0);
    Exit;
  end;
  Remember(False);
  FPaths := FPaths + Paths;
  Result := True;
end;

function TPathCanvas.CommitDraft(Closed: Boolean): Boolean;
var Path: TIlluminationPath;
begin
  Result := False;
  if FPending.Count < 2 then Exit;
  if FTool = ptPoints then Path := PointPath(FPending.ToArray, FImageWidth, FImageHeight, Closed)
  else Path := FreehandPath(FPending.ToArray, FImageWidth, FImageHeight, Closed);
  if Length(Path.Points) < 2 then Exit;
  Result := AddPaths(TIlluminationPaths.Create(Path));
  if Result then FPending.Clear;
  RefreshEditor;
end;

procedure TPathCanvas.DeleteSelected;
var
  Remaining: TIlluminationPaths;
  I, Count: Integer;
begin
  if (FSelection = []) or FSelecting then Exit;
  SetLength(Remaining, Length(FPaths));
  Count := 0;
  // 履歴側が保持する配列を変更せず、残る軌跡の順序を保つ。
  for I := 0 to High(FPaths) do
    if not (I in FSelection) then
    begin
      Remaining[Count] := FPaths[I];
      Inc(Count);
    end;
  SetLength(Remaining, Count);
  Remember(False);
  FPaths := Remaining;
  FSelection := [];
  RefreshEditor;
end;

procedure TPathCanvas.Undo;
var State: TUndoState;
begin
  if FPending.Count > 0 then FPending.Delete(FPending.Count-1)
  else if FUndo.Count > 0 then
  begin
    State := FUndo.Last;
    FUndo.Delete(FUndo.Count-1);
    FPaths := State.Paths;
    FSelection := [];
    if Length(State.Pending) > 0 then
    begin
      FPending.AddRange(State.Pending);
      FTool := State.DraftTool;
      UpdateCursor;
    end;
  end;
  RefreshEditor;
end;

procedure TPathCanvas.Clear;
begin
  if (Length(FPaths) = 0) and (FPending.Count = 0) then Exit;
  Remember(True);
  FPaths := nil;
  FSelection := [];
  FPending.Clear;
  RefreshEditor;
end;

procedure TPathToolbarButton.SetActiveTool(Value: Boolean);
begin
  if FActiveTool = Value then Exit;
  FActiveTool := Value;
  Invalidate;
end;

procedure TPathToolbarButton.DrawToolIcon;
var
  H, I: Integer;
  Center, Anchor: TPoint;
  Anchors: array[0..3] of TPoint;

  function At(X, Y: Integer): TPoint;
  begin
    Result := Point(Center.X + ScaleValue(X), Center.Y + ScaleValue(Y));
  end;

begin
  Center := Point(ClientWidth div 2, ClientHeight div 2);
  Canvas.Pen.Color := TextColor;
  Canvas.Pen.Width := ScaleValue(1);
  Canvas.Pen.Style := psSolid;
  Canvas.Brush.Style := bsClear;
  // MapRaku の波線・節点付き折れ線・ポインターを参考に、サイズに合わせて描く。
  case TPathTool(Tag) of
    ptFreehand:
      Canvas.PolyBezier([At(-11, 4), At(-7, -8), At(-3, -8), At(0, 0),
        At(3, 8), At(7, 8), At(11, -4)]);
    ptPoints:
      begin
        Anchors[0] := At(-10, 6);
        Anchors[1] := At(-4, -6);
        Anchors[2] := At(4, 5);
        Anchors[3] := At(10, -4);
        Canvas.Polyline(Anchors);
        Canvas.Brush.Style := bsSolid;
        Canvas.Brush.Color := TextColor;
        H := ScaleValue(2);
        for I := Low(Anchors) to High(Anchors) do
        begin
          Anchor := Anchors[I];
          Canvas.FillRect(Rect(Anchor.X-H, Anchor.Y-H, Anchor.X+H, Anchor.Y+H));
        end;
      end;
    ptSelect:
      Canvas.Polyline([At(-6, -9), At(8, 2), At(1, 3), At(5, 9),
        At(2, 11), At(-2, 5), At(-6, 8), At(-6, -9)]);
  end;
end;

procedure TPathToolbarButton.Paint;
var Bounds: TRect;
begin
  Bounds := ClientRect;
  Canvas.Brush.Style := bsSolid;
  Canvas.Brush.Color := StatusColor;
  Canvas.FillRect(Bounds);

  Canvas.Pen.Style := psSolid;
  Canvas.Pen.Width := ScaleValue(1);
  Canvas.Pen.Color := MenuSeparator;
  Canvas.Brush.Color := StatusColor;
  if FActiveTool then
  begin
    Canvas.Pen.Color := ActiveToolBorder;
    Canvas.Brush.Color := ActiveToolColor;
  end
  else if MouseInControl and Enabled then
    Canvas.Brush.Color := MenuSelection
  else if Enabled then
    Canvas.Brush.Color := MenuColor;
  Canvas.RoundRect(Bounds.Left, Bounds.Top, Bounds.Right, Bounds.Bottom,
    ScaleValue(5), ScaleValue(5));

  if FToolIcon then
    DrawToolIcon
  else
  begin
    Canvas.Font.Assign(Font);
    if Enabled then Canvas.Font.Color := TextColor
    else Canvas.Font.Color := DisabledTextColor;
    Canvas.Brush.Style := bsClear;
    InflateRect(Bounds, -ScaleValue(4), 0);
    DrawText(Canvas.Handle, PChar(Caption), Length(Caption), Bounds,
      DT_CENTER or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX or DT_END_ELLIPSIS);
  end;
end;

constructor TPathEditor.CreateEditor(OwnerWindow: HWND;
  const Preview: TIlluminationPreview; const Paths: TIlluminationPaths);
var
  StatusBar: TPanel;
begin
  FOwnerWindow := OwnerWindow;
  inherited CreateNew(nil);
  Caption := 'イルミネーション - 軌跡の設定';
  Position := poScreenCenter;
  Constraints.MinWidth := 790;
  Constraints.MinHeight := 440;
  ClientWidth := 1000;
  ClientHeight := 680;
  StyleElements := [];
  Color := WorkspaceColor;
  Font.Name := 'Yu Gothic UI';
  Font.Size := 9;
  Font.Color := TextColor;
  KeyPreview := True;
  OnKeyDown := EditorKeyDown;
  OnCloseQuery := EditorCloseQuery;

  StatusBar := TPanel.Create(Self);
  StatusBar.Parent := Self;
  StatusBar.Align := alBottom;
  StatusBar.Height := 30;
  StatusBar.BevelOuter := bvNone;
  StatusBar.ParentBackground := False;
  StatusBar.StyleElements := [];
  StatusBar.Color := StatusColor;

  FStatus := TLabel.Create(Self);
  FStatus.Parent := StatusBar;
  FStatus.AlignWithMargins := True;
  FStatus.Margins.SetBounds(12,0,12,0);
  FStatus.Align := alRight;
  FStatus.Layout := tlCenter;
  FStatus.StyleElements := [];
  FStatus.Font.Color := TextColor;

  FHint := TLabel.Create(Self);
  FHint.Parent := StatusBar;
  FHint.AlignWithMargins := True;
  FHint.Margins.SetBounds(12,0,0,0);
  FHint.Align := alClient;
  FHint.Layout := tlCenter;
  FHint.StyleElements := [];
  FHint.Font.Color := SecondaryTextColor;

  FCanvas := TPathCanvas.Create(Self);
  FCanvas.Parent := Self;
  FCanvas.Load(Preview, Paths);
  BuildMenu;
  BuildToolbar;
  FCanvas.FOnChange := StateChanged;
  PopupMenu := FMenu;
  FCanvas.PopupMenu := FMenu;
  ActiveControl := FCanvas;
  StateChanged(Self);
end;

destructor TPathEditor.Destroy;
begin
  FMenu.Free;
  if FMenuBrush <> 0 then DeleteObject(FMenuBrush);
  inherited;
end;

procedure TPathEditor.CreateParams(var Params: TCreateParams);
begin
  inherited;
  if FOwnerWindow <> 0 then Params.WndParent := FOwnerWindow;
end;

procedure TPathEditor.CreateWnd;
var
  Dark: BOOL;
  CaptionColor, CaptionTextColor, BorderColor: COLORREF;
begin
  inherited;
  Dark := True;
  CaptionColor := ColorToRGB(StatusColor);
  CaptionTextColor := ColorToRGB(TextColor);
  BorderColor := ColorToRGB(MenuSeparator);
  DwmSetWindowAttribute(Handle, DWMWA_USE_IMMERSIVE_DARK_MODE, @Dark, SizeOf(Dark));
  DwmSetWindowAttribute(Handle, DWMWA_CAPTION_COLOR, @CaptionColor, SizeOf(CaptionColor));
  DwmSetWindowAttribute(Handle, DWMWA_TEXT_COLOR, @CaptionTextColor, SizeOf(CaptionTextColor));
  DwmSetWindowAttribute(Handle, DWMWA_BORDER_COLOR, @BorderColor, SizeOf(BorderColor));
end;

function TPathEditor.AddMenuItem(Parent: TMenuItem; const Name: string;
  Click: TNotifyEvent): TMenuItem;
begin
  Result := TMenuItem.Create(FMenu);
  Result.Caption := Name;
  Result.OnClick := Click;
  Result.OnMeasureItem := MeasureMenuItem;
  Result.OnAdvancedDrawItem := DrawMenuItem;
  Parent.Add(Result);
end;

procedure TPathEditor.BuildMenu;
var
  Root: TMenuItem;
  Tool: TPathTool;
  Command: TPathCommand;
begin
  FMenu := TPopupMenu.Create(Self);
  FMenu.OwnerDraw := True;
  FMenu.AutoHotkeys := maManual;
  FMenu.OnPopup := MenuOpening;
  FMenuBrush := CreateSolidBrush(ColorToRGB(MenuColor));
  Root := FMenu.Items;

  for Tool := Low(TPathTool) to High(TPathTool) do
  begin
    FTools[Tool] := AddMenuItem(Root, ToolNames[Tool], ModeChanged);
    FTools[Tool].Tag := Ord(Tool);
    FTools[Tool].ShortCut := Vcl.Menus.ShortCut(ToolKeys[Tool], []);
  end;
  for Command := Low(TPathCommand) to High(TPathCommand) do
  begin
    if Command in [pcFinish, pcDelete] then AddMenuItem(Root, '-');
    FCommands[Command] := AddMenuItem(Root, CommandNames[Command], CommandClicked);
    FCommands[Command].Tag := Ord(Command);
  end;
  FCommands[pcFinish].ShortCut := Vcl.Menus.ShortCut(VK_RETURN, []);
  FCommands[pcDelete].ShortCut := Vcl.Menus.ShortCut(VK_DELETE, []);
  FCommands[pcUndo].ShortCut := Vcl.Menus.ShortCut(Ord('Z'), [ssCtrl]);
end;

procedure TPathEditor.BuildToolbar;
var
  Toolbar: TPanel;
  X: Integer;
  Tool: TPathTool;
  Command: TPathCommand;

  function AddButton(Item: TMenuItem; const ButtonText: string;
    ButtonWidth: Integer; IsTool: Boolean): TPathToolbarButton;
  begin
    Result := TPathToolbarButton.Create(Self);
    Result.Parent := Toolbar;
    Result.SetBounds(X, 5, ButtonWidth, 30);
    Result.Tag := Item.Tag;
    Result.FToolIcon := IsTool;
    Result.Flat := True;
    Result.Caption := ButtonText;
    Result.Hint := Item.Caption;
    if Item.ShortCut <> 0 then
      Result.Hint := Result.Hint + ' (' + ShortCutToText(Item.ShortCut) + ')';
    Result.ShowHint := True;
    Result.OnClick := Item.OnClick;
    Inc(X, ButtonWidth+4);
  end;

begin
  Toolbar := TPanel.Create(Self);
  Toolbar.Parent := Self;
  Toolbar.Align := alTop;
  Toolbar.Height := 40;
  Toolbar.BevelOuter := bvNone;
  Toolbar.ParentBackground := False;
  Toolbar.StyleElements := [];
  Toolbar.Color := StatusColor;

  X := 10;
  for Tool := Low(TPathTool) to High(TPathTool) do
    FToolButtons[Tool] := AddButton(FTools[Tool], ToolNames[Tool], 34, True);
  Inc(X, 8);
  for Command := Low(TPathCommand) to High(TPathCommand) do
  begin
    if Command in [pcDelete, pcFit] then Inc(X, 4);
    FCommandButtons[Command] := AddButton(FCommands[Command],
      CommandCaptions[Command], CommandWidths[Command], False);
  end;
end;

procedure TPathEditor.MenuOpening(Sender: TObject);
var Info: TMenuInfo;
begin
  Info := Default(TMenuInfo);
  Info.cbSize := SizeOf(Info);
  Info.fMask := MIM_BACKGROUND or MIM_APPLYTOSUBMENUS;
  Info.hbrBack := FMenuBrush;
  SetMenuInfo(FMenu.Handle, Info);
end;

procedure TPathEditor.MeasureMenuItem(Sender: TObject; ACanvas: TCanvas;
  var Width, Height: Integer);
var
  Item: TMenuItem;
begin
  Item := TMenuItem(Sender);
  if Item.IsLine then
  begin
    Width := 0;
    Height := ScaleValue(9);
    Exit;
  end;
  ACanvas.Font.Assign(Font);
  Width := ACanvas.TextWidth(Item.Caption) + ScaleValue(45);
  if Item.ShortCut <> 0 then
    Inc(Width, ScaleValue(24) + ACanvas.TextWidth(ShortCutToText(Item.ShortCut)));
  Height := Max(ScaleValue(26), ACanvas.TextHeight(Item.Caption) + ScaleValue(8));
end;

procedure TPathEditor.DrawMenuItem(Sender: TObject; ACanvas: TCanvas; ARect: TRect;
  State: TOwnerDrawState);
var
  Item: TMenuItem;
  TextRect: TRect;
  MiddleY, X: Integer;
  CaptionText: string;
begin
  Item := TMenuItem(Sender);
  ACanvas.Brush.Style := bsSolid;
  ACanvas.Brush.Color := MenuColor;
  if (odSelected in State) and Item.Enabled then ACanvas.Brush.Color := MenuSelection;
  ACanvas.FillRect(ARect);
  MiddleY := (ARect.Top + ARect.Bottom) div 2;
  if Item.IsLine then
  begin
    ACanvas.Pen.Color := MenuSeparator;
    ACanvas.MoveTo(ARect.Left + ScaleValue(10), MiddleY);
    ACanvas.LineTo(ARect.Right - ScaleValue(10), MiddleY);
    Exit;
  end;
  ACanvas.Font.Assign(Font);
  if Item.Enabled then ACanvas.Font.Color := TextColor
  else ACanvas.Font.Color := DisabledTextColor;
  ACanvas.Brush.Style := bsClear;
  TextRect := ARect;
  Inc(TextRect.Left, ScaleValue(27));
  Dec(TextRect.Right, ScaleValue(16));
  CaptionText := Item.Caption;
  DrawText(ACanvas.Handle, PChar(CaptionText), Length(CaptionText), TextRect,
    DT_LEFT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX);
  if Item.ShortCut <> 0 then
  begin
    if Item.Enabled then ACanvas.Font.Color := SecondaryTextColor;
    CaptionText := ShortCutToText(Item.ShortCut);
    DrawText(ACanvas.Handle, PChar(CaptionText), Length(CaptionText), TextRect,
      DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX);
  end;
  if Item.Checked then
  begin
    ACanvas.Pen.Color := HighlightColor;
    ACanvas.Pen.Width := Max(1, ScaleValue(2));
    X := ARect.Left + ScaleValue(10);
    ACanvas.Polyline([Point(X, MiddleY), Point(X + ScaleValue(3), MiddleY + ScaleValue(3)),
      Point(X + ScaleValue(9), MiddleY - ScaleValue(4))]);
    ACanvas.Pen.Width := 1;
  end;
  if Item.Count > 0 then
  begin
    ACanvas.Pen.Color := SecondaryTextColor;
    X := ARect.Right - ScaleValue(15);
    ACanvas.Polyline([Point(X, MiddleY - ScaleValue(4)), Point(X + ScaleValue(4), MiddleY),
      Point(X, MiddleY + ScaleValue(4))]);
  end;
end;

procedure TPathEditor.ModeChanged(Sender: TObject);
begin
  FCanvas.SetTool(TPathTool(TComponent(Sender).Tag));
end;

procedure TPathEditor.StateChanged(Sender: TObject);
var
  Tool: TPathTool;
  Command: TPathCommand;
  PointCount: Integer;
  Status: string;
begin
  PointCount := FCanvas.FPending.Count;
  for Tool := Low(TPathTool) to High(TPathTool) do
  begin
    FTools[Tool].Checked := FCanvas.FTool = Tool;
    FToolButtons[Tool].SetActiveTool(FTools[Tool].Checked);
  end;
  FCommands[pcFinish].Enabled := (FCanvas.FTool = ptPoints) and (PointCount >= 2);
  FCommands[pcClose].Enabled := (FCanvas.FTool = ptPoints) and (PointCount >= 3);
  FCommands[pcDelete].Enabled := (FCanvas.FSelection <> []) and not FCanvas.FSelecting;
  FCommands[pcUndo].Enabled := (FCanvas.FUndo.Count > 0) or (PointCount > 0);
  FCommands[pcClear].Enabled := (Length(FCanvas.Paths) > 0) or (PointCount > 0);
  for Command := Low(TPathCommand) to High(TPathCommand) do
    FCommandButtons[Command].Enabled := FCommands[Command].Enabled;

  if FCanvas.FTool = ptSelect then
  begin
    FHint.Caption := 'クリックかドラッグで選択　／　Delete で削除';
    Status := Format('選択 %d 本 / %d 本　%d%%',
      [FCanvas.SelectionCount, Length(FCanvas.Paths), Round(FCanvas.FZoom*100)]);
  end
  else
  begin
    FHint.Caption := 'ホイールで拡大縮小　／　中央ドラッグで移動　／　閉じると適用';
    Status := Format('%s　軌跡 %d 本　%d%%',
      [ToolNames[FCanvas.FTool], Length(FCanvas.Paths), Round(FCanvas.FZoom*100)]);
  end;
  if FCanvas.FBitmap.Empty then Status := Status + '　背景なし';
  FStatus.Caption := Status;
end;

procedure TPathEditor.CommandClicked(Sender: TObject);
var Command: TPathCommand;
begin
  Command := TPathCommand(TComponent(Sender).Tag);
  if not FCommands[Command].Enabled then Exit;
  case Command of
    pcFinish: FCanvas.CommitDraft(False);
    pcClose: FCanvas.CommitDraft(True);
    pcDelete: FCanvas.DeleteSelected;
    pcUndo: FCanvas.Undo;
    pcClear: FCanvas.Clear;
    pcFit: FCanvas.ResetView;
  end;
end;

procedure TPathEditor.EditorKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
var
  Pressed: TShortCut;
  Tool: TPathTool;
  Command: TPathCommand;
begin
  if FCanvas.FFreeDrawing or FCanvas.FPanning or FCanvas.FSelecting then Exit;
  Pressed := Vcl.Menus.ShortCut(Key, Shift * [ssShift, ssCtrl, ssAlt]);
  for Tool := Low(TPathTool) to High(TPathTool) do
    if Pressed = FTools[Tool].ShortCut then
    begin
      ModeChanged(FTools[Tool]);
      Key := 0;
      Exit;
    end;
  for Command := Low(TPathCommand) to High(TPathCommand) do
    if (FCommands[Command].ShortCut <> 0) and (Pressed = FCommands[Command].ShortCut) then
    begin
      CommandClicked(FCommands[Command]);
      Key := 0;
      Exit;
    end;
end;

procedure TPathEditor.EditorCloseQuery(Sender: TObject; var CanClose: Boolean);
begin
  CanClose := (FCanvas.FPending.Count < 2) or FCanvas.CommitDraft(False);
end;

procedure EditIlluminationPaths(OwnerWindow: HWND; const Preview: TIlluminationPreview;
  var Paths: TIlluminationPaths);
var Editor: TPathEditor;
begin
  Editor := TPathEditor.CreateEditor(OwnerWindow, Preview, Paths);
  try
    Editor.ShowModal;
    Paths := Editor.FCanvas.Paths;
  finally
    Editor.Free;
  end;
end;

end.
