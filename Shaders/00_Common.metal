#include <metal_stdlib>
using namespace metal;

// Doit rester identique à FrameU dans Renderer.swift.
struct Frame {
    float4x4 viewProj;        // avec gigue sous-pixel
    float4x4 viewProjNoJ;
    float4x4 prevViewProj;
    float4x4 cascade[4];
    float4 cascadeInfo[4];    // x: diamètre monde (m), y: profondeur (m), z: 1/résolution
    float4 camPos;            // w: temps
    float4 camRight;          // w: gigue x (NDC)
    float4 camUp;             // w: gigue y (NDC)
    float4 camFwd;            // w: plan proche
    float4 sunDir;            // w: dt
    float4 sunColor;          // w: visibilité du disque
    float4 res;               // w, h, 1/w, 1/h
    float4 proj;              // P00, P11, biais de mip, exposition fixe
    float4 misc;              // indice d'image, plan de coupe (y), vent, plan de coupe actif
    float4 sh[9];
    float4 carPos;            // xyz, w: saleté
    float4 carFwd;            // xyz, w: frein
    uint4 flags;              // x: effets, y: vue de contrôle, z: étalonnage choisi
};

struct Tex {
    texture2d<float> height;
    texture2d<float> farHeight;
    texture2d<float> nrm;
    texture2d<float> farNrm;
    texture2d<float> road;
    texture2d_array<float> matAlb;
    texture2d_array<float> matNra;
    texture2d<float> noise;
    texture2d<float> forest;
    texture2d<float> sunNear;     // x: altitude à partir de laquelle on voit le soleil, y: part de ciel visible
    texture2d<float> sunFar;
    texturecube<float> sky;
    texturecube<float> spec;
    texture2d<float> branch;
    texture2d_array<float> impA;
    texture2d_array<float> impN;
    texture2d_array<float> livery;
    texture2d_array<float> liveryM;
    texture2d<float> signs;
};

struct V { packed_float3 p; packed_float3 n; packed_float2 uv; uchar4 col; uchar4 mat; };
struct Inst { float4 posScale; float4 rot; };
struct Obj { float4x4 model; float4x4 prev; float4 params; };   // x: identifiant matériau, y: émission
struct Surface { float3 albedo; float3 N; float rough; float metal; float ao; float sss; float emis; };

// Effets commutables, dans l'ordre de la liste affichée en jeu.
enum { E_TEX, E_NRM, E_ROUGH, E_AO, E_HDRI, E_SOFT, E_PLANAR, E_SSS, E_PART, E_VOL, E_MBLUR, E_GRADE };
static bool on(constant Frame& F, int e) { return (F.flags.x >> uint(e)) & 1u; }

constexpr sampler sAniso(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
constexpr sampler sRep(filter::linear, mip_filter::linear, address::repeat);
constexpr sampler sLin(filter::linear, mip_filter::linear, address::clamp_to_edge);
constexpr sampler sPt(filter::nearest, address::clamp_to_edge);
constexpr sampler sCmp(filter::linear, compare_func::less_equal, address::clamp_to_edge);

static float hash12(float2 p) { float3 q = fract(float3(p.xyx) * .1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }
static float2 hash22(float2 p) { float3 q = fract(float3(p.xyx) * float3(.1031, .1030, .0973)); q += dot(q, q.yzx + 33.33); return fract((q.xx + q.yz) * q.zy); }
static float hash13(float3 p) { p = fract(p * .1031); p += dot(p, p.zyx + 31.32); return fract((p.x + p.y) * p.z); }
static float ign(float2 p, float frame) { p += 5.588238 * fmod(frame, 64.0); return fract(52.9829189 * fract(0.06711056 * p.x + 0.00583715 * p.y)); }
static float lum(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

static float bil(texture2d<float> t, float2 c) {
    float2 m = float2(t.get_width() - 1, t.get_height() - 1);
    c = clamp(c, 0.0, m - 0.01);
    float2 i = floor(c), f = c - i; uint2 a = uint2(i);
    return mix(mix(t.read(a).x, t.read(a + uint2(1, 0)).x, f.x), mix(t.read(a + uint2(0, 1)).x, t.read(a + uint2(1, 1)).x, f.x), f.y);
}
static float innerMask(float2 xz) { return 1.0 - smoothstep(1880.0, 2030.0, max(abs(xz.x), abs(xz.y))); }
static float terrainH(float2 xz, constant Tex& T) {
    float k = innerMask(xz);
    float hn = k > 0 ? bil(T.height, xz + 2048.0) : 0;
    if (k >= 1) return hn;
    return mix(bil(T.farHeight, (xz + 8192.0) / 16.0), hn, k);
}
static float3 unpackN(float2 e) { return float3(e.x, sqrt(max(0.0, 1 - dot(e, e))), e.y); }
static float3 terrainN(float2 xz, constant Tex& T) {
    float k = innerMask(xz);
    float2 f = T.farNrm.sample(sLin, (xz + 8200.0) / 16384.0, level(0)).xy;
    if (k > 0) f = mix(f, T.nrm.sample(sLin, (xz + 2048.5) / 4096.0, level(0)).xy, k);
    return unpackN(f);
}
/// Ombre portée des montagnes : bord adouci selon la distance à l'arête qui masque le soleil.
static float mountainSun(float3 p, constant Tex& T) {
    float k = innerMask(p.xz);
    float hf = T.sunFar.sample(sLin, (p.xz + 8192.0) / 16384.0, level(0)).x;
    if (k > 0) hf = mix(hf, T.sunNear.sample(sLin, (p.xz + 2048.0) / 4096.0, level(0)).x, k);
    return smoothstep(hf - 3.0, hf + 9.0, p.y);
}
static float skyVis(float2 xz, constant Tex& T) {
    float k = innerMask(xz);
    float a = T.sunFar.sample(sLin, (xz + 8192.0) / 16384.0, level(0)).y;
    if (k > 0) a = mix(a, T.sunNear.sample(sLin, (xz + 2048.0) / 4096.0, level(0)).y, k);
    return a;
}
static float3 evalSH(float3 n, constant Frame& F) {
    if (!on(F, E_HDRI)) return float3(0.55);
    float3 r = F.sh[0].xyz + F.sh[1].xyz * n.y + F.sh[2].xyz * n.z + F.sh[3].xyz * n.x
        + F.sh[4].xyz * (n.x * n.y) + F.sh[5].xyz * (n.y * n.z) + F.sh[6].xyz * (3 * n.z * n.z - 1) + F.sh[7].xyz * (n.x * n.z) + F.sh[8].xyz * (n.x * n.x - n.y * n.y);
    return max(r, 0.0);
}
static float3 skyColor(float3 d, constant Frame& F, constant Tex& T) {
    if (!on(F, E_HDRI)) return float3(0.42, 0.50, 0.60);
    return T.sky.sample(sLin, d, level(0)).rgb;
}
static float2 octEnc(float3 n) {
    n /= abs(n.x) + abs(n.y) + abs(n.z);
    float2 e = n.xz;
    if (n.y < 0) e = (1 - abs(n.zx)) * select(float2(-1), float2(1), n.xz >= 0);
    return e;
}
static float3 octDec(float2 e) {
    float3 n = float3(e.x, 1 - abs(e.x) - abs(e.y), e.y);
    if (n.y < 0) n.xz = (1 - abs(n.zx)) * select(float2(-1), float2(1), n.xz >= 0);
    return normalize(n);
}
static float3 worldFromDepth(float2 uv, float d, constant Frame& F) {
    float2 ndc = float2(uv.x * 2 - 1, 1 - uv.y * 2) - float2(F.camRight.w, F.camUp.w);
    float z = F.camFwd.w / max(d, 1e-7);
    return F.camPos.xyz + z * (F.camFwd.xyz + F.camRight.xyz * (ndc.x / F.proj.x) + F.camUp.xyz * (ndc.y / F.proj.y));
}
static float3 viewRay(float2 uv, constant Frame& F) {
    float2 ndc = float2(uv.x * 2 - 1, 1 - uv.y * 2) - float2(F.camRight.w, F.camUp.w);
    return normalize(F.camFwd.xyz + F.camRight.xyz * (ndc.x / F.proj.x) + F.camUp.xyz * (ndc.y / F.proj.y));
}

struct FSOut { float4 pos [[position]]; float2 uv; };
vertex FSOut fullscreenV(uint id [[vertex_id]]) {
    FSOut o; float2 p = float2((id << 1) & 2, id & 2);
    o.uv = float2(p.x, 1 - p.y); o.pos = float4(p * 2 - 1, 0, 1); return o;
}
