//
//  Shaders.metal
//  3D Matrix Code — Metal recreation of the 2008 Useless Creations screensaver.
//
//  The original drew textured quads through OpenGL's fixed-function pipeline.
//  This does the same job with instanced billboards: one draw call for the
//  whole field, per-glyph placement and character selection computed on the
//  GPU from a small per-stream buffer.
//

#include <metal_stdlib>
using namespace metal;

// ---------------------------------------------------------------- types

// Laid out only from float4x4 / float4 so the Swift mirror of this struct
// matches byte for byte without alignment surprises.
struct Uniforms {
    float4x4 proj;
    float4x4 view;        // world rotation; the camera sits at the origin
    float4   codeColor;
    float4   highlight;
    float4   params0;     // x=time  y=glyphSize  z=spacing   w=cycleRate
    float4   params1;     // x=gridCols y=gridRows z=glyphCount w=fogFar
    float4   params2;     // x=exposure y=maxTrail z=nearFadeA w=nearFadeB
};

// Mirrors `Stream` in MatrixRenderer.swift — 32 bytes, all floats.
struct Stream {
    float x, y, z;
    float seed;
    float len;
    float intensity;
    float cycleBias;
    float pad;
};

struct GlyphOut {
    float4 position [[position]];
    float2 uv;
    float  bright;
    float  head;
    float  fog;
};

struct PostOut {
    float4 position [[position]];
    float2 uv;
};

constexpr sampler linearSampler(filter::linear,
                                mip_filter::linear,
                                address::clamp_to_edge);

constexpr sampler postSampler(filter::linear,
                              mip_filter::none,
                              address::clamp_to_edge);

// A sin-based hash loses all precision once its argument grows large, and GPU
// sin has no accurate range reduction — after an hour of runtime it collapses
// onto a handful of outputs and one glyph takes over the screen. Integer bit
// mixing is exact for as long as the saver runs.
static inline uint uhash(uint x) {
    x ^= x >> 16; x *= 0x7feb352du;
    x ^= x >> 15; x *= 0x846ca68bu;
    x ^= x >> 16;
    return x;
}
static inline float h2(uint a, uint b) {
    return float(uhash(a * 0x9e3779b9u ^ uhash(b))) * (1.0 / 4294967296.0);
}
static inline float h3(uint a, uint b, uint c) {
    return float(uhash(a * 0x9e3779b9u ^ uhash(b * 0x85ebca6bu ^ uhash(c))))
           * (1.0 / 4294967296.0);
}

// ---------------------------------------------------------------- glyphs

vertex GlyphOut glyph_vertex(uint vid                     [[vertex_id]],
                             uint iid                     [[instance_id]],
                             constant Uniforms &U         [[buffer(0)]],
                             const device Stream *streams [[buffer(1)]])
{
    GlyphOut out;

    const float time       = U.params0.x;
    const float glyphSize  = U.params0.y;
    const float spacing    = U.params0.z;
    const float cycleRate  = U.params0.w;
    const float2 grid      = U.params1.xy;
    const float glyphCount = U.params1.z;
    const float fogFar     = U.params1.w;
    const uint  maxTrail   = uint(U.params2.y);
    const float nearA      = U.params2.z;
    const float nearB      = U.params2.w;

    const uint  sid   = iid / maxTrail;
    const uint  slotU = iid % maxTrail;
    const float slot  = float(slotU);

    const device Stream &S = streams[sid];

    // Slot beyond this stream's current length — push it outside the clip
    // volume so the whole quad is discarded before rasterisation.
    if (slot >= S.len) {
        out.position = float4(2.0, 2.0, 2.0, 1.0);
        out.uv = float2(0.0);
        out.bright = 0.0; out.head = 0.0; out.fog = 0.0;
        return out;
    }

    // Triangle-strip corner: 0=(-,-) 1=(+,-) 2=(-,+) 3=(+,+)
    const float2 corner = float2((vid == 1 || vid == 3) ?  0.5 : -0.5,
                                 (vid >= 2)            ?  0.5 : -0.5);

    const float3 world = float3(S.x, S.y + slot * spacing, S.z);
    float4 viewPos = U.view * float4(world, 1.0);
    const float depth = -viewPos.z;

    // Billboard: expand in view space so every glyph faces the camera.
    viewPos.xy += corner * glyphSize;
    out.position = U.proj * viewPos;

    // Brightness along the trail: hot head, quick shoulder, long dim tail.
    const float f = clamp(slot / max(S.len - 1.0, 1.0), 0.0, 1.0);
    float b = pow(1.0 - f, 1.25) * 0.92 + (1.0 - smoothstep(0.0, 0.28, f)) * 0.38;
    const uint  seedU   = uint(S.seed);          // stored as an exact integer
    const float flicker = h3(seedU, slotU, uint(floor(time * 3.0)));
    b *= 0.82 + 0.18 * flicker;
    b *= S.intensity;

    out.bright = b;
    out.head   = 1.0 - smoothstep(0.0, 1.8, slot);

    // Depth fog, plus a fade-out before glyphs reach the lens so nothing
    // balloons across the screen as it sweeps past.
    float fog = 1.0 - smoothstep(fogFar * 0.30, fogFar, depth);
    fog *= smoothstep(nearA, nearB, depth);
    out.fog = fog;

    // Which glyph, cycling over time.
    const float rate = max(cycleRate * (0.35 + 0.65 * h2(seedU, slotU)) + S.cycleBias, 0.0);
    const float step = floor(time * rate + h2(seedU + 977u, slotU) * 10.0);
    float gi = floor(h3(seedU + 31u, slotU, uint(step)) * glyphCount);
    gi = min(gi, glyphCount - 1.0);

    const float col  = fmod(gi, grid.x);
    const float row  = floor(gi / grid.x);
    const float2 cell = 1.0 / grid;
    // Atlas row 0 is the top of the texture, so +Y on screen maps to -V.
    out.uv = float2((col + (corner.x + 0.5)) * cell.x,
                    (row + (0.5 - corner.y)) * cell.y);

    return out;
}

fragment float4 glyph_fragment(GlyphOut in              [[stage_in]],
                               constant Uniforms &U     [[buffer(0)]],
                               texture2d<float> atlas   [[texture(0)]])
{
    const float mask = atlas.sample(linearSampler, in.uv).a;
    if (mask < 0.004) discard_fragment();

    const float3 c = mix(U.codeColor.rgb, U.highlight.rgb, in.head);
    // The leading glyph burns hotter, as in the original.
    const float gain = in.bright * (1.0 + in.head * 1.5) * in.fog * U.params2.x;
    return float4(c * mask * gain, 1.0);
}

// ------------------------------------------------------------ post chain

vertex PostOut post_vertex(uint vid [[vertex_id]])
{
    // Single oversized triangle covering the viewport.
    const float2 q = float2(float((vid << 1) & 2), float(vid & 2));
    PostOut out;
    out.position = float4(q * 2.0 - 1.0, 0.0, 1.0);
    out.uv       = float2(q.x, 1.0 - q.y);   // Metal texture origin is top-left
    return out;
}

fragment float4 bright_fragment(PostOut in                [[stage_in]],
                                texture2d<float> src      [[texture(0)]],
                                constant float &threshold [[buffer(0)]])
{
    const float3 c = src.sample(postSampler, in.uv).rgb;
    const float  l = dot(c, float3(0.2126, 0.7152, 0.0722));
    const float  k = max(l - threshold, 0.0) / max(l, 1e-4);
    return float4(c * k, 1.0);
}

fragment float4 blur_fragment(PostOut in            [[stage_in]],
                              texture2d<float> src  [[texture(0)]],
                              constant float2 &dir  [[buffer(0)]])
{
    // 9-tap gaussian using linear-sampling weights.
    float3 c = src.sample(postSampler, in.uv).rgb * 0.227027;
    c += (src.sample(postSampler, in.uv + dir * 1.3846).rgb +
          src.sample(postSampler, in.uv - dir * 1.3846).rgb) * 0.316216;
    c += (src.sample(postSampler, in.uv + dir * 3.2308).rgb +
          src.sample(postSampler, in.uv - dir * 3.2308).rgb) * 0.070270;
    return float4(c, 1.0);
}

struct CompositeArgs {
    float4 background;   // rgb = background colour
    float4 amount;       // x = bloom amount
};

fragment float4 composite_fragment(PostOut in                 [[stage_in]],
                                   texture2d<float> scene     [[texture(0)]],
                                   texture2d<float> bloom     [[texture(1)]],
                                   constant CompositeArgs &A  [[buffer(0)]])
{
    const float3 s = scene.sample(postSampler, in.uv).rgb;
    const float3 b = bloom.sample(postSampler, in.uv).rgb;
    float3 c = s + b * A.amount.x;
    c = c / (1.0 + c * 0.32);            // gentle filmic rolloff
    return float4(A.background.rgb + c, 1.0);
}
