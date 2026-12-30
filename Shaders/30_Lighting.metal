// ---------- Occlusion ambiante par horizon (GTAO) ----------
kernel void gtao(texture2d<float, access::write> O [[texture(0)]], depth2d<float> D [[texture(1)]], texture2d<float> N [[texture(2)]], constant Frame& F [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    float2 sz = float2(O.get_width(), O.get_height()), uv = (float2(g) + 0.5) / sz; float d = D.sample(sPt, uv); if (d <= 0) { O.write(1.0, g); return; }
    float3 p = worldFromDepth(uv, d, F), n = octDec(N.sample(sPt, uv).xy), v = normalize(F.camPos.xyz - p); float vz = F.camFwd.w / d; if (vz > 350) { O.write(1.0, g); return; } p += n * vz * 0.0015;
    float R = clamp(vz * 0.09, 0.55, 3.5), rp = min(R * F.proj.y * 0.5 * sz.y / vz, sz.y * 0.16); if (rp < 1.5) { O.write(1.0, g); return; }
    float n0 = ign(float2(g), F.misc.x), n1 = fract(n0 * 7.13 + hash12(float2(g) + F.misc.x)); float vis = 0; const int SL = 2, ST = 5;
    for (int s = 0; s < SL; s++) {
        float ph = (s + n0) / SL * 3.14159265; float2 dir = float2(cos(ph), sin(ph)); float3 wd = F.camRight.xyz * dir.x - F.camUp.xyz * dir.y; float3 od = wd - dot(wd, v) * v, ax = normalize(cross(wd, v)), pn = n - ax * dot(n, ax); float pl = length(pn); float cn = saturate(dot(pn, v) / max(pl, 1e-4)), sg = sign(dot(od, pn)), ga = sg * acos(cn); float2 h = float2(-1);
        for (int sd = 0; sd < 2; sd++) for (int k = 0; k < ST; k++) {
            float t = (k + n1) / ST; t = t * t; float2 q = uv + (sd ? 1.0 : -1.0) * dir * (t * rp + 1.2) / sz; if (any(q < 0) || any(q > 1)) break; float dq = D.sample(sPt, q); if (dq <= 0) continue; float3 w = worldFromDepth(q, dq, F) - p; float l = length(w); float fo = saturate(1 - l / R); float c = dot(w / l, v); h[sd] = max(h[sd], mix(-1.0, c, fo * fo * (3 - 2 * fo) > 0 ? sqrt(fo) : 0));
        }
        float h0 = -acos(h.x), h1 = acos(h.y); h0 = ga + max(h0 - ga, -1.5708); h1 = ga + min(h1 - ga, 1.5708); vis += pl * 0.25 * ((cn + 2 * h0 * sin(ga) - cos(2 * h0 - ga)) + (cn + 2 * h1 * sin(ga) - cos(2 * h1 - ga)));
    }
    O.write(pow(saturate(vis / SL), 1.35), g);
}
kernel void aoBlur(texture2d<float, access::write> O [[texture(0)]], texture2d<float> A [[texture(1)]], depth2d<float> D [[texture(2)]], constant Frame& F [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    float2 sz = float2(O.get_width(), O.get_height()), uv = (float2(g) + 0.5) / sz; float z = F.camFwd.w / max(D.sample(sPt, uv), 1e-7), s = 0, w = 0;
    for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) { float2 q = uv + float2(x, y) / sz; float zq = F.camFwd.w / max(D.sample(sPt, q), 1e-7), k = exp(-abs(zq - z) / (0.02 * z + 0.02)); s += A.sample(sPt, q).x * k; w += k; }
    O.write(s / w, g);
}

// ---------- Éclairage différé ----------
static float3 sunSpec(float3 N, float3 V, float3 L, float rough, float3 F0) {
    float3 H = normalize(V + L); float nl = saturate(dot(N, L)), nv = max(dot(N, V), 1e-3), nh = saturate(dot(N, H)), vh = saturate(dot(V, H)); float a = max(rough * rough, 0.0025), a2 = a * a; float d = nh * nh * (a2 - 1) + 1, D = a2 / (3.14159 * d * d), Vis = 0.5 / max(nl * sqrt(nv * nv * (1 - a2) + a2) + nv * sqrt(nl * nl * (1 - a2) + a2), 1e-4);
    return min(D * Vis, 60.0) * (F0 + (1 - F0) * pow(1 - vh, 5.0)) * nl;
}
struct LOut { float4 dif [[color(0)]]; float4 spc [[color(1)]]; };
fragment LOut lightF(FSOut in [[stage_in]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]], depth2d<float> Dp [[texture(0)]], texture2d<float> G0 [[texture(1)]], texture2d<float> G1 [[texture(2)]], texture2d<float> G2 [[texture(3)]], texture2d<float> AO [[texture(4)]], depth2d_array<float> S [[texture(5)]]) {
    uint2 px = uint2(in.pos.xy); LOut o; float d = Dp.read(px); float2 uv = in.pos.xy * F.res.zw; float3 L = F.sunDir.xyz;
    if (d <= 0) {
        float3 r = viewRay(uv, F); float mu = dot(r, L); float3 c = skyColor(r, F, T); float cloud = saturate(1.6 - lum(c) * 0.10); c += F.sunColor.rgb * (900 * smoothstep(0.99996, 0.999985, mu)) * cloud * (r.y > 0 ? 1.0 : 0.0) * 0.4; o.dif = float4(min(c, 900.0), 0); o.spc = 0; return o;
    }
    float4 a = G0.read(px), m = G2.read(px); float3 N = octDec(G1.read(px).xy), P = worldFromDepth(uv, d, F), V = normalize(F.camPos.xyz - P); float rough = max(m.x, 0.04), metal = m.y, sss = m.z; bool leaf = sss > 0.6; float snow = leaf ? 0 : sss * 2; float ssao = on(F, E_AO) ? AO.sample(sLin, uv).x : 1.0;
    float ao = min(ssao, a.a); float3 F0 = mix(float3(leaf ? 0.025 : 0.04), a.rgb, metal), alb = a.rgb * (1 - metal); float nl = dot(N, L); float3 SN = leaf ? normalize(N + L * 0.6) : N; float sh = mountainSun(P, T); if (sh > 0) sh *= shadowSoft(P, SN, in.pos.xy, F, S); 
    float3 sun = F.sunColor.rgb; float3 E;
    if (leaf) {   // feuillage : diffusion enveloppante + lumière qui traverse
        float wrap = saturate((nl + 0.45) / 1.45); wrap *= wrap; float tr = pow(saturate(dot(V, -normalize(L + N * 0.25))), 3.0); float3 tint = mix(float3(1.15, 1.05, 0.55), float3(0.25, 0.28, 0.32), smoothstep(0.12, 0.40, a.b)); E = sun / 3.14159 * sh * (wrap + (tint * (0.30 * saturate(-nl + 0.3) + 1.5 * tr)) * mix(0.5, 1.0, ssao));
    } else if (snow > 0.01) {  // neige : le bleu voyage plus loin que le rouge, le terminateur se teinte
        float3 w = float3(0.10, 0.17, 0.30) * snow; float3 wr = saturate((nl + w) / ((1 + w) * (1 + w))); E = sun / 3.14159 * wr * sh; 
    } else E = sun / 3.14159 * saturate(nl) * sh;
    float sv = skyVis(P.xz, T); float3 mb = max(float3(ao), ((ao * (2.0404 * a.rgb - 0.3324) - (4.7951 * a.rgb - 0.6417)) * ao + (2.7552 * a.rgb + 0.6903)) * ao); float3 amb = evalSH(N, F) * mb * mix(0.35, 1.0, sv); amb += sun * 0.030 * saturate(0.55 - 0.45 * N.y) * ao * float3(1.0, 0.86, 0.62); if (leaf) amb *= 1.15;
    float3 R = reflect(-V, N); float nv = saturate(dot(N, V)); float so = saturate(pow(nv + ao, exp2(-16 * rough - 1)) - 1 + ao); float3 sp = sunSpec(N, V, L, rough, F0) * sun * sh * (leaf ? 0.35 : 1.0) + envSpec(R, rough, F0, nv, F, T) * so * mix(0.3, 1.0, sv);
    o.dif = float4(alb * (E + amb), snow > 0.55 ? 1 : 0); o.spc = float4(sp + a.rgb * m.w * m.w * 90, 1);
    uint dbg = F.flags.y; if (dbg) { float3 c = dbg == 1 ? a.rgb : dbg == 2 ? N * 0.5 + 0.5 : dbg == 3 ? float3(m.x) : dbg == 4 ? float3(ao) : dbg == 5 ? float3(sh) : float3(sss); o.dif = float4(c, 0); o.spc = 0; }
    return o;
}
/// Diffusion sous la surface en espace écran : la lumière diffuse de la neige s'étale, le bleu plus loin que le rouge.
kernel void sssCombine(texture2d<float, access::write> O [[texture(0)]], texture2d<float> Df [[texture(1)]], texture2d<float> Sp [[texture(2)]], depth2d<float> Dp [[texture(3)]], texture2d<float> Al [[texture(4)]], constant Frame& F [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    float4 c = Df.read(g); float3 r = c.rgb;
    if (c.a > 0.5 && on(F, E_SSS) && F.flags.y == 0) {
        float z = F.camFwd.w / max(Dp.read(g), 1e-7), pw = F.proj.y * 0.5 * F.res.y / z; float3 rad = float3(0.035, 0.060, 0.115);
        if (rad.z * pw > 0.7) { float3 s = 0, w = 0; float ro = ign(float2(g), F.misc.x) * 6.2831853; for (int i = 0; i < 20; i++) { float q = (i + 0.5) / 20, a = i * 2.3999632 + ro, l = q * 2.6 * rad.z; int2 h = int2(float2(g) + 0.5 + float2(cos(a), sin(a)) * l * pw); if (any(h < 0) || h.x >= int(F.res.x) || h.y >= int(F.res.y)) continue; float4 v = Df.read(uint2(h)); if (v.a < 0.5) continue; float zq = F.camFwd.w / max(Dp.read(uint2(h)), 1e-7), e = length(float2(l, (zq - z))); float3 k = exp(-e / rad) / rad * l; s += v.rgb / max(Al.read(uint2(h)).rgb, 0.04) * k; w += k; } if (w.z > 0) r = mix(c.rgb, s / max(w, 1e-5) * Al.read(g).rgb, 0.85 * saturate(w / 0.5)); }
    }
    O.write(float4(r + Sp.read(g).rgb, 1), g);
}

// ---------- Eau : réflexion planaire + réfraction ----------
struct WV { float4 pos [[position]]; float3 wp; float4 cur; float4 prv; };
vertex WV waterV(uint vid [[vertex_id]], constant Frame& F [[buffer(0)]]) { const float2 q[6] = {float2(-1, -1), float2(1, -1), float2(1, 1), float2(-1, -1), float2(1, 1), float2(-1, 1)}; WV o; o.wp = float3(q[vid].x * 720, 0, -1200 + q[vid].y * 480); o.pos = F.viewProj * float4(o.wp, 1); o.cur = F.viewProjNoJ * float4(o.wp, 1); o.prv = F.prevViewProj * float4(o.wp, 1); return o; }
struct WOut { float4 col [[color(0)]]; float2 vel [[color(1)]]; };
fragment WOut waterF(WV in [[stage_in]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]], texture2d<float> Sc [[texture(0)]], depth2d<float> Dp [[texture(1)]], texture2d<float> Rf [[texture(2)]], depth2d_array<float> S [[texture(3)]]) {
    float2 uv = in.pos.xy * F.res.zw; float t = F.camPos.w; float3 P = in.wp, V = normalize(F.camPos.xyz - P); float dist = length(F.camPos.xyz - P); float2 g = 0; const float2 dirs[4] = {float2(0.8, 0.6), float2(-0.5, 0.86), float2(0.2, -0.98), float2(-0.95, -0.3)}; const float sc[4] = {11, 4.3, 1.7, 0.63}, am[4] = {0.5, 0.42, 0.30, 0.16};
    for (int i = 0; i < 4; i++) { float2 q = P.xz / sc[i] / 4 + dirs[i] * t * 0.022 / sqrt(sc[i]); float e = 1.0 / 512; float l = clamp(log2(dist / sc[i] * 0.6), 0.0, 6.0); float c = T.noise.sample(sRep, q, level(l)).x; g += am[i] * float2(T.noise.sample(sRep, q + float2(e, 0), level(l)).x - c, T.noise.sample(sRep, q + float2(0, e), level(l)).x - c); }
    float2 rel = P.xz - F.carPos.xz; float rc = length(rel); float wake = exp(-max(0.0, rc - 1.5) * 0.35) * smoothstep(9.0, 3.0, rc); g += rel / max(rc, 0.1) * sin(rc * 6 - t * 14) * 0.05 * wake * step(F.carPos.y, 1.2); float3 N = normalize(float3(-g.x * 1.9, 1, -g.y * 1.9));
    float zs = F.camFwd.w / max(Dp.sample(sPt, uv), 1e-7), zw = in.pos.w; float dep = max(0.0, zs - zw); float2 off = N.xz * float2(1, -1) * 0.05 * saturate(dep * 0.6) / (1 + dist * 0.03); float zr = F.camFwd.w / max(Dp.sample(sPt, uv + off), 1e-7); if (zr < zw) { off = 0; zr = zs; } 
    float path = max(0.0, zr - zw) / max(dot(-V, F.camFwd.xyz), 0.1); float3 bot = Sc.sample(sLin, uv + off).rgb; float3 absn = exp(-path * float3(0.42, 0.135, 0.105)); float sh = mountainSun(P, T) * shadow1(P, F, S); float3 scat = float3(0.010, 0.040, 0.043) * (F.sunColor.rgb * sh * F.sunDir.y * 0.32 + evalSH(float3(0, 1, 0), F) * 1.2); float3 under = bot * absn + scat * (1 - absn);
    float fr = 0.02 + 0.98 * pow(1 - saturate(dot(N, V)), 5.0); float3 R = reflect(-V, N); R.y = abs(R.y); float3 refl = on(F, E_PLANAR) ? Rf.sample(sLin, clamp(uv + float2(N.x, N.z) * float2(0.55, 0.35) / (1 + dist * 0.012), 0.002, 0.998)).rgb : skyColor(R, F, T) * 0.9; float3 glint = sunSpec(N, V, F.sunDir.xyz, 0.075, float3(0.02)) * F.sunColor.rgb * sh;
    float foam = smoothstep(0.16, 0.0, path * V.y + 0.03) * smoothstep(0.45, 0.62, T.noise.sample(sRep, P.xz / 2.2 + t * 0.012).x + 0.10); foam = max(foam, 0.6 * wake * step(F.carPos.y, 1.2) * smoothstep(0.60, 0.74, T.noise.sample(sRep, P.xz / 0.55 - t * 0.09).x) * smoothstep(3.6, 1.4, rc)); float3 c = mix(under, refl, fr) + glint; c = mix(c, 0.65 * (F.sunColor.rgb / 3.14159 * sh * F.sunDir.y + evalSH(float3(0, 1, 0), F)), foam * 0.38);
    float shore = smoothstep(0.0, 0.05, path * V.y); c = mix(bot, c, shore); WOut o; if (F.flags.y) c = N * 0.5 + 0.5; o.col = float4(c, 1); o.vel = (in.prv.xy / in.prv.w - in.cur.xy / in.cur.w) * float2(0.5, -0.5); return o;
}

// ---------- Éclairage volumétrique ----------
kernel void volumetric(texture2d<float, access::write> O [[texture(0)]], depth2d<float> D [[texture(1)]], depth2d_array<float> S [[texture(2)]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]], uint2 g [[thread_position_in_grid]]) {
    float2 sz = float2(O.get_width(), O.get_height()), uv = (float2(g) + 0.5) / sz; float d = D.sample(sPt, uv); float3 r = viewRay(uv, F); float len = d > 0 ? length(worldFromDepth(uv, d, F) - F.camPos.xyz) : 14000; float maxT = min(len, 9000.0); const int N = 32; float j = ign(float2(g), F.misc.x); float mu = dot(r, F.sunDir.xyz);
    float ph = 0.72 * 0.0796 * (1 - 0.5476) / pow(1.5476 - 1.48 * mu, 1.5) + 0.28 * 0.0796 * (1 + 0.3 * mu); float3 sun = F.sunColor.rgb * ph, amb = evalSH(float3(0, 1, 0), F) * 0.34; float3 L = 0; float Tr = 1, prev = 0;
    for (int i = 0; i < N; i++) {
        float e = float(i + 1) / N, t1 = maxT * e * e * e * 0.86 + maxT * e * 0.14; float ds = t1 - prev, t = prev + ds * j; prev = t1; float3 p = F.camPos.xyz + r * t; float hz = exp(-max(p.y, 0.0) / 900) * 0.000085; float gy = terrainH(p.xz, T), ab = max(0.0, p.y - max(gy, 0.0)); float n = T.noise.sample(sRep, p.xz / 330 + F.camPos.w * float2(0.0012, 0.0007), level(1)).x;
        float valley = exp(-max(p.y, 0.0) / 42) * exp(-ab / 26) * 0.0032 * smoothstep(0.36, 0.72, n), wood = exp(-ab / 17) * 0.0016 * smoothstep(300.0, 170.0, p.y) * (0.35 + n), summit = smoothstep(235.0, 330.0, p.y) * exp(-ab / 20) * 0.0011 * n * 1.6; float sg = hz + valley + wood + summit; if (sg < 1e-7) continue;
        float sh = mountainSun(p, T); if (sh > 0 && t < 520) sh *= shadow1(p, F, S); float a = exp(-sg * ds); float3 src = sun * sh * 1.15 + amb; L += Tr * (1 - a) * src; Tr *= a;
    }
    if (d <= 0) { float k = smoothstep(0.0, 0.22, r.y); L *= mix(0.75, 0.35, k); Tr = mix(Tr, 1.0, 0.35 + 0.5 * k); }
    O.write(float4(L, Tr), g);
}
kernel void volBlur(texture2d<float, access::write> O [[texture(0)]], texture2d<float> A [[texture(1)]], depth2d<float> D [[texture(2)]], constant Frame& F [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    float2 sz = float2(O.get_width(), O.get_height()), uv = (float2(g) + 0.5) / sz; float z = F.camFwd.w / max(D.sample(sPt, uv), 1e-6); float4 s = 0; float w = 0;
    for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) { float2 q = uv + float2(x, y) * 1.4 / sz; float zq = F.camFwd.w / max(D.sample(sPt, q), 1e-6), k = exp(-abs(zq - z) / (0.06 * z + 0.05)) * exp(-(x * x + y * y) * 0.18); s += A.sample(sLin, q) * k; w += k; }
    O.write(s / w, g);
}
fragment float4 volApply(FSOut in [[stage_in]], texture2d<float> A [[texture(0)]], depth2d<float> D [[texture(1)]], constant Frame& F [[buffer(0)]]) {
    float2 uv = in.pos.xy * F.res.zw, sz = float2(A.get_width(), A.get_height()); float z = F.camFwd.w / max(D.read(uint2(in.pos.xy)), 1e-6); float2 b = floor(uv * sz - 0.5), f = uv * sz - 0.5 - b; float4 s = 0; float w = 0;
    for (int i = 0; i < 4; i++) { float2 o = float2(i & 1, i >> 1), q = (b + o + 0.5) / sz; float zq = F.camFwd.w / max(D.sample(sPt, q), 1e-6), k = mix(1 - f.x, f.x, o.x) * mix(1 - f.y, f.y, o.y) * (1 / (0.02 + abs(zq - z) / z)) + 1e-5; s += A.sample(sPt, q) * k; w += k; } return s / w;
}

// ---------- Particules ----------
struct Part { float4 posSize; float4 col; float4 misc; };   // misc: rotation, type, âge 0-1, graine
struct PV { float4 pos [[position]]; float2 q; float4 col; float3 misc; float vz; };
vertex PV partV(uint vid [[vertex_id]], uint iid [[instance_id]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]], const device Part* pb [[buffer(2)]], depth2d_array<float> S [[texture(0)]]) {
    Part p = pb[iid]; float2 q = float2(vid & 1, vid >> 1) * 2 - 1; float c = cos(p.misc.x), s = sin(p.misc.x); float2 r = float2(q.x * c - q.y * s, q.x * s + q.y * c) * p.posSize.w; float3 P = p.posSize.xyz, w = P + F.camRight.xyz * r.x + F.camUp.xyz * r.y; PV o; o.pos = F.viewProj * float4(w, 1); o.q = q; o.vz = o.pos.w;
    float3 V = normalize(F.camPos.xyz - P); float sh = mountainSun(P, T) * (0.5 * shadow1(P + F.sunDir.xyz * 0.3, F, S) + 0.5 * shadow1(P + float3(0, p.posSize.w * 0.6, 0), F, S)); float mu = dot(-V, F.sunDir.xyz), ph = 0.55 + 1.5 * pow(saturate(mu), 6.0); float3 E = F.sunColor.rgb / 3.14159 * sh * ph * 0.62 + evalSH(float3(0, 1, 0), F) * mix(0.4, 0.9, skyVis(P.xz, T)); o.col = float4(p.col.rgb * E, p.col.a); o.misc = float3(p.misc.y, p.misc.z, p.misc.w); return o;
}
struct POut { float4 col [[color(0)]]; float4 react [[color(1)]]; };
fragment POut partF(PV in [[stage_in]], constant Frame& F [[buffer(0)]], constant Tex& T [[buffer(1)]], depth2d<float> D [[texture(0)]]) {
    float r = length(in.q), a; int k = int(in.misc.x + 0.5); if (k == 0 || k == 1) { float2 uv = in.q * 0.17 + in.misc.z; float n = T.noise.sample(sRep, uv).x * 0.65 + T.noise.sample(sRep, uv * 2.7 + in.misc.y * 0.12).z * 0.45; a = smoothstep(1.0, 0.15, r) * smoothstep(0.22 + 0.42 * in.misc.y, 0.95, n + (1 - r) * 0.45); } else if (k == 2) { float n = T.noise.sample(sRep, in.q * 0.4 + in.misc.z).x; a = smoothstep(0.9, 0.2, r + (n - 0.5) * 1.3); } else if (k == 3) a = smoothstep(0.75, 0.6, r + (T.noise.sample(sRep, in.q * 0.2 + in.misc.z).x - 0.5)); else a = smoothstep(1.0, 0.0, r);
    float z = F.camFwd.w / max(D.read(uint2(in.pos.xy)), 1e-6); a *= in.col.a * saturate((z - in.vz) / (k <= 1 ? 0.7 : 0.08)) * saturate((in.vz - 0.35) * 1.6); POut o; o.col = float4(in.col.rgb * a, a); o.react = float4(saturate(a * 0.8)); return o;
}
