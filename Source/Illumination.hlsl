// Copyright (c) 2026 VRAMWIZ
// SPDX-License-Identifier: GPL-3.0-only
// Batched illumination. The AviUtl2 texture and all blend outputs use premultiplied alpha.
cbuffer Settings : register(b0) {
    float4 canvas;      // width, height, background brightness, lamp diameter
    float4 lamp;        // spread in pixels, glow strength, lamp kind, show off
    float4 timing;      // normalized phase, lit fraction, reveal fraction, lamp count
    float4 modes;       // palette, lighting pattern, wire kind, wire width
    float4 wind;        // direction.xy, phase in radians, amplitude
    float4 preview;     // source extent.xy in texture UV coordinates
    float4 colors[3];
    float4 wireColor;
};

Texture2D<float4> captureSource : register(t0);
SamplerState captureSampler : register(s0);

static const float Tau = 6.28318530718;
static const float2 quad[6] = {
    float2(-1,-1), float2(-1,1), float2(1,-1),
    float2(1,-1), float2(-1,1), float2(1,1)
};

float4 clipPosition(float2 position) {
    return float4(position / canvas.xy * float2(2,-2) + float2(-1,1), 0, 1);
}

float2 flex(float2 position) {
    [branch] if (wind.w != 0) {
        float2 across = float2(-wind.y, wind.x);
        float spatial = dot(position / min(canvas.x, canvas.y), across) * Tau;
        position += wind.xy * wind.w * (0.72 * sin(wind.z + spatial)
            + 0.28 * sin(wind.z + spatial * 2.3 + 0.8));
    }
    return position;
}

uint hashLamp(uint x) {
    x ^= x >> 16;
    x *= 0x7feb352du;
    x ^= x >> 15;
    x *= 0x846ca68bu;
    return x ^ (x >> 16);
}

float3 paletteCycle(float value) {
    float f = frac(value / 3.0) * 3.0;
    uint i = min((uint)f, 2u);
    return lerp(colors[i].rgb, colors[(i + 1u) % 3u].rgb, smoothstep(0, 1, frac(f)));
}

float lighting(uint index, float progress) {
    float phase = timing.x;
    float duty = timing.y;
    uint pattern = (uint)modes.y;
    if (pattern == 0 || pattern == 7) return 1;
    if (duty <= 0) return 0;
    if (pattern == 1) return phase < duty;
    if (pattern == 2) {
        // Each lamp keeps its random phase across cycles, including when phase wraps.
        float delay = (hashLamp(index + 137u) & 65535u) / 65536.0;
        return frac(phase + delay) < duty;
    }
    if (pattern == 3) return frac(phase + (index & 1u) * 0.5) < min(duty, 0.5);
    if (pattern == 4) {
        float reveal = timing.z;
        if (phase >= duty) return 0;
        if (phase >= reveal) return 1;
        // With a hold, the final lamp lights when the hold starts. At zero hold,
        // keep the original spacing so the final lamp still lights before cutoff.
        float position = reveal < duty ? index / max(1, timing.w - 1) : progress;
        return position <= phase / reveal;
    }
    if (pattern == 5) {
        float tail = clamp(duty * 0.31, 0.035, 0.38);
        return 1 - smoothstep(0, tail, frac(phase - progress));
    }
    return phase >= duty ? 0 : pow(max(0, sin(3.141592654 * phase / duty)), 1.4);
}

float3 lightColor(uint index) {
    uint mode = (uint)modes.x;
    float3 color = colors[0].rgb;
    if (modes.y == 7) color = paletteCycle(timing.x * 3.0 + index * 0.24);
    else if (mode == 1) color = colors[index % 2u].rgb;
    else if (mode == 2) color = colors[index % 3u].rgb;
    else if (mode == 3) color = colors[hashLamp(index + 41u) % 3u].rgb;
    else if (mode == 4) color = paletteCycle(index + timing.x * 3.0);
    return color;
}

struct LampOutput {
    float4 position : SV_Position;
    float2 local : TEXCOORD0;
    nointerpolation float3 color : COLOR;
    nointerpolation float level : TEXCOORD1;
};

LampOutput lampVertex(float4 lampData, uint id, uint vertex, float radius, bool glow) {
    LampOutput output;
    float2 direction = lampData.zw;
    float2 local = quad[vertex] * radius;
    float2 center = flex(lampData.xy);
    float level = lighting(id, id / max(1, timing.w));
    bool hidden = ((level <= 0.001) && (glow || lamp.w == 0)) ||
        any(center + radius < 0) || any(center - radius > canvas.xy);
    float2 position = center + direction * local.x
        + float2(-direction.y, direction.x) * local.y;
    output.position = hidden ? float4(2,2,0,1) : clipPosition(position);
    output.local = local;
    output.color = hidden ? float3(0,0,0) : lightColor(id);
    output.level = level;
    return output;
}

LampOutput BodyVS(float4 lampData : POSITION, uint id : SV_InstanceID, uint vertex : SV_VertexID) {
    return lampVertex(lampData, id, vertex, 0.9 * canvas.w + 1, false);
}

LampOutput GlowVS(float4 lampData : POSITION, uint id : SV_InstanceID, uint vertex : SV_VertexID) {
    return lampVertex(lampData, id, vertex, lamp.x + 0.58 * canvas.w + 1, true);
}

float4 BodyPS(LampOutput input) : SV_Target {
    float level = input.level;
    if (level <= 0.001 && lamp.w == 0) discard;
    float2 p = input.local / max(0.5, canvas.w * 0.5);
    float edge = max(0.025, 0.9 / canvas.w);
    float dist, socket, highlight;
    if (lamp.z == 0) {
        // Incandescent glass envelope and a short metal socket along the path.
        float2 glass = (p - float2(0.16,0)) * float2(1.13,1.24);
        dist = length(glass);
        socket = 1 - smoothstep(0, edge,
            max(abs(p.x + 0.78) - 0.37, abs(p.y) - 0.33));
        highlight = 1 - smoothstep(0, 0.7, length(glass - float2(0.05,-0.29)));
    } else {
        // LED package with a rounded rectangular diffuser.
        float2 led = abs(p * float2(1.05,1.36)) - float2(0.63,0.49);
        dist = length(max(led,0)) + min(max(led.x,led.y),0) + 0.34;
        socket = 0;
        highlight = (1 - smoothstep(0.1,0.85,abs(p.x))) *
            (1 - smoothstep(0,0.55,abs(p.y + 0.17)));
    }
    float edgeAlpha = 1 - smoothstep(1 - edge, 1 + edge, dist);
    float alpha = edgeAlpha * (0.76 + 0.24 * saturate(level));
    float3 offColor = input.color * 0.20 + 0.065 + 0.11 * highlight;
    float3 litColor = lerp(input.color, float3(1,0.99,0.91),
        saturate(0.17 + highlight * 0.67));
    float3 rgb = lerp(offColor, litColor, saturate(level * 1.3));
    return float4(rgb * alpha + socket * (1-alpha) * float3(0.20,0.19,0.17),
        alpha + socket * (1-alpha));
}

float4 GlowPS(LampOutput input) : SV_Target {
    if (input.level <= 0.001) discard;
    float2 p = input.local;
    if (lamp.z == 0) p.x *= 0.89;
    float r = length(p) / max(1, lamp.x + 0.58 * canvas.w);
    float halo = 0.20 * exp2(-7.5 * r * r) + 0.31 * exp2(-42.0 * r * r);
    float alpha = saturate(halo * (1 - smoothstep(0.63,1.0,r)) * lamp.y * input.level);
    float3 glowColor = lerp(input.color, 1, 0.16 * exp2(-20 * r * r));
    return float4(glowColor * alpha, alpha);
}

struct WireOutput {
    float4 position : SV_Position;
    float2 coord : TEXCOORD;
};

WireOutput WireVS(float4 path : POSITION, float2 normal : TEXCOORD) {
    WireOutput output;
    float halfExtent = modes.w * (modes.z == 1 ? 0.5 : 1.45) + 1;
    float transverse = path.w * halfExtent;
    output.position = clipPosition(flex(path.xy) + normal * transverse);
    output.coord = float2(path.z,transverse);
    return output;
}

float4 WirePS(WireOutput input) : SV_Target {
    float y = input.coord.y;
    float separation = 0;
    if (modes.z == 2) separation = 0.65 * modes.w;
    if (modes.z == 3)
        separation = 0.67 * modes.w * cos(Tau * input.coord.x / max(24, modes.w * 8));
    float width = modes.w * 0.5;
    float d0 = abs(y - separation);
    float d1 = abs(y + separation);
    float alpha = 1-smoothstep(max(0,width-0.5),width+0.5,min(d0,d1));
    float specular = modes.z == 1 ? 0 : (d0 < d1 ? 0.16 : 0.035);
    float3 color = lerp(wireColor.rgb,1,specular);
    return float4(color * alpha,alpha);
}

struct ScreenOutput {
    float4 position : SV_Position;
    float2 uv : TEXCOORD;
};

ScreenOutput ScreenVS(uint id : SV_VertexID) {
    ScreenOutput output;
    output.uv = float2((id << 1) & 2, id & 2);
    output.position = float4(output.uv * float2(2,-2) + float2(-1,1), 0, 1);
    return output;
}

float4 DimPS(ScreenOutput input) : SV_Target {
    return float4(canvas.zzz,1);
}

float4 CapturePS(ScreenOutput input) : SV_Target {
    return saturate(captureSource.SampleLevel(captureSampler, input.uv * preview.xy, 0));
}

float4 CompositeGlowPS(ScreenOutput input) : SV_Target {
    return captureSource.SampleLevel(captureSampler, input.uv, 0);
}
