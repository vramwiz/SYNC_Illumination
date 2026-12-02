unit Illumination_Capture;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// エフェクト別の参照画像を GPU に保持し、軌跡エディターから要求された時だけ読み戻す。

interface

uses System.SysUtils, Winapi.D3D11, Winapi.DXGIFormat;

type
  TIlluminationPreview = record
    Pixels: TBytes; // RGBA8、乗算済みアルファ、上から下へ格納。
    Width, Height: Integer;
    CanvasWidth, CanvasHeight: Integer;
  end;

  TIlluminationCapture = class
  private
    FTexture: ID3D11Texture2D;
    FView: ID3D11RenderTargetView;
    FWidth, FHeight, FCanvasWidth, FCanvasHeight: Integer;
    FFormat: DXGI_FORMAT;
    FValid: Boolean;
  public
    // 最大辺1600pxのGPUテクスチャを返す。結果の有効化はGPUへ処理を送信した後に行う。
    procedure Prepare(const Device: ID3D11Device; Width, Height: Integer;
      SourceFormat: DXGI_FORMAT);
    // GPU へ背景保存を送信できた時に呼ぶ。キャプチャが失敗した時は Invalidate で破棄する。
    procedure MarkValid;
    procedure Invalidate;
    // 設定を開く時だけ描画側と排他して読み戻し、呼出側が所有する配列を返す。
    function Read(out Preview: TIlluminationPreview): Boolean;
    property View: ID3D11RenderTargetView read FView;
    property Width: Integer read FWidth;
    property Height: Integer read FHeight;
  end;

implementation

uses System.Math;

const MaxPreviewSide = 1600;

procedure TIlluminationCapture.Prepare(const Device: ID3D11Device;
  Width, Height: Integer; SourceFormat: DXGI_FORMAT);
var
  Desc: D3D11_TEXTURE2D_DESC;
  NewWidth, NewHeight: Integer;
  NewFormat: DXGI_FORMAT;
  Scale: Double;
begin
  FValid := False;
  FCanvasWidth := Width;
  FCanvasHeight := Height;
  Scale := Min(1.0, MaxPreviewSide / Max(Width,Height));
  NewWidth := Max(1, Round(Width*Scale));
  NewHeight := Max(1, Round(Height*Scale));
  NewFormat := DXGI_FORMAT_R8G8B8A8_UNORM;
  // sRGB の SRV で復号される入力は、同じ転送関数で 8bit に戻す。
  if (SourceFormat = DXGI_FORMAT_R8G8B8A8_UNORM_SRGB) or
    (SourceFormat = DXGI_FORMAT_B8G8R8A8_UNORM_SRGB) or
    (SourceFormat = DXGI_FORMAT_B8G8R8X8_UNORM_SRGB) then
    NewFormat := DXGI_FORMAT_R8G8B8A8_UNORM_SRGB;
  if (FView <> nil) and (NewWidth = FWidth) and (NewHeight = FHeight) and
    (NewFormat = FFormat) then Exit;
  FView := nil;
  FTexture := nil;
  FWidth := NewWidth;
  FHeight := NewHeight;
  Desc := Default(D3D11_TEXTURE2D_DESC);
  Desc.Width := FWidth;
  Desc.Height := FHeight;
  Desc.MipLevels := 1;
  Desc.ArraySize := 1;
  FFormat := NewFormat;
  Desc.Format := FFormat;
  Desc.SampleDesc.Count := 1;
  Desc.Usage := D3D11_USAGE_DEFAULT;
  Desc.BindFlags := D3D11_BIND_RENDER_TARGET;
  if Device.CreateTexture2D(Desc, nil, FTexture) >= 0 then
    if Device.CreateRenderTargetView(FTexture, nil, FView) < 0 then FTexture := nil;
end;

procedure TIlluminationCapture.Invalidate;
begin
  FValid := False;
  FCanvasWidth := 0;
  FCanvasHeight := 0;
end;

procedure TIlluminationCapture.MarkValid;
begin
  FValid := FView <> nil;
end;

function TIlluminationCapture.Read(out Preview: TIlluminationPreview): Boolean;
var
  Device: ID3D11Device;
  Context: ID3D11DeviceContext;
  Readback: ID3D11Texture2D;
  Desc: D3D11_TEXTURE2D_DESC;
  Mapping: D3D11_MAPPED_SUBRESOURCE;
  Y, RowBytes: Integer;
begin
  Preview := Default(TIlluminationPreview);
  Preview.CanvasWidth := FCanvasWidth;
  Preview.CanvasHeight := FCanvasHeight;
  Result := False;
  if not FValid then Exit;
  FTexture.GetDevice(Device);
  FTexture.GetDesc(Desc);
  Desc.Usage := D3D11_USAGE_STAGING;
  Desc.BindFlags := 0;
  Desc.CPUAccessFlags := D3D11_CPU_ACCESS_READ;
  if Device.CreateTexture2D(Desc, nil, Readback) < 0 then Exit;
  Device.GetImmediateContext(Context);
  Context.CopyResource(Readback, FTexture);
  if Context.Map(Readback, 0, D3D11_MAP_READ, 0, Mapping) < 0 then Exit;
  try
    RowBytes := FWidth * 4;
    SetLength(Preview.Pixels, RowBytes * FHeight);
    for Y := 0 to FHeight - 1 do
      Move((PByte(Mapping.pData) + NativeInt(Y) * Mapping.RowPitch)^,
        Preview.Pixels[Y * RowBytes], RowBytes);
    Preview.Width := FWidth;
    Preview.Height := FHeight;
    Result := True;
  finally
    Context.Unmap(Readback, 0);
  end;
end;

end.
