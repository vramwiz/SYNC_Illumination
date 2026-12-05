unit Illumination_GPU;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// AviUtl2 の D3D11 デバイスで軌跡を描画する。画像の読み戻しは編集プレビューに限る。

interface

uses System.Types, Winapi.D3D11, Winapi.DXGIFormat, AviUtl2FilterTypes,
  Illumination_Paths, Illumination_Layout, Illumination_Capture;

type
  TIlluminationGPU = class
  private
    FDevice: ID3D11Device;
    FDeferred: ID3D11DeviceContext;
    FScreenVS, FWireVS, FBodyVS, FGlowVS: ID3D11VertexShader;
    FDimPS, FCapturePS, FWirePS, FBodyPS, FGlowPS, FCompositeGlowPS: ID3D11PixelShader;
    FLampLayout, FWireLayout: ID3D11InputLayout;
    FRaster: ID3D11RasterizerState;
    FSampler: ID3D11SamplerState;
    FDimBlend, FOverBlend, FGlowBlend: ID3D11BlendState;
    FConstants, FLamps, FWires: ID3D11Buffer;
    FLampCount, FWireCount, FWidth, FHeight, FLayoutPreset: Integer;
    FSpacing: Single;
    FLayoutDirty: Boolean;
    FWork: ID3D11Texture2D;
    FWorkTarget: ID3D11RenderTargetView;
    FWorkSource: ID3D11ShaderResourceView;
    FWorkWidth, FWorkHeight: Integer;
    FWorkFormat: DXGI_FORMAT;
    FGlowLayer: ID3D11Texture2D;
    FGlowTarget: ID3D11RenderTargetView;
    FGlowSource: ID3D11ShaderResourceView;
    FGlowWidth, FGlowHeight: Integer;
    FCapture: TIlluminationCapture;
    procedure SelectDevice(const Device: ID3D11Device);
    procedure MakePipeline;
    procedure MakeWorkTexture(Width, Height: Integer; Format: DXGI_FORMAT);
    procedure MakeGlowLayer(Width, Height: Integer);
    procedure UpdateLayout(const Paths: TIlluminationPaths;
      PresetIndex, Width, Height: Integer; Spacing: Single);
    procedure SetViewport(Width, Height: Integer);
    procedure DrawScreen(const Target: ID3D11RenderTargetView;
      const Shader: ID3D11PixelShader; const Blend: ID3D11BlendState);
    procedure DrawWire(const Target: ID3D11RenderTargetView);
    procedure DrawLamps(const Target: ID3D11RenderTargetView; Glow: Boolean);
  public
    constructor Create;
    destructor Destroy; override;
    // 保存済みの軌跡が更新された時に次回の頂点再生成を予約する。
    procedure InvalidateLayout;
    // 共有セッションのロック中に呼ぶ。ホスト所有画像は描画コールバック中だけ借用する。
    // PresetIndex が負の場合は、渡された手描きの Paths を使う。
    procedure Render(Video: PFILTER_PROC_VIDEO; const Paths: TIlluminationPaths;
      PresetIndex: Integer; const Settings: TIlluminationSettings;
      CaptureBackground: Boolean);
    // セッションの排他制御下で、呼出元所有のプレビューを返す。
    function CopyPreview(out Preview: TIlluminationPreview): Boolean;
  end;

implementation

uses System.Classes, System.Math, System.SysUtils, System.SyncObjs,
  Winapi.Windows, Winapi.D3DCommon, Winapi.D3DCompiler, Illumination_Presets;

const
  BlendFactor: TFourSingleArray = (0,0,0,0);

type
  TShader = (ScreenVS, WireVS, BodyVS, GlowVS, DimPS, CapturePS, WirePS, BodyPS,
    GlowPS, CompositeGlowPS);
  TVector = array[0..3] of Single;

  TConstants = record
    Canvas, Lamp, Timing, Modes, Wind, Preview: TVector;
    Colors: array[0..2] of TLightColor;
    WireColor: TLightColor;
  end;

const
  EntryNames: array[TShader] of PAnsiChar = (
    'ScreenVS','WireVS','BodyVS','GlowVS','DimPS','CapturePS','WirePS','BodyPS','GlowPS',
    'CompositeGlowPS');

var
  ShaderLock, SubmitLock: TCriticalSection;
  ShaderBytes: array[TShader] of ID3DBlob;

procedure Check(Code: HRESULT; const Operation: string);
begin
  if Code < 0 then
    raise EInvalidOp.CreateFmt('%s (D3D11: 0x%.8x)', [Operation, Cardinal(Code)]);
end;

procedure LoadShaders;
var
  Resource: TResourceStream;
  Source: TBytes;
  Shader: TShader;
  Profile: PAnsiChar;
  Errors: ID3DBlob;
  Code: HRESULT;
  MessageText: AnsiString;
begin
  ShaderLock.Acquire;
  try
    if ShaderBytes[High(TShader)] <> nil then Exit;
    Resource := TResourceStream.CreateFromID(HInstance, 101, RT_RCDATA);
    try
      SetLength(Source, Resource.Size);
      Resource.ReadBuffer(Source[0], Length(Source));
    finally
      Resource.Free;
    end;
    for Shader := Low(TShader) to High(TShader) do
    begin
      if ShaderBytes[Shader] <> nil then Continue;
      if Shader <= GlowVS then Profile := 'vs_5_0' else Profile := 'ps_5_0';
      Code := D3DCompile(@Source[0], Length(Source), 'Illumination.hlsl', nil, nil,
        EntryNames[Shader], Profile, D3DCOMPILE_OPTIMIZATION_LEVEL3,
        0, ShaderBytes[Shader], Errors);
      if (Code < 0) and (Errors <> nil) then
      begin
        SetString(MessageText, PAnsiChar(Errors.GetBufferPointer), Errors.GetBufferSize);
        raise EInvalidOp.Create(string(MessageText));
      end;
      Check(Code, 'D3DCompile');
    end;
  finally
    ShaderLock.Release;
  end;
end;

function ViewFormat(Format: DXGI_FORMAT): DXGI_FORMAT;
begin
  case Format of
    DXGI_FORMAT_R8G8B8A8_TYPELESS: Result := DXGI_FORMAT_R8G8B8A8_UNORM;
    DXGI_FORMAT_B8G8R8A8_TYPELESS: Result := DXGI_FORMAT_B8G8R8A8_UNORM;
    DXGI_FORMAT_R16G16B16A16_TYPELESS: Result := DXGI_FORMAT_R16G16B16A16_FLOAT;
    DXGI_FORMAT_R32G32B32A32_TYPELESS: Result := DXGI_FORMAT_R32G32B32A32_FLOAT;
  else
    Result := Format;
  end;
end;

function MakeTarget(const Device: ID3D11Device; const Texture: ID3D11Texture2D;
  Format: DXGI_FORMAT; out Target: ID3D11RenderTargetView): HRESULT;
var
  Desc: D3D11_RENDER_TARGET_VIEW_DESC;
begin
  Desc := Default(D3D11_RENDER_TARGET_VIEW_DESC);
  Desc.Format := ViewFormat(Format);
  Desc.ViewDimension := D3D11_RTV_DIMENSION_TEXTURE2D;
  Result := Device.CreateRenderTargetView(Texture, @Desc, Target);
end;

function MakeSource(const Device: ID3D11Device; const Texture: ID3D11Texture2D;
  Format: DXGI_FORMAT; out Source: ID3D11ShaderResourceView): HRESULT;
var
  Desc: D3D11_SHADER_RESOURCE_VIEW_DESC;
begin
  Desc := Default(D3D11_SHADER_RESOURCE_VIEW_DESC);
  Desc.Format := ViewFormat(Format);
  Desc.ViewDimension := D3D11_SRV_DIMENSION_TEXTURE2D;
  Desc.Texture2D.MipLevels := 1;
  Result := Device.CreateShaderResourceView(Texture, @Desc, Source);
end;

function MakeBlend(const Device: ID3D11Device;
  Source, Dest, SourceAlpha, DestAlpha: D3D11_BLEND): ID3D11BlendState;
var
  Desc: D3D11_BLEND_DESC;
begin
  Desc := Default(D3D11_BLEND_DESC);
  with Desc.RenderTarget[0] do
  begin
    BlendEnable := True;
    SrcBlend := Source;
    DestBlend := Dest;
    BlendOp := D3D11_BLEND_OP_ADD;
    SrcBlendAlpha := SourceAlpha;
    DestBlendAlpha := DestAlpha;
    BlendOpAlpha := D3D11_BLEND_OP_ADD;
    RenderTargetWriteMask := Ord(D3D11_COLOR_WRITE_ENABLE_ALL);
  end;
  Check(Device.CreateBlendState(Desc, Result), 'CreateBlendState');
end;

constructor TIlluminationGPU.Create;
begin
  inherited;
  FCapture := TIlluminationCapture.Create;
end;

destructor TIlluminationGPU.Destroy;
begin
  FCapture.Free;
  inherited;
end;

procedure TIlluminationGPU.SelectDevice(const Device: ID3D11Device);
begin
  if Device = FDevice then Exit;
  FConstants := nil;
  FWork := nil;
  FWorkTarget := nil;
  FWorkSource := nil;
  FGlowLayer := nil;
  FGlowTarget := nil;
  FGlowSource := nil;
  FLamps := nil;
  FWires := nil;
  FLayoutDirty := True;
  FDeferred := nil;
  FreeAndNil(FCapture);
  FCapture := TIlluminationCapture.Create;
  FDevice := Device;
end;

procedure TIlluminationGPU.MakePipeline;
var
  Decl: array[0..1] of D3D11_INPUT_ELEMENT_DESC;
  Raster: D3D11_RASTERIZER_DESC;
  Sampler: D3D11_SAMPLER_DESC;
  Buffer: D3D11_BUFFER_DESC;

  procedure MakeVS(Shader: TShader; out VertexShader: ID3D11VertexShader);
  begin
    Check(FDevice.CreateVertexShader(ShaderBytes[Shader].GetBufferPointer,
      ShaderBytes[Shader].GetBufferSize, nil, @VertexShader), 'CreateVertexShader');
  end;

  procedure MakePS(Shader: TShader; out PixelShader: ID3D11PixelShader);
  begin
    Check(FDevice.CreatePixelShader(ShaderBytes[Shader].GetBufferPointer,
      ShaderBytes[Shader].GetBufferSize, nil, PixelShader), 'CreatePixelShader');
  end;
begin
  if FConstants <> nil then Exit;
  LoadShaders;
  Check(FDevice.CreateDeferredContext(0, FDeferred), 'CreateDeferredContext');
  MakeVS(ScreenVS, FScreenVS);
  MakeVS(WireVS, FWireVS);
  MakeVS(BodyVS, FBodyVS);
  MakeVS(GlowVS, FGlowVS);
  MakePS(DimPS, FDimPS);
  MakePS(CapturePS, FCapturePS);
  MakePS(WirePS, FWirePS);
  MakePS(BodyPS, FBodyPS);
  MakePS(GlowPS, FGlowPS);
  MakePS(CompositeGlowPS, FCompositeGlowPS);
  Decl[0] := Default(D3D11_INPUT_ELEMENT_DESC);
  Decl[0].SemanticName := 'POSITION';
  Decl[0].Format := DXGI_FORMAT_R32G32B32A32_FLOAT;
  Decl[0].InputSlotClass := D3D11_INPUT_PER_INSTANCE_DATA;
  Decl[0].InstanceDataStepRate := 1;
  Check(FDevice.CreateInputLayout(@Decl[0], 1,
    ShaderBytes[BodyVS].GetBufferPointer, ShaderBytes[BodyVS].GetBufferSize,
    FLampLayout), 'CreateLampLayout');
  Decl[0].InputSlotClass := D3D11_INPUT_PER_VERTEX_DATA;
  Decl[0].InstanceDataStepRate := 0;
  Decl[1] := Default(D3D11_INPUT_ELEMENT_DESC);
  Decl[1].SemanticName := 'TEXCOORD';
  Decl[1].Format := DXGI_FORMAT_R32G32_FLOAT;
  Decl[1].AlignedByteOffset := 16;
  Check(FDevice.CreateInputLayout(@Decl[0], 2,
    ShaderBytes[WireVS].GetBufferPointer, ShaderBytes[WireVS].GetBufferSize,
    FWireLayout), 'CreateWireLayout');
  Raster := Default(D3D11_RASTERIZER_DESC);
  Raster.FillMode := D3D11_FILL_SOLID;
  Raster.CullMode := D3D11_CULL_NONE;
  Raster.DepthClipEnable := True;
  Check(FDevice.CreateRasterizerState(Raster, FRaster), 'CreateRasterizerState');
  Sampler := Default(D3D11_SAMPLER_DESC);
  Sampler.Filter := D3D11_FILTER_MIN_MAG_LINEAR_MIP_POINT;
  Sampler.AddressU := D3D11_TEXTURE_ADDRESS_CLAMP;
  Sampler.AddressV := D3D11_TEXTURE_ADDRESS_CLAMP;
  Sampler.AddressW := D3D11_TEXTURE_ADDRESS_CLAMP;
  Sampler.ComparisonFunc := D3D11_COMPARISON_NEVER;
  Sampler.MaxAnisotropy := 1;
  Check(FDevice.CreateSamplerState(Sampler, FSampler), 'CreateSamplerState');
  FDimBlend := MakeBlend(FDevice, D3D11_BLEND_ZERO, D3D11_BLEND_SRC_COLOR,
    D3D11_BLEND_ZERO, D3D11_BLEND_ONE);
  FOverBlend := MakeBlend(FDevice, D3D11_BLEND_ONE, D3D11_BLEND_INV_SRC_ALPHA,
    D3D11_BLEND_ONE, D3D11_BLEND_INV_SRC_ALPHA);
  FGlowBlend := MakeBlend(FDevice, D3D11_BLEND_ONE, D3D11_BLEND_INV_SRC_COLOR,
    D3D11_BLEND_ONE, D3D11_BLEND_INV_SRC_ALPHA);
  Buffer := Default(D3D11_BUFFER_DESC);
  Buffer.ByteWidth := SizeOf(TConstants);
  Buffer.Usage := D3D11_USAGE_DYNAMIC;
  Buffer.BindFlags := D3D11_BIND_CONSTANT_BUFFER;
  Buffer.CPUAccessFlags := D3D11_CPU_ACCESS_WRITE;
  Check(FDevice.CreateBuffer(Buffer, nil, FConstants), 'CreateConstantBuffer');
end;

procedure TIlluminationGPU.MakeWorkTexture(Width, Height: Integer; Format: DXGI_FORMAT);
var
  Desc: D3D11_TEXTURE2D_DESC;
  Texture: ID3D11Texture2D;
  Target: ID3D11RenderTargetView;
  Source: ID3D11ShaderResourceView;
begin
  if (FWork <> nil) and (FWorkWidth = Width) and (FWorkHeight = Height) and
    (FWorkFormat = Format) then Exit;
  Desc := Default(D3D11_TEXTURE2D_DESC);
  Desc.Width := Width;
  Desc.Height := Height;
  Desc.Format := Format;
  Desc.MipLevels := 1;
  Desc.ArraySize := 1;
  Desc.SampleDesc.Count := 1;
  Desc.Usage := D3D11_USAGE_DEFAULT;
  Desc.BindFlags := D3D11_BIND_RENDER_TARGET or D3D11_BIND_SHADER_RESOURCE;
  Check(FDevice.CreateTexture2D(Desc, nil, Texture), 'CreateWorkTexture');
  Check(MakeTarget(FDevice, Texture, Format, Target), 'CreateWorkTarget');
  Check(MakeSource(FDevice, Texture, Format, Source), 'CreateWorkSource');
  FWork := Texture;
  FWorkTarget := Target;
  FWorkSource := Source;
  FWorkWidth := Width;
  FWorkHeight := Height;
  FWorkFormat := Format;
end;

procedure TIlluminationGPU.MakeGlowLayer(Width, Height: Integer);
var
  Desc: D3D11_TEXTURE2D_DESC;
  Texture: ID3D11Texture2D;
  Target: ID3D11RenderTargetView;
  Source: ID3D11ShaderResourceView;
begin
  if (FGlowLayer <> nil) and (FGlowWidth = Width) and (FGlowHeight = Height) then Exit;
  Desc := Default(D3D11_TEXTURE2D_DESC);
  Desc.Width := Width;
  Desc.Height := Height;
  Desc.Format := DXGI_FORMAT_R16G16B16A16_FLOAT;
  Desc.MipLevels := 1;
  Desc.ArraySize := 1;
  Desc.SampleDesc.Count := 1;
  Desc.Usage := D3D11_USAGE_DEFAULT;
  Desc.BindFlags := D3D11_BIND_RENDER_TARGET or D3D11_BIND_SHADER_RESOURCE;
  Check(FDevice.CreateTexture2D(Desc, nil, Texture), 'CreateGlowLayer');
  Check(FDevice.CreateRenderTargetView(Texture, nil, Target), 'CreateGlowTarget');
  Check(FDevice.CreateShaderResourceView(Texture, nil, Source), 'CreateGlowSource');
  FGlowLayer := Texture;
  FGlowTarget := Target;
  FGlowSource := Source;
  FGlowWidth := Width;
  FGlowHeight := Height;
end;

procedure TIlluminationGPU.InvalidateLayout;
begin
  FLayoutDirty := True;
end;

procedure TIlluminationGPU.UpdateLayout(const Paths: TIlluminationPaths;
  PresetIndex, Width, Height: Integer; Spacing: Single);
var
  Layout: TIlluminationLayout;

  function MakeVertices(Data: Pointer; ByteCount: Integer): ID3D11Buffer;
  var
    Desc: D3D11_BUFFER_DESC;
    Init: D3D11_SUBRESOURCE_DATA;
  begin
    Desc := Default(D3D11_BUFFER_DESC);
    Desc.Usage := D3D11_USAGE_IMMUTABLE;
    Desc.BindFlags := D3D11_BIND_VERTEX_BUFFER;
    Desc.ByteWidth := ByteCount;
    Init := Default(D3D11_SUBRESOURCE_DATA);
    Init.pSysMem := Data;
    Check(FDevice.CreateBuffer(Desc, @Init, Result), 'CreateVertexBuffer');
  end;
begin
  if not FLayoutDirty and (Width = FWidth) and (Height = FHeight) and
    (Spacing = FSpacing) and (PresetIndex = FLayoutPreset) then Exit;
  FLayoutDirty := True;
  if PresetIndex >= 0 then
    Layout := BuildLayout(MakePreset(PresetIndex, Width, Height), Width, Height, Spacing)
  else
    Layout := BuildLayout(Paths, Width, Height, Spacing);
  FLamps := nil;
  FWires := nil;
  FLampCount := Length(Layout.Lamps);
  FWireCount := Length(Layout.Wires);
  if FLampCount > 0 then
    FLamps := MakeVertices(@Layout.Lamps[0], FLampCount * SizeOf(TLampVertex));
  if FWireCount > 0 then
    FWires := MakeVertices(@Layout.Wires[0], FWireCount * SizeOf(TWireVertex));
  FWidth := Width;
  FHeight := Height;
  FSpacing := Spacing;
  FLayoutPreset := PresetIndex;
  FLayoutDirty := False;
end;

procedure TIlluminationGPU.SetViewport(Width, Height: Integer);
var
  Viewport: D3D11_VIEWPORT;
begin
  Viewport := Default(D3D11_VIEWPORT);
  Viewport.Width := Width;
  Viewport.Height := Height;
  Viewport.MaxDepth := 1;
  FDeferred.RSSetViewports(1, @Viewport);
end;

procedure TIlluminationGPU.DrawScreen(const Target: ID3D11RenderTargetView;
  const Shader: ID3D11PixelShader; const Blend: ID3D11BlendState);
begin
  FDeferred.IASetInputLayout(nil);
  FDeferred.VSSetShader(FScreenVS, nil, 0);
  FDeferred.PSSetShader(Shader, nil, 0);
  FDeferred.OMSetRenderTargets(1, Target, nil);
  FDeferred.OMSetBlendState(Blend, BlendFactor, $FFFFFFFF);
  FDeferred.Draw(3, 0);
end;

procedure TIlluminationGPU.DrawWire(const Target: ID3D11RenderTargetView);
var
  Stride, Offset: Cardinal;
begin
  Stride := SizeOf(TWireVertex);
  Offset := 0;
  FDeferred.IASetInputLayout(FWireLayout);
  FDeferred.IASetVertexBuffers(0, 1, FWires, @Stride, @Offset);
  FDeferred.VSSetShader(FWireVS, nil, 0);
  FDeferred.PSSetShader(FWirePS, nil, 0);
  FDeferred.OMSetRenderTargets(1, Target, nil);
  FDeferred.OMSetBlendState(FOverBlend, BlendFactor, $FFFFFFFF);
  FDeferred.Draw(FWireCount, 0);
end;

procedure TIlluminationGPU.DrawLamps(const Target: ID3D11RenderTargetView; Glow: Boolean);
var
  Stride, Offset: Cardinal;
begin
  Stride := SizeOf(TLampVertex);
  Offset := 0;
  FDeferred.IASetInputLayout(FLampLayout);
  FDeferred.IASetVertexBuffers(0, 1, FLamps, @Stride, @Offset);
  FDeferred.OMSetRenderTargets(1, Target, nil);
  if Glow then
  begin
    FDeferred.VSSetShader(FGlowVS, nil, 0);
    FDeferred.PSSetShader(FGlowPS, nil, 0);
    FDeferred.OMSetBlendState(FGlowBlend, BlendFactor, $FFFFFFFF);
  end
  else
  begin
    FDeferred.VSSetShader(FBodyVS, nil, 0);
    FDeferred.PSSetShader(FBodyPS, nil, 0);
    FDeferred.OMSetBlendState(FOverBlend, BlendFactor, $FFFFFFFF);
  end;
  FDeferred.DrawInstanced(6, FLampCount, 0, 0);
end;

function MakeConstants(const Settings: TIlluminationSettings; Time: Double;
  Width, Height, LampCount: Integer): TConstants;
var
  LitTime, Cycle, Clock, Phase: Double;
begin
  Result := Default(TConstants);
  if IsNan(Time) or IsInfinite(Time) then Time := 0;
  Result.Canvas[0] := Width;
  Result.Canvas[1] := Height;
  Result.Canvas[2] := Settings.Brightness;
  Result.Canvas[3] := Settings.Size;
  Result.Lamp[0] := Settings.Spread;
  Result.Lamp[1] := Settings.Intensity;
  Result.Lamp[2] := Settings.LampKind;
  Result.Lamp[3] := Ord(Settings.ShowOff);
  LitTime := Settings.OnTime;
  if Settings.LightingMode = SequentialLightingMode then
    LitTime := LitTime + Settings.HoldTime;
  Cycle := LitTime + Settings.OffTime;
  if Cycle > 0 then
  begin
    Result.Timing[1] := LitTime / Cycle;
    Result.Timing[2] := Settings.OnTime / Cycle;
  end
  else
  begin
    Cycle := 1;
    Result.Timing[1] := 1;
    Result.Timing[2] := 1;
  end;
  Clock := (Time + Settings.Offset) / (Cycle * Settings.Speed);
  // 時間オフセットで負時刻になっても、位相を周期内に戻す。
  Phase := Frac(Clock);
  if Phase < 0 then Phase := Phase + 1;
  Result.Timing[0] := Phase;
  Result.Timing[3] := LampCount;
  Result.Modes[0] := Settings.ColorMode;
  Result.Modes[1] := Settings.LightingMode;
  Result.Modes[2] := Settings.WireKind;
  Result.Modes[3] := Settings.WireWidth;
  if (Settings.WindSpeed > 0) and (Settings.WindAmount > 0) then
  begin
    Clock := Time * Settings.WindSpeed;
    Result.Wind[0] := Cos(Settings.WindAngle);
    Result.Wind[1] := Sin(Settings.WindAngle);
    Result.Wind[2] := Frac(Clock) * (2*Pi);
    Result.Wind[3] := Settings.WindAmount;
  end;
  Move(Settings.Colors, Result.Colors, SizeOf(Result.Colors));
  Result.WireColor := Settings.WireColor;
end;

function GlowReduction(Width, Height, LampCount: Integer;
  const Settings: TIlluminationSettings): Integer;
var Cost, Budget: Double;
begin
  Result := 1;
  // 範囲が広く重なりの多い発光だけを縮小描画し、灯体と配線は原寸のまま保つ。
  Cost := LampCount * Sqr(2 * (Settings.Spread + 0.58 * Settings.Size + 1));
  Budget := Max(4000000.0, 6.0 * Width * Height);
  while (Result < 8) and (Cost > Budget) do
  begin
    Result := Result * 2;
    Cost := Cost / 4;
  end;
end;

procedure TIlluminationGPU.Render(Video: PFILTER_PROC_VIDEO;
  const Paths: TIlluminationPaths; PresetIndex: Integer;
  const Settings: TIlluminationSettings; CaptureBackground: Boolean);
var
  Image: ID3D11Texture2D;
  Device: ID3D11Device;
  Target: ID3D11RenderTargetView;
  Source, EmptySource: ID3D11ShaderResourceView;
  Immediate: ID3D11DeviceContext;
  Command, Discarded: ID3D11CommandList;
  Desc: D3D11_TEXTURE2D_DESC;
  Region: D3D11_BOX;
  Mapped: D3D11_MAPPED_SUBRESOURCE;
  Constants: TConstants;
  RawTexture: Pointer;
  Width, Height, Reduction: Integer;
  CopyOutput, CopyInput, Captured, DrawEffect, DrawGlow: Boolean;
begin
  if CaptureBackground then FCapture.Invalidate;
  RawTexture := nil;
  if Assigned(Video^.GetImageTexture2D) then RawTexture := Video^.GetImageTexture2D();
  if (RawTexture = nil) and ((Video^.Object_^.Flag and OBJECT_FLAG_FILTER_OBJECT) <> 0) and
    Assigned(Video^.GetFramebufferTexture2D) then
    RawTexture := Video^.GetFramebufferTexture2D();
  if RawTexture = nil then Exit;
  Pointer(Image) := RawTexture;
  Image._AddRef;
  Image.GetDesc(Desc);
  if (Desc.SampleDesc.Count <> 1) or (Desc.ArraySize <> 1) then Exit;
  Width := Video^.Object_^.Width;
  Height := Video^.Object_^.Height;
  if ((Width <= 0) or (Height <= 0)) and (Video^.Scene <> nil) and
    ((Video^.Object_^.Flag and OBJECT_FLAG_FILTER_OBJECT) <> 0) then
  begin
    Width := Video^.Scene^.Width;
    Height := Video^.Scene^.Height;
  end;
  if (Width <= 0) or (Height <= 0) or (Cardinal(Width) > Desc.Width) or
    (Cardinal(Height) > Desc.Height) then Exit;

  Image.GetDevice(Device);
  SelectDevice(Device);
  MakePipeline;
  UpdateLayout(Paths, PresetIndex, Width, Height, Settings.Spacing);

  DrawEffect := (Settings.Brightness < 1) or (FLampCount > 0) or
    ((FWireCount > 0) and (Settings.WireKind <> 0));
  if not DrawEffect and not CaptureBackground then Exit;
  if DrawEffect and ((Desc.BindFlags and D3D11_BIND_RENDER_TARGET) <> 0) then
    MakeTarget(FDevice, Image, Desc.Format, Target);
  CopyOutput := DrawEffect and (Target = nil);
  DrawGlow := (FLampCount > 0) and (Settings.Intensity > 0) and (Settings.Spread > 0);
  Reduction := 1;
  if DrawGlow then
  begin
    Reduction := GlowReduction(Width, Height, FLampCount, Settings);
    if Reduction > 1 then
      MakeGlowLayer((Width+Reduction-1) div Reduction, (Height+Reduction-1) div Reduction);
  end;
  if CaptureBackground then
  begin
    FCapture.Prepare(FDevice, Width, Height, Desc.Format);
    CaptureBackground := FCapture.View <> nil;
  end;
  if CaptureBackground and not CopyOutput and
    ((Desc.BindFlags and D3D11_BIND_SHADER_RESOURCE) <> 0) then
    MakeSource(FDevice, Image, Desc.Format, Source);
  CopyInput := CopyOutput or (CaptureBackground and (Source = nil));
  if CopyInput then
  begin
    MakeWorkTexture(Width, Height, Desc.Format);
    if CopyOutput then Target := FWorkTarget;
    if CaptureBackground then Source := FWorkSource;
  end;
  Region := Default(D3D11_BOX);
  Region.Right := Width;
  Region.Bottom := Height;
  Region.Back := 1;
  Constants := MakeConstants(Settings, Video^.Object_^.Time, Width, Height, FLampCount);
  Constants.Preview[0] := Width / Desc.Width;
  Constants.Preview[1] := Height / Desc.Height;
  if CopyInput then
  begin
    Constants.Preview[0] := 1;
    Constants.Preview[1] := 1;
  end;
  Captured := False;
  EmptySource := nil;
  try
    Check(FDeferred.Map(FConstants, 0, D3D11_MAP_WRITE_DISCARD, 0, Mapped), 'MapConstants');
    Move(Constants, Mapped.pData^, SizeOf(Constants));
    FDeferred.Unmap(FConstants, 0);
    FDeferred.IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    FDeferred.VSSetConstantBuffers(0, 1, FConstants);
    FDeferred.PSSetConstantBuffers(0, 1, FConstants);
    FDeferred.RSSetState(FRaster);
    if CopyInput then FDeferred.CopySubresourceRegion(FWork, 0, 0, 0, 0, Image, 0, @Region);
    if CaptureBackground then
    begin
      // 描画に使うコマンド列の先頭で入力を保存し、自分の効果を背景へ混ぜない。
      SetViewport(FCapture.Width, FCapture.Height);
      FDeferred.PSSetShaderResources(0, 1, Source);
      FDeferred.PSSetSamplers(0, 1, FSampler);
      DrawScreen(FCapture.View, FCapturePS, nil);
      FDeferred.PSSetShaderResources(0, 1, EmptySource);
      Captured := True;
    end;
    if DrawEffect then
    begin
      SetViewport(Width, Height);
      if Settings.Brightness < 1 then DrawScreen(Target, FDimPS, FDimBlend);
      if (Settings.WireKind <> 0) and (Settings.WireWidth > 0) and (FWireCount > 0) then
        DrawWire(Target);
      if DrawGlow then
      begin
        if Reduction = 1 then DrawLamps(Target, True)
        else
        begin
          SetViewport(FGlowWidth, FGlowHeight);
          FDeferred.ClearRenderTargetView(FGlowTarget, BlendFactor);
          DrawLamps(FGlowTarget, True);
          FDeferred.OMSetRenderTargets(0, nil, nil);
          FDeferred.PSSetShaderResources(0, 1, FGlowSource);
          FDeferred.PSSetSamplers(0, 1, FSampler);
          SetViewport(Width, Height);
          DrawScreen(Target, FCompositeGlowPS, FGlowBlend);
          FDeferred.PSSetShaderResources(0, 1, EmptySource);
        end;
      end;
      if FLampCount > 0 then DrawLamps(Target, False);
    end;
    FDeferred.OMSetRenderTargets(0, nil, nil);
    if CopyOutput then FDeferred.CopySubresourceRegion(Image, 0, 0, 0, 0, FWork, 0, @Region);
    Check(FDeferred.FinishCommandList(False, Command), 'FinishCommandList');
  except
    // エラー時の未送信コマンドやホスト画像への参照を残さない。
    FDeferred.FinishCommandList(False, Discarded);
    raise;
  end;
  FDevice.GetImmediateContext(Immediate);
  SubmitLock.Acquire;
  try
    Immediate.ExecuteCommandList(Command, True);
  finally
    SubmitLock.Release;
  end;
  Check(FDevice.GetDeviceRemovedReason, 'Draw');
  if Captured then FCapture.MarkValid;
end;

function TIlluminationGPU.CopyPreview(out Preview: TIlluminationPreview): Boolean;
begin
  SubmitLock.Acquire;
  try
    Result := FCapture.Read(Preview);
  finally
    SubmitLock.Release;
  end;
end;

initialization
  ShaderLock := TCriticalSection.Create;
  SubmitLock := TCriticalSection.Create;
finalization
  SubmitLock.Free;
  ShaderLock.Free;
end.
