// ---------- Ombres en cascade ----------
static int pickCascade(float3 p, constant Frame& F, thread float3& uvz, float margin) {
    for (int c = 0; c < 4; c++) {
        float4 q = F.cascade[c] * float4(p, 1); float3 u = float3(q.x * 0.5 + 0.5, 0.5 - q.y * 0.5, q.z);
        if (all(u.xy > margin) && all(u.xy < 1 - margin) && u.z < 1) { uvz = u; return c; }
    }
    return -1;
}
static float shadow1(float3 p, constant Frame& F, depth2d_array<float> S) {
    float3 u; int c = pickCascade(p, F, u, 0.004); if (c < 0) return 1;
    return S.sample_compare(sCmp, u.xy, uint(c), u.z - 0.12 / F.cascadeInfo[c].y);
}
/// Pénombre à durcissement par contact : la largeur du flou suit la distance entre l'obstacle et le sol.
static float shadowSoft(float3 p, float3 N, float2 px, constant Frame& F, depth2d_array<float> S) {
    float3 L = F.sunDir.xyz; float ndl = saturate(dot(N, L)); float3 u;
    int c = pickCascade(p, F, u, 0.02); if (c < 0) return 1;
    float D = F.cascadeInfo[c].x, Z = F.cascadeInfo[c].y, texel = D * F.cascadeInfo[c].z;
    p += N * texel * (1.2 + 2.0 * (1 - ndl)); float4 q = F.cascade[c] * float4(p, 1); u = float3(q.x * 0.5 + 0.5, 0.5 - q.y * 0.5, q.z);
    float bias = (0.012 + texel * 0.9) / Z;
    if (!on(F, E_SOFT)) return S.sample_compare(sCmp, u.xy, uint(c), u.z - bias);
    const float LS = 0.017; float tanA = min(sqrt(1 - ndl * ndl) / max(ndl, 0.15), 3.0);
    float rot = ign(px, F.misc.x) * 6.2831853, sr = clamp(45.0 * LS, texel * 2, D * 0.03), sum = 0, cnt = 0;
    for (int i = 0; i < 14; i++) {
        float r = sqrt((i + 0.5) / 14.0), a = i * 2.3999632 + rot; float2 o = float2(cos(a), sin(a)) * r * sr / D; float d = S.sample(sPt, u.xy + o, uint(c));
        if (d < u.z - bias - r * sr * tanA * 0.7 / Z) { sum += d; cnt += 1; }
    }
    if (cnt < 0.5) return 1;
    float w = clamp((u.z - sum / cnt) * Z * LS, texel * 0.9, D * 0.03), lit = 0;
    for (int i = 0; i < 22; i++) {
        float r = sqrt((i + 0.5) / 22.0), a = i * 2.3999632 + rot * 1.37 + 1.0; float2 o = float2(cos(a), sin(a)) * r * w / D;
        lit += S.sample_compare(sCmp, u.xy + o, uint(c), u.z - bias - r * w * tanA * 0.7 / Z);
    }
    return lit / 22;
}

// ---------- Répartition des matières au sol ----------
struct Splat { float road, snow, rock, scree, floor_, grass; };
static Splat splatAt(float3 p, float3 N, float rd, float2 nz, constant Tex& T) {
    Splat s; float slope = 1 - N.y, ard = abs(rd), inside = innerMask(p.xz);
    float fo = mix(smoothstep(240.0, 150.0, p.y) * smoothstep(0.42, 0.55, nz.y) * smoothstep(0.35, 0.2, slope), T.forest.sample(sLin, (p.xz + 2048.0) / 4096.0, level(0)).x, inside);
    s.road = (1 - smoothstep(3.3, 4.2, ard + (nz.x - 0.5) * 1.7)) * inside;
    s.snow = smoothstep(-28.0, 30.0, p.y - 262 + (nz.y - 0.5) * 130 - max(0.0, slope - 0.12) * 330) * (1 - 0.92 * smoothstep(0.20, 0.36, slope + (nz.x - 0.5) * 0.16));
    s.rock = smoothstep(0.25, 0.40, slope + (nz.x - 0.5) * 0.18);
    s.scree = max(smoothstep(0.13, 0.25, slope + (nz.y - 0.5) * 0.25) * (0.4 + 0.6 * smoothstep(120.0, 260.0, p.y)), smoothstep(1.7, 0.5, p.y));
    s.scree = max(s.scree, smoothstep(6.4, 4.4, ard + (nz.x - 0.5) * 2.0) * 0.85 * inside) * (1 - s.rock);
    s.floor_ = fo * (1 - s.rock) * (1 - s.scree); s.grass = max(0.0, 1 - s.rock - s.scree - s.floor_);
    float keep = 1 - s.snow; s.rock *= keep; s.scree *= keep; s.floor_ *= keep; s.grass *= keep;
    float k2 = 1 - s.road; s.rock *= k2; s.scree *= k2; s.floor_ *= k2; s.grass *= k2;
    return s;
}
struct Lay { float4 a; float3 dn; float r; float ao; };
static Lay layerTop(int L, float2 uv, float dist, constant Frame& F, constant Tex& T) {
    Lay o; float b = F.proj.z; float4 a = T.matAlb.sample(sAniso, uv, L, bias(b)), n = T.matNra.sample(sAniso, uv, L, bias(b));
    float k = smoothstep(8.0, 70.0, dist) * 0.75; if (k > 0.01) { a = mix(a, T.matAlb.sample(sAniso, uv * 0.173 + 0.37, L), k); n = mix(n, T.matNra.sample(sAniso, uv * 0.173 + 0.37, L), k); }
    if (!on(F, E_TEX)) a = float4(T.matAlb.sample(sRep, uv, L, level(10)).rgb, 0.5);
    float2 t = n.xy * 2 - 1; o.a = a; o.dn = float3(t.x, 0, t.y); o.r = n.z; o.ao = n.w; return o;
}
static Lay layerTri(int L, float3 p, float3 N, float dist, constant Frame& F, constant Tex& T) {
    float3 w = pow(abs(N), 5.0); w /= w.x + w.y + w.z; Lay o; o.a = 0; o.dn = 0; o.r = 0; o.ao = 0;
    if (w.y > 0.02) { Lay q = layerTop(L, p.xz, dist, F, T); o.a += q.a * w.y; o.dn += q.dn * w.y; o.r += q.r * w.y; o.ao += q.ao * w.y; }
    if (w.x > 0.02) { Lay q = layerTop(L, float2(p.z, -p.y), dist, F, T); o.a += q.a * w.x; o.dn += float3(0, -q.dn.z, q.dn.x) * w.x; o.r += q.r * w.x; o.ao += q.ao * w.x; }
    if (w.z > 0.02) { Lay q = layerTop(L, float2(p.x, -p.y), dist, F, T); o.a += q.a * w.z; o.dn += float3(q.dn.x, -q.dn.z, 0) * w.z; o.r += q.r * w.z; o.ao += q.ao * w.z; }
    return o;
}
static void finish(thread Surface& s, constant Frame& F) {
    if (!on(F, E_ROUGH)) s.rough = 0.75;
    if (!on(F, E_AO)) s.ao = 1;
    if (!on(F, E_SSS)) s.sss = 0;
}
static Surface terrainSurface(float3 p, float3 N, constant Frame& F, constant Tex& T) {
    float dist = length(p - F.camPos.xyz); float2 nz = float2(T.noise.sample(sRep, p.xz / 37.0).x, T.noise.sample(sRep, p.xz / 410.0).x);
    float inside = innerMask(p.xz); float2 ruv = (p.xz + 2048.5) / 4096.0; float rd = inside > 0 ? T.road.sample(sLin, ruv, level(0)).x : 60.0;
    Splat sp = splatAt(p, N, rd, nz, T); float ard = abs(rd);
    float rut = sp.road > 0 ? exp(-pow((ard - 0.88 - (nz.x - 0.5) * 0.5) / 0.30, 2.0)) : 0;
    float rs = sp.road * sp.snow * (1 - 0.72 * rut) * smoothstep(0.38, 0.55, nz.x + sp.snow * 0.44); sp.snow = max(sp.snow * (1 - sp.road), rs); sp.road = max(0.0, sp.road - rs);
    float w[6] = {sp.grass, sp.rock, sp.road, sp.snow, sp.floor_, sp.scree}; const float sc[6] = {2.3, 6.5, 3.4, 5.0, 2.6, 3.6}; Lay l[6]; float mx = 0;
    for (int i = 0; i < 6; i++) if (w[i] > 0.015) {
        l[i] = i == 1 ? layerTri(1, p / sc[1], N, dist, F, T) : layerTop(i, p.xz / sc[i], dist, F, T);
        w[i] = w[i] + (l[i].a.a - 0.5) * 0.55 * smoothstep(0.0, 0.25, w[i]) * smoothstep(1.0, 0.75, w[i]); mx = max(mx, w[i]);
    } else w[i] = 0;
    float4 a = 0; float3 dn = 0; float r = 0, ao = 0, sum = 0;
    for (int i = 0; i < 6; i++) if (w[i] > 0) { float k = max(w[i] - mx + 0.22, 0.0); if (k <= 0) continue; a += l[i].a * k; dn += l[i].dn * k; r += l[i].r * k; ao += l[i].ao * k; sum += k; w[i] = k; }
    sum = max(sum, 1e-4); a /= sum; dn /= sum; r /= sum; ao /= sum; float snow = saturate(w[3] / sum), road = saturate(w[2] / sum);
    float macro_ = T.noise.sample(sRep, p.xz / 173.0).z; a.rgb *= mix(1.0, 0.70 + 0.62 * macro_, 1 - snow * 0.8);
    if (road > 0.01) {
        float e = 1.0 / 4096; float2 g = float2(T.road.sample(sLin, ruv + float2(e, 0), level(0)).x - rd, T.road.sample(sLin, ruv + float2(0, e), level(0)).x - rd); g *= sign(rd) * sign(ard - 0.88);
        a.rgb *= 1 - 0.20 * rut * road; a.rgb = mix(a.rgb, a.rgb * float3(1.10, 1.05, 0.95) + 0.012, road * exp(-ard * ard * 6) * 0.8); r = mix(r, r * 0.88, rut * road); dn = mix(dn, dn * 0.7, rut * road);
        dn.xz -= g * rut * abs(ard - 0.88) * 0.9 * road * exp(-dist / 40);
        // Flaques : creux lisses et sombres qui renvoient le ciel.
        float pn = T.noise.sample(sRep, p.xz / 23.0 + 0.21).x + T.noise.sample(sRep, p.xz / 5.0).x * 0.10; float pud = smoothstep(0.735, 0.765, pn + 0.05 * rut) * smoothstep(3.3, 2.2, ard) * smoothstep(190.0, 120.0, p.y) * road, damp = smoothstep(0.66, 0.75, pn) * smoothstep(190.0, 120.0, p.y) * road;
        a.rgb *= 1 - 0.45 * damp; r = mix(r, r * 0.72, damp); r = mix(r, 0.05, pud); dn *= 1 - pud; N = normalize(mix(N, float3(0, 1, 0), pud * 0.9)); ao = mix(ao, 1.0, pud);
    }
    float wet = smoothstep(0.55, 0.05, p.y) * inside; a.rgb *= 1 - 0.5 * wet; r = mix(r, r * 0.45, wet);
    if (inside < 1) { float f = (1 - inside) * (1 - snow) * smoothstep(250.0, 170.0, p.y) * smoothstep(0.40, 0.25, 1 - N.y); a.rgb = mix(a.rgb, float3(0.030, 0.042, 0.017), f * 0.8); }
    Surface s; s.albedo = a.rgb; float ns = mix(1.0, 0.55, smoothstep(60.0, 900.0, dist)) * 1.25; s.N = on(F, E_NRM) ? normalize(N + dn * ns) : N;
    s.rough = r; s.metal = 0; s.ao = ao; s.sss = snow * 0.5; s.emis = 0;
    // Cristaux de neige
    if (snow > 0.5 && dist < 35) { float2 c = floor(p.xz * 90); float h = hash12(c); if (h > 0.994) { s.N = normalize(s.N + (hash22(c + 3.0).xyx - 0.5) * float3(1.2, 0, 1.2)); s.rough = 0.16; } }
    finish(s, F); return s;
}

// ---------- Sorties ----------
struct GOut { float4 alb [[color(0)]]; float2 nrm [[color(1)]]; float4 mat [[color(2)]]; float2 vel [[color(3)]]; };
static GOut encode(Surface s, float4 cur, float4 prv) {
    GOut o; o.alb = float4(saturate(s.albedo), s.ao); o.nrm = octEnc(s.N); o.mat = float4(s.rough, s.metal, s.sss, s.emis);
    float2 a = cur.xy / cur.w, b = prv.xy / prv.w; o.vel = (b - a) * float2(0.5, -0.5); return o;
}
static float3 envSpec(float3 R, float rough, float3 F0, float nv, constant Frame& F, constant Tex& T) {
    float3 e = on(F, E_HDRI) ? T.spec.sample(sLin, R, level(rough * 6)).rgb : float3(0.5);
    float4 c0 = float4(-1, -0.0275, -0.572, 0.022), c1 = float4(1, 0.0425, 1.04, -0.04), r = rough * c0 + c1; float a = min(r.x * r.x, exp2(-9.28 * nv)) * r.x + r.y; float2 ab = float2(-1.04, 1.04) * a + r.zw;
    return e * (F0 * ab.x + ab.y);
}
static float3 fogSimple(float3 c, float3 p, constant Frame& F, constant Tex& T) {
    if (!on(F, E_VOL)) return c; float3 d = p - F.camPos.xyz; float l = length(d); float t = exp(-l * 0.00011);
    return mix(evalSH(float3(0, 1, 0), F) * 0.55, c, t);
}
/// Éclairage direct simplifié, réservé au rendu miroir du lac.
static float4 forwardLit(Surface s, float3 p, constant Frame& F, constant Tex& T) {
    float3 V = normalize(F.camPos.xyz - p); float sh = mountainSun(p, T); float3 c = s.albedo * (F.sunColor.rgb / 3.14159 * saturate(dot(s.N, F.sunDir.xyz)) * sh + evalSH(s.N, F) * skyVis(p.xz, T) * s.ao);
    if (s.sss > 0.5) c += s.albedo * F.sunColor.rgb * sh * 0.10;
    c += envSpec(reflect(-V, s.N), s.rough, mix(float3(0.04), s.albedo, s.metal), saturate(dot(s.N, V)), F, T) * s.ao; c += s.albedo * s.emis * 30;
    return float4(fogSimple(c, p, F, T), 1);
}
#define CLIPW(p) if (F.misc.w > 0.5 && (p).y < -0.03) discard_fragment();

// ---------- Terrain ----------
struct TV { float4 pos [[position]]; float3 wp; float4 cur; float4 prv; };
static float3 terrainVert(uint vid, float4 nd, float2 cam, constant Tex& T) {
    float2 g = float2(vid % 33, vid / 33); float sz = nd.z; float2 xz = nd.xy + g * sz / 32; float d = length(xz - cam);
    float m = saturate((d - 6 * sz * 0.72) / (6 * sz * 0.25)); g -= fract(g * 0.5) * 2 * m; xz = nd.xy + g * sz / 32; return float3(xz.x, terrainH(xz, T), xz.y);
}
vertex TV terrainV(uint vid [[vertex_id]], uint iid [[instance_id]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]], constant float4* nodes [[buffer(2)]], constant float4& lodCam [[buffer(3)]]) {
    TV o; o.wp = terrainVert(vid, nodes[iid], lodCam.xy, T); o.pos = F.viewProj * float4(o.wp, 1); o.cur = F.viewProjNoJ * float4(o.wp, 1); o.prv = F.prevViewProj * float4(o.wp, 1); return o;
}
struct SV { float4 pos [[position]]; float2 uv; float2 px; };
vertex SV terrainS(uint vid [[vertex_id]], uint iid [[instance_id]], constant Tex& T [[buffer(1)]], constant float4* nodes [[buffer(2)]], constant float4& lodCam [[buffer(3)]], constant float4x4& VP [[buffer(4)]]) {
    SV o; o.pos = VP * float4(terrainVert(vid, nodes[iid], lodCam.xy, T), 1); o.uv = 0; o.px = 0; return o;
}
fragment GOut terrainG(TV in [[stage_in]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]]) { return encode(terrainSurface(in.wp, terrainN(in.wp.xz, T), F, T), in.cur, in.prv); }
fragment float4 terrainF(TV in [[stage_in]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]]) { CLIPW(in.wp) return forwardLit(terrainSurface(in.wp, terrainN(in.wp.xz, T), F, T), in.wp, F, T); }

// ---------- Ciel ----------
struct SkyV { float4 pos [[position]]; float4 ndc; };
vertex SkyV skyV(uint id [[vertex_id]]) { SkyV o; float2 p = float2((id << 1) & 2, id & 2) * 2 - 1; o.pos = float4(p, 0, 1); o.ndc = float4(p, 0, 1); return o; }
fragment GOut skyG(SkyV in [[stage_in]], constant Frame& F [[buffer(0)]]) {
    float2 uv = in.pos.xy * F.res.zw; float3 d = viewRay(uv, F); GOut o; o.alb = 0; o.nrm = 0; o.mat = 0;
    float4 a = F.viewProjNoJ * float4(d, 0), b = F.prevViewProj * float4(d, 0); o.vel = (b.xy / b.w - a.xy / a.w) * float2(0.5, -0.5); return o;
}
fragment float4 skyF(SkyV in [[stage_in]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]]) { return float4(skyColor(viewRay(in.pos.xy * F.res.zw, F), F, T), 1); }

// ---------- Arbres ----------
struct TreeV { float4 pos [[position]]; float3 wp; float3 N; float2 uv; float3 tint; float leaf; float inner; float shade; float4 cur; float4 prv; };
static float3 treeTint(float4 rot) {
    float t = rot.z; if (rot.w > 1.5) return mix(float3(0.47, 0.215, 0.026), float3(0.34, 0.25, 0.045), t);
    return mix(float3(0.030, 0.058, 0.024), float3(0.068, 0.092, 0.030), t);
}
static float3 sway(float3 local, float3 root, float size, float time, float wind) {
    float ph = root.x * 0.05 + root.z * 0.07, k = local.y * local.y; return float3(sin(time * 1.1 + ph), 0, cos(time * 0.9 + ph * 1.3)) * k * size * 0.010 * wind + float3(0, sin(time * 3.7 + local.x * 30 + local.z * 23 + ph), 0) * length(local.xz) * size * 0.028 * wind;
}
static float3 treePos(V v, Inst I, float time, float wind, thread float3& n) {
    float3 p = float3(v.p); float c = I.rot.x, s = I.rot.y; p = float3(p.x * c - p.z * s, p.y, p.x * s + p.z * c); float3 q = float3(v.n); n = float3(q.x * c - q.z * s, q.y, q.x * s + q.z * c);
    return I.posScale.xyz + p * I.posScale.w + sway(p, I.posScale.xyz, I.posScale.w, time, wind);
}
vertex TreeV treeV(uint vid [[vertex_id]], uint iid [[instance_id]], constant Frame& F [[buffer(0)]], const device V* vb [[buffer(2)]], const device Inst* ib [[buffer(3)]]) {
    V v = vb[vid]; Inst I = ib[iid]; TreeV o; float3 n; o.wp = treePos(v, I, F.camPos.w, F.misc.z, n); float3 dummy, pp = treePos(v, I, F.camPos.w - F.sunDir.w, F.misc.z, dummy);
    o.N = n; o.uv = float2(v.uv); o.tint = treeTint(I.rot); o.leaf = 1 - v.col.a / 255.0; o.inner = v.p[1]; o.shade = v.col.r / 255.0 * 1.6; o.pos = F.viewProj * float4(o.wp, 1); o.cur = F.viewProjNoJ * float4(o.wp, 1); o.prv = F.prevViewProj * float4(pp, 1); return o;
}
vertex SV treeS(uint vid [[vertex_id]], uint iid [[instance_id]], constant Frame& F [[buffer(0)]], const device V* vb [[buffer(2)]], const device Inst* ib [[buffer(3)]], constant float4x4& VP [[buffer(4)]]) {
    V v = vb[vid]; float3 n; SV o; o.pos = VP * float4(treePos(v, ib[iid], F.camPos.w, F.misc.z, n), 1); o.uv = v.col.a > 127 ? float2(-1) : float2(v.uv); o.px = 0; return o;
}
fragment void treeSF(SV in [[stage_in]], constant Tex& T [[buffer(1)]]) { if (in.uv.x >= 0 && T.branch.sample(sLin, in.uv, bias(-1.0)).a < 0.35) discard_fragment(); }
static Surface treeSurface(TreeV in, bool front, constant Frame& F, constant Tex& T) {
    Surface s; s.metal = 0; s.emis = 0;
    if (in.leaf > 0.5) {
        float4 t = T.branch.sample(sAniso, in.uv, bias(-0.5)); float lod = T.branch.calculate_clamped_lod(sLin, in.uv); if (t.a * (1 + lod * 0.24) < 0.40) discard_fragment();
        if (!on(F, E_TEX)) t.rgb = 0.6; s.albedo = in.tint * (0.18 + 1.75 * t.r) * in.shade; s.N = normalize(in.N + (on(F, E_NRM) ? (t.g - 0.5) * 0.9 * float3(0, 1, 0) + (t.b - 0.5) * 0.9 * float3(in.N.z, 0, -in.N.x) : 0)); s.rough = 0.62; s.sss = 1.0; s.ao = mix(1.0, 0.42, smoothstep(0.35, 1.0, in.uv.y)) * mix(0.75, 1.0, in.inner);
        float sn = smoothstep(245.0, 330.0, in.wp.y) * smoothstep(0.1, 0.7, s.N.y + t.r * 0.5); s.albedo = mix(s.albedo, float3(0.8, 0.84, 0.88), sn * 0.75);
    } else {
        float4 a = T.matAlb.sample(sAniso, in.uv, 6), n = T.matNra.sample(sAniso, in.uv, 6); s.albedo = a.rgb; s.N = normalize(in.N); if (on(F, E_NRM)) s.N = normalize(s.N + cross(float3(0, 1, 0), s.N) * (n.x * 2 - 1) + float3(0, 1, 0) * (n.y * 2 - 1)); s.rough = n.z; s.ao = n.w * 0.7; s.sss = 0;
    }
    finish(s, F); return s;
}
fragment GOut treeG(TreeV in [[stage_in]], bool ff [[front_facing]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]]) { return encode(treeSurface(in, ff, F, T), in.cur, in.prv); }
fragment float4 treeF(TreeV in [[stage_in]], bool ff [[front_facing]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]]) { CLIPW(in.wp) return forwardLit(treeSurface(in, ff, F, T), in.wp, F, T); }

// Capture d'un arbre en imposteur : luminance + alpha, et normale locale.
struct ImpO { float4 a [[color(0)]]; float4 n [[color(1)]]; };
struct ImpV { float4 pos [[position]]; float3 N; float2 uv; float leaf; float h; float shade; };
vertex ImpV impCapV(uint vid [[vertex_id]], const device V* vb [[buffer(2)]]) { V v = vb[vid]; ImpV o; o.pos = float4(v.p[0] / 0.26, v.p[1] * 2 - 1, 0.5 + v.p[2], 1); o.N = float3(v.n); o.uv = float2(v.uv); o.leaf = 1 - v.col.a / 255.0; o.h = v.p[1]; o.shade = v.col.r / 255.0 * 1.6; return o; }
fragment ImpO impCapF(ImpV in [[stage_in]], constant Tex& T [[buffer(1)]]) {
    ImpO o; float l = 0.25; float3 N = normalize(in.N); if (in.leaf > 0.5) { float4 t = T.branch.sample(sLin, in.uv); if (t.a < 0.4) discard_fragment(); l = (0.18 + 1.75 * t.r) * in.shade * 0.5 * mix(1.0, 0.42, smoothstep(0.35, 1.0, in.uv.y)); N = normalize(N + (t.g - 0.5) * 0.9 * float3(0, 1, 0)); }
    o.a = float4(l, in.leaf, 0, 1); o.n = float4(N * 0.5 + 0.5, 1); return o;
}
struct IV { float4 pos [[position]]; float3 wp; float2 uv; float3 tint; float3 R; float3 D; float slice; float4 cur; float4 prv; };
static float3 impPos(uint vid, Inst I, float3 r) { float2 c = float2(vid & 1, vid >> 1); return I.posScale.xyz + (r * (c.x * 2 - 1) * 0.26 + float3(0, c.y, 0)) * I.posScale.w; }
vertex IV impV(uint vid [[vertex_id]], uint iid [[instance_id]], constant Frame& F [[buffer(0)]], const device Inst* ib [[buffer(3)]]) {
    Inst I = ib[iid]; IV o; float3 d = F.camPos.xyz - I.posScale.xyz; d.y = 0; d = normalize(d); float3 r = float3(d.z, 0, -d.x); o.wp = impPos(vid, I, r); o.uv = float2(vid & 1, 1 - (vid >> 1)); if (I.rot.z > 0.5) o.uv.x = 1 - o.uv.x;
    o.tint = treeTint(I.rot); o.R = I.rot.z > 0.5 ? -r : r; o.D = d; o.slice = I.rot.w; o.pos = F.viewProj * float4(o.wp, 1); o.cur = F.viewProjNoJ * float4(o.wp, 1); o.prv = F.prevViewProj * float4(o.wp, 1); return o;
}
struct SIV { float4 pos [[position]]; float2 uv; float slice; };
vertex SIV impS(uint vid [[vertex_id]], uint iid [[instance_id]], constant Frame& F [[buffer(0)]], const device Inst* ib [[buffer(3)]], constant float4x4& VP [[buffer(4)]]) {
    Inst I = ib[iid]; float3 d = normalize(float3(F.sunDir.x, 0, F.sunDir.z)); SIV o; o.pos = VP * float4(impPos(vid, I, float3(d.z, 0, -d.x)), 1); o.uv = float2(vid & 1, 1 - (vid >> 1)); o.slice = I.rot.w; return o;
}
fragment void impSF(SIV in [[stage_in]], constant Tex& T [[buffer(1)]]) { if (T.impA.sample(sLin, in.uv, uint(in.slice + 0.5), bias(-1.0)).a < 0.4) discard_fragment(); }
static Surface impSurface(IV in, constant Frame& F, constant Tex& T) {
    uint sl = uint(in.slice + 0.5); float4 a = T.impA.sample(sLin, in.uv, sl, bias(-0.6)); float lod = T.impA.calculate_clamped_lod(sLin, in.uv); if (a.a * (1 + lod * 0.22) < 0.45) discard_fragment(); a.rgb /= max(a.a, 0.01); float3 n = T.impN.sample(sLin, in.uv, sl).xyz / max(a.a, 0.01) * 2 - 1;
    Surface s; s.albedo = a.g > 0.5 ? in.tint * a.r * 2 : float3(0.09, 0.065, 0.045); s.N = normalize(in.R * n.x + float3(0, n.y, 0) + in.D * n.z); s.rough = 0.7; s.metal = 0; s.sss = 1.0; s.emis = 0; s.ao = mix(0.6, 1.0, 1 - in.uv.y);
    float sn = smoothstep(245.0, 330.0, in.wp.y) * smoothstep(0.1, 0.6, s.N.y + 0.3); s.albedo = mix(s.albedo, float3(0.8, 0.84, 0.88), sn * 0.6); finish(s, F); return s;
}
fragment GOut impG(IV in [[stage_in]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]]) { return encode(impSurface(in, F, T), in.cur, in.prv); }
fragment float4 impF(IV in [[stage_in]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]]) { CLIPW(in.wp) return forwardLit(impSurface(in, F, T), in.wp, F, T); }

// ---------- Rochers ----------
struct RV { float4 pos [[position]]; float3 wp; float3 lp; float3 N; float seed; float4 cur; float4 prv; };
static float3 rockPos(V v, Inst I, thread float3& n) { float c = I.rot.x, s = I.rot.y; float3 p = float3(v.p), q = float3(v.n); n = float3(q.x * c - q.z * s, q.y, q.x * s + q.z * c); return I.posScale.xyz + float3(p.x * c - p.z * s, p.y, p.x * s + p.z * c) * I.posScale.w; }
vertex RV rockV(uint vid [[vertex_id]], uint iid [[instance_id]], constant Frame& F [[buffer(0)]], const device V* vb [[buffer(2)]], const device Inst* ib [[buffer(3)]]) {
    RV o; float3 n; Inst I = ib[iid]; o.wp = rockPos(vb[vid], I, n); o.lp = o.wp - I.posScale.xyz + I.rot.z * 40; o.N = n; o.seed = I.rot.z; o.pos = F.viewProj * float4(o.wp, 1); o.cur = F.viewProjNoJ * float4(o.wp, 1); o.prv = F.prevViewProj * float4(o.wp, 1); return o;
}
vertex SV rockS(uint vid [[vertex_id]], uint iid [[instance_id]], const device V* vb [[buffer(2)]], const device Inst* ib [[buffer(3)]], constant float4x4& VP [[buffer(4)]]) { SV o; float3 n; o.pos = VP * float4(rockPos(vb[vid], ib[iid], n), 1); o.uv = 0; o.px = 0; return o; }
static Surface rockSurface(RV in, constant Frame& F, constant Tex& T) {
    float3 N = normalize(in.N); float dist = length(in.wp - F.camPos.xyz); Lay l = layerTri(1, in.lp / 2.1, N, dist, F, T); Surface s; s.albedo = l.a.rgb * (0.78 + 0.5 * in.seed); float3 dn = l.dn; s.rough = l.r; s.ao = l.ao; s.sss = 0;
    float nz = T.noise.sample(sRep, in.wp.xz / 3.0).x; float moss = smoothstep(0.45, 0.85, N.y + (nz - 0.5) * 1.2) * smoothstep(230.0, 120.0, in.wp.y); Lay m = layerTop(4, in.wp.xz / 1.5, dist, F, T); s.albedo = mix(s.albedo, m.a.rgb * float3(0.9, 1.3, 0.7), moss * 0.7);
    float sn = smoothstep(0.35, 0.6, N.y + (nz - 0.5) * 0.6 + l.a.a * 0.2) * smoothstep(225.0, 290.0, in.wp.y); s.albedo = mix(s.albedo, float3(0.84, 0.87, 0.90), sn); dn *= 1 - 0.7 * sn; s.rough = mix(s.rough, 0.55, sn); s.sss = sn * 0.5;
    float wet = smoothstep(0.5, 0.05, in.wp.y); s.albedo *= 1 - 0.5 * wet; s.rough *= 1 - 0.6 * wet; s.N = on(F, E_NRM) ? normalize(N + dn * 1.2) : N; s.metal = 0; s.emis = 0; finish(s, F); return s;
}
fragment GOut rockG(RV in [[stage_in]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]]) { return encode(rockSurface(in, F, T), in.cur, in.prv); }
fragment float4 rockF(RV in [[stage_in]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]]) { CLIPW(in.wp) return forwardLit(rockSurface(in, F, T), in.wp, F, T); }

// ---------- Herbe : touffes générées dans le vertex shader autour de la caméra ----------
struct GV { float4 pos [[position]]; float3 N; float3 col; float t; float4 cur; float4 prv; };
constant int GRID = 230; constant float GCELL = 0.30;
vertex GV grassV(uint vid [[vertex_id]], uint iid [[instance_id]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]]) {
    GV o; o.pos = float4(0, 0, -1, 1); o.N = 0; o.col = 0; o.t = 0; o.cur = 1; o.prv = 1; float2 center = F.camPos.xz + F.camFwd.xz * 22.0; float2 cell = floor(center / GCELL) + float2(int(iid) % GRID - GRID / 2, int(iid) / GRID - GRID / 2); float2 r = hash22(cell), xz = (cell + r) * GCELL;
    float dist = length(xz - F.camPos.xz), lim = float(GRID) * GCELL * 0.5; float fade = smoothstep(lim, lim * 0.62, length(xz - center)); if (fade <= 0.01) return o; if (dot(xz - F.camPos.xz, F.camFwd.xz) < -4) return o;
    float2 nz = float2(T.noise.sample(sRep, xz / 37.0, level(0)).x, T.noise.sample(sRep, xz / 410.0, level(0)).x); float3 N = terrainN(xz, T); float y = terrainH(xz, T); float rd = T.road.sample(sLin, (xz + 2048.5) / 4096.0, level(0)).x; Splat sp = splatAt(float3(xz.x, y, xz.y), N, rd, nz, T);
    float g = sp.grass + sp.floor_ * 0.22 + sp.scree * 0.10; float r3 = hash12(cell + 7.7); if (r3 > g * 1.1 || y < 0.15) return o;
    uint blade = vid / 9, k = vid % 9; const int row[9] = {0, 0, 1, 1, 0, 1, 1, 1, 2}; const int sd[9] = {0, 1, 0, 0, 1, 1, 0, 1, 0}; float br = hash12(cell + float(blade) * 13.1), a = br * 6.2831853 + blade * 2.4; float2 d = float2(cos(a), sin(a));
    float patch = T.noise.sample(sRep, xz / 9.0, level(0)).z; float hgt = mix(0.10, 0.40, br * br) * (0.35 + 1.25 * patch) * fade * smoothstep(4.0, 6.5, abs(rd)) * mix(0.55, 1.0, g), wid = mix(0.007, 0.013, br) * (1 + dist * 0.055);
    float t = row[k] * 0.5, s = sd[k] ? 1.0 : -1.0; if (row[k] == 2) s = 0; float time = F.camPos.w; float gust = sin(time * 1.7 + xz.x * 0.35 + xz.y * 0.22) * 0.5 + sin(time * 4.3 + xz.x * 1.3 + br * 6) * 0.22; float lean = mix(0.25, 0.85, hash12(cell + blade * 3.3));
    float3 base = float3(xz.x, y - 0.02, xz.y) + float3(d.y, 0, -d.x) * 0.10 * (hash12(cell + blade * 5.5) - 0.3); float3 bend = float3(d.x, 0, d.y) * lean * t * t * hgt + float3(0.8, 0, 0.5) * gust * t * t * hgt * 0.45 * F.misc.z; float3 wp = base + float3(-d.y, 0, d.x) * s * wid * (1 - t * 0.6) + float3(0, 1, 0) * hgt * t + bend;
    float3 bn = normalize(float3(d.x, 0.35, d.y)); o.N = normalize(mix(N, bn, 0.45)); float dry = saturate(0.35 + (nz.x - 0.5) * 2.4 + (br - 0.5) * 0.7); o.col = mix(float3(0.10, 0.145, 0.030), float3(0.43, 0.32, 0.12), dry) * (0.7 + 0.5 * br); o.t = t;
    o.pos = F.viewProj * float4(wp, 1); o.cur = F.viewProjNoJ * float4(wp, 1); o.prv = F.prevViewProj * float4(wp, 1); return o;
}
fragment GOut grassG(GV in [[stage_in]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]]) { Surface s; s.albedo = in.col * mix(0.55, 1.25, in.t); s.N = normalize(in.N); s.rough = 0.6; s.metal = 0; s.ao = mix(0.35, 1.0, in.t); s.sss = 0.9; s.emis = 0; if (!on(F, E_TEX)) s.albedo = float3(0.17, 0.155, 0.05); finish(s, F); return encode(s, in.cur, in.prv); }

// ---------- Maillages : voiture et décors ----------
struct MV { float4 pos [[position]]; float3 wp; float3 lp; float3 N; float3 LN; float2 uv; float4 col; float4 mat; float4 cur; float4 prv; };
vertex MV meshV(uint vid [[vertex_id]], constant Frame& F [[buffer(0)]], const device V* vb [[buffer(2)]], constant Obj& O [[buffer(3)]]) {
    V v = vb[vid]; MV o; float4 w = O.model * float4(float3(v.p), 1); o.wp = w.xyz; o.lp = float3(v.p); o.LN = float3(v.n); o.N = normalize((O.model * float4(float3(v.n), 0)).xyz); o.uv = float2(v.uv); o.col = float4(v.col) / 255; o.mat = float4(v.mat) / 255;
    o.pos = F.viewProj * w; o.cur = F.viewProjNoJ * w; o.prv = F.prevViewProj * (O.prev * float4(float3(v.p), 1)); return o;
}
vertex SV meshS(uint vid [[vertex_id]], const device V* vb [[buffer(2)]], constant Obj& O [[buffer(3)]], constant float4x4& VP [[buffer(4)]]) { SV o; o.pos = VP * (O.model * float4(float3(vb[vid].p), 1)); o.uv = 0; o.px = 0; return o; }
static float dirtMask(float3 lp, float amt, constant Tex& T) {
    float n = T.noise.sample(sRep, float2(lp.x + lp.z * 0.7, lp.y * 0.6 + lp.z * 0.2) * 0.6).x, n2 = T.noise.sample(sRep, float2(lp.x, lp.y + lp.z) * 2.3).z; float low = smoothstep(1.05, 0.15, lp.y); float arch = 0; 
    for (int i = 0; i < 2; i++) { float2 q = float2(lp.x - (i ? -1.27 : 1.27), lp.y - 0.34); arch = max(arch, smoothstep(0.85, 0.42, length(q + float2(0.22, 0)))); } float rear = smoothstep(-1.6, -2.0, lp.x) * 0.7;
    return saturate((low * 0.9 + arch * 0.7 + rear) * amt * 1.35 + (n - 0.62) * 1.3 * amt + (n2 - 0.5) * 0.35 * amt) * saturate(amt * 3);
}
// Couleur de chaque joueur : seules les zones rouges de la livrée changent, le blanc et le noir restent.
static float3 teamColor(float3 a, float slot) {
    if (slot < 0.5) return a;
    const float3 c[4] = {float3(0.787, 0.036, 0.004), float3(0.010, 0.125, 0.62), float3(0.012, 0.36, 0.085), float3(0.78, 0.44, 0.008)};
    float red = saturate((a.r - max(a.g, a.b)) * 2.2), lum = saturate(a.r / 0.78); return mix(a, c[int(slot)] * lum, smoothstep(0.08, 0.55, red));
}
static Surface meshSurface(MV in, constant Obj& O, constant Frame& F, constant Tex& T) {
    Surface s; s.N = normalize(in.N); s.ao = 1; s.metal = in.mat.y; s.rough = in.mat.x; s.sss = in.mat.w * 0.99; s.albedo = in.col.rgb; s.emis = in.mat.z; int id = int(O.params.x); float3 lp = in.lp, ln = normalize(in.LN);
    if (id == 1) {          // carrosserie : livrée projetée par faces
        float2 su = float2((lp.x + 2.16) / 4.38, 1 - (lp.y - 0.10) / 1.46), tu = float2(su.x, (lp.z + 1.02) / 2.04), fu = float2(tu.y, su.y); uint sl; float2 uv; bool side = abs(ln.z) > 0.62;
        if (side) { sl = lp.z > 0 ? 0 : 1; uv = su; } else if (abs(ln.x) > 0.84 || (lp.y < 0.78 && abs(ln.x) > 0.6) || (lp.x < -1.80 && abs(ln.x) > 0.35)) { sl = lp.x > 0 ? 3 : 4; uv = fu; } else { sl = 2; uv = tu; }
        float4 a = T.livery.sample(sLin, uv, sl, bias(-0.7)), m = T.liveryM.sample(sLin, uv, sl, bias(-0.7)); s.albedo = teamColor(a.rgb, O.params.y); s.rough = m.g; s.metal = m.b; float glass = m.r;
        bool well = false; for (int i = 0; i < 2; i++) { float2 q = float2(lp.x - (i ? -1.27 : 1.27), lp.y - 0.355); if (length(q) < 0.415 && abs(lp.z) < 0.905) well = true; }
        if (well || lp.y < 0.235 || (lp.x > 1.86 && lp.y < 0.50 && ln.x < 0.55 && abs(lp.z) < 0.74 && lp.y > 0.31) || (abs(lp.x - 2.0) < 0.06 && lp.y < 0.50 && lp.y > 0.32 && abs(lp.z) < 0.51)) { s.albedo = float3(0.014); s.rough = 0.7; s.metal = 0; glass = 0; s.ao = well ? 0.35 : 0.6; }
        // Optiques
        float hz = abs(lp.z), hy = lp.y - 0.02 * (hz - 0.6); if (lp.x > 1.60 && hy > 0.575 && hy < 0.715 && hz > 0.42 && hz < 0.80 - (2.0 - lp.x) * 0.05) { float2 q = fract(float2(hz * 14, lp.y * 14)) - 0.5; float ed = min(min(hy - 0.575, 0.715 - hy), hz - 0.42); s.albedo = ed < 0.012 ? float3(0.02) : mix(float3(0.55, 0.58, 0.62), float3(0.95), smoothstep(0.4, 0.1, length(q))); s.rough = 0.08; s.metal = 0; s.emis = ed < 0.012 ? 0 : 0.22; glass = 0; }
        if (lp.x < -1.76 && lp.y > 0.74 && lp.y < 0.93 && hz > 0.50 && hz < 0.80) { float ed = min(min(lp.y - 0.74, 0.93 - lp.y), min(hz - 0.50, 0.8 - hz)); s.albedo = ed < 0.010 ? float3(0.02) : float3(0.55, 0.012, 0.008); s.rough = 0.1; s.metal = 0; s.emis = ed < 0.010 ? 0 : 0.09 + 0.17 * O.params.w; glass = 0; }
        if (glass > 0.5) { s.albedo = float3(0.012, 0.014, 0.016); s.rough = 0.05; s.metal = 0; }
        else if (on(F, E_NRM)) { float3 fl = float3(hash12(floor(lp.xz * 700)), hash12(floor(lp.xy * 700)), hash12(floor(lp.zy * 700))) - 0.5; s.N = normalize(s.N + fl * 0.025 * exp(-length(in.wp - F.camPos.xyz) * 0.25)); }
        float d = dirtMask(lp, O.params.z, T) * (glass > 0.5 ? 0.45 : 1.0); s.albedo = mix(s.albedo, float3(0.215, 0.158, 0.105), d * 0.9); s.rough = mix(s.rough, 0.88, d); s.metal *= 1 - d; s.emis *= 1 - 0.5 * d;
    } else {
        if (in.col.a < 0.5) { float4 a = T.signs.sample(sLin, in.uv, bias(-0.5)); s.albedo = a.rgb; }
        if (id == 2 || id == 3) { if (s.emis < 0.01) s.albedo = teamColor(s.albedo, O.params.y); float d = id == 3 ? saturate(O.params.z * 0.9) * (0.35 + 0.65 * T.noise.sample(sRep, lp.xy * 1.7).x) : dirtMask(lp, O.params.z, T); s.albedo = mix(s.albedo, float3(0.205, 0.150, 0.10), d * 0.8); s.rough = mix(s.rough, 0.9, d); s.metal *= 1 - d; }
        else { float n = T.noise.sample(sRep, float2(in.wp.x + in.wp.z, in.wp.y) * 0.7).x; s.albedo *= 0.72 + 0.5 * n; s.rough = saturate(s.rough + (n - 0.5) * 0.25); }
    }
    finish(s, F); return s;
}
fragment GOut meshG(MV in [[stage_in]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]], constant Obj& O [[buffer(3)]]) { return encode(meshSurface(in, O, F, T), in.cur, in.prv); }
fragment float4 meshF(MV in [[stage_in]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]], constant Obj& O [[buffer(3)]]) { CLIPW(in.wp) return forwardLit(meshSurface(in, O, F, T), in.wp, F, T); }
