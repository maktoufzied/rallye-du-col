// ---------- Flou de mouvement (reconstruction par tuiles) ----------
struct MBU { float4 a; };   // x: échelle obturateur, yz: taille sortie, w: rayon max px
kernel void mbTile(texture2d<float, access::write> O [[texture(0)]], texture2d<float> V [[texture(1)]], constant MBU& U [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    float2 n = float2(O.get_width(), O.get_height()); float2 best = 0; float bl = 0; for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) { float2 v = V.sample(sPt, (float2(g) + (float2(x, y) + 0.5) / 8) / n).xy * U.a.x * U.a.yz; float l = dot(v, v); if (l > bl) { bl = l; best = v; } } float l = sqrt(bl); if (l > U.a.w) best *= U.a.w / l; O.write(float4(best, 0, 0), g);
}
kernel void mbNeighbor(texture2d<float, access::write> O [[texture(0)]], texture2d<float> A [[texture(1)]], uint2 g [[thread_position_in_grid]]) {
    float2 b = 0; int2 s = int2(A.get_width(), A.get_height()); for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) { float2 v = A.read(uint2(clamp(int2(g) + int2(x, y), int2(0), s - 1))).xy; if (dot(v, v) > dot(b, b)) b = v; } O.write(float4(b, 0, 0), g);
}
kernel void mbGather(texture2d<float, access::write> O [[texture(0)]], texture2d<float> C [[texture(1)]], texture2d<float> V [[texture(2)]], depth2d<float> D [[texture(3)]], texture2d<float> N [[texture(4)]], constant MBU& U [[buffer(0)]], constant Frame& F [[buffer(1)]], uint2 g [[thread_position_in_grid]]) {
    float2 sz = U.a.yz, uv = (float2(g) + 0.5) / sz; float3 c = C.read(g).rgb; float j = ign(float2(g), F.misc.x) - 0.5; float2 vn = N.sample(sLin, uv + j * 0.4 / float2(N.get_width(), N.get_height())).xy; float ln = length(vn); if (ln < 1.0) { O.write(float4(c, 1), g); return; }
    float2 vc = V.sample(sPt, uv).xy * U.a.x * sz; float lc = min(length(vc), U.a.w), zc = F.camFwd.w / max(D.sample(sPt, uv), 1e-6); const int S = 10; float w = 1 / max(lc, 0.7); float3 s = c * w;
    for (int i = 0; i < S; i++) { float t = ((i + 0.5 + j) / S * 2 - 1); float2 dir = (i & 1) && lc > 0.5 ? vc / max(length(vc), 1e-3) * lc : vn; float2 q = uv + dir * t / sz; if (any(q < 0) || any(q > 1)) continue; float zs = F.camFwd.w / max(D.sample(sPt, q), 1e-6), ls = min(length(V.sample(sPt, q).xy * U.a.x * sz), U.a.w), ds = abs(t) * length(dir); float rel = 0.04 * min(zc, zs) + 0.05; float fg = saturate(1 - (zs - zc) / rel), bg = saturate(1 - (zc - zs) / rel); float k = fg * saturate(1 - ds / max(ls, 0.01)) + bg * saturate(1 - ds / max(lc, 0.01)) + 2 * (1 - smoothstep(0.95 * ls, 1.05 * ls + 0.1, ds)) * (1 - smoothstep(0.95 * lc, 1.05 * lc + 0.1, ds)); s += C.sample(sLin, q).rgb * k; w += k; }
    O.write(float4(s / w, 1), g);
}

// ---------- Halo, exposition ----------
kernel void bloomDown(texture2d<float, access::write> O [[texture(0)]], texture2d<float> A [[texture(1)]], constant float& first [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    float2 uv = (float2(g) + 0.5) / float2(O.get_width(), O.get_height()), e = 1 / float2(A.get_width(), A.get_height()); float3 s = 0; float w = 0; for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) { float3 c = min(A.sample(sLin, uv + float2(x, y) * (first > 0 ? 1.9 : 1.4) * e).rgb, 400.0); if (!all(isfinite(c))) c = 0; float k = (2 - abs(x)) * (2 - abs(y)); if (first > 0) k /= 1 + lum(c) * 0.25; s += c * k; w += k; } O.write(float4(s / w, 1), g);
}
kernel void bloomUp(texture2d<float, access::write> O [[texture(0)]], texture2d<float> Lo [[texture(1)]], texture2d<float> Hi [[texture(2)]], uint2 g [[thread_position_in_grid]]) {
    float2 uv = (float2(g) + 0.5) / float2(O.get_width(), O.get_height()), e = 1 / float2(Lo.get_width(), Lo.get_height()); float3 s = 0; for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) s += Lo.sample(sLin, uv + float2(x, y) * e).rgb * (2 - abs(x)) * (2 - abs(y)) / 16; O.write(float4(mix(Hi.read(g).rgb, s, 0.62), 1), g);
}
kernel void exposure(texture2d<float> A [[texture(0)]], device float* E [[buffer(0)]], constant float2& U [[buffer(1)]], uint2 g [[thread_position_in_grid]]) {
    float s = 0, w = 0; for (int y = 0; y < 24; y++) for (int x = 0; x < 32; x++) { float2 uv = (float2(x, y) + 0.5) / float2(32, 24); float l = lum(A.sample(sLin, uv).rgb), k = exp(-dot(uv - float2(0.5, 0.55), uv - float2(0.5, 0.55)) * 3.5); s += log2(clamp(l, 0.02, 12.0)) * k; w += k; }
    float t = clamp(0.235 * pow(exp2(s / w), -0.56), 0.12, 0.95); if (!(E[0] > 0.001) || U.y > 0.5) E[0] = t; else E[0] = E[0] * pow(t / E[0], 1 - exp(-U.x * 1.6));
}
fragment float4 finalF(FSOut in [[stage_in]], texture2d<float> C [[texture(0)]], texture2d<float> B [[texture(1)]], texture3d<float> LUT [[texture(2)]], const device float* E [[buffer(0)]], constant Frame& F [[buffer(1)]]) {
    float2 uv = in.uv, q = uv - 0.5; if (F.flags.y) { float3 c = C.sample(sLin, uv).rgb; return float4(F.flags.y == 1 ? pow(saturate(c), 1 / 2.2) : saturate(c), 1); }
    bool gr = on(F, E_GRADE); float ca = gr ? dot(q, q) * 0.0022 : 0; float3 c = float3(C.sample(sLin, uv + q * ca).r, C.sample(sLin, uv).g, C.sample(sLin, uv - q * ca).b);
    float2 e = 1 / float2(C.get_width(), C.get_height()); float3 nb = (C.sample(sLin, uv + float2(e.x, 0)).rgb + C.sample(sLin, uv - float2(e.x, 0)).rgb + C.sample(sLin, uv + float2(0, e.y)).rgb + C.sample(sLin, uv - float2(0, e.y)).rgb) * 0.25; float ex = E[0]; float3 h = c + (c - nb) * 0.45 / (1 + 2 * lum(abs(c - nb)) * ex); c = max(h, 0.0); c = mix(c, B.sample(sLin, uv).rgb, 0.055) * ex;
    if (!gr) return float4(pow(saturate(c * 1.6), 1 / 2.2), 1);
    c *= 1 - 0.55 * smoothstep(0.18, 0.62, dot(q, q) * 1.15); float3 l = saturate((log2(max(c, 0.001)) + 10) / 16); c = LUT.sample(sLin, l * 32 / 33 + 0.5 / 33).rgb; float n = hash12(in.pos.xy + fract(F.camPos.w) * 517) - 0.5; c += n * 0.018 * (1 - 0.6 * lum(c)); return float4(saturate(c), 1);
}
