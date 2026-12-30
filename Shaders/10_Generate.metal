// ---------- Bruits périodiques ----------
static float2 pgrad(int2 c, int per, float seed) {
    c = ((c % per) + per) % per;
    float a = hash12(float2(c) + seed * 17.13) * 6.2831853; return float2(cos(a), sin(a));
}
static float pnoise(float2 p, int per, float seed) {
    int2 i = int2(floor(p)); float2 f = fract(p), u = f * f * f * (f * (f * 6 - 15) + 10);
    float a = dot(pgrad(i, per, seed), f), b = dot(pgrad(i + int2(1, 0), per, seed), f - float2(1, 0));
    float c = dot(pgrad(i + int2(0, 1), per, seed), f - float2(0, 1)), d = dot(pgrad(i + int2(1, 1), per, seed), f - 1);
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y) * 1.5;
}
static float pfbm(float2 uv, int per, int oct, float seed, float gain = 0.5) {
    float s = 0, a = 0.5; for (int i = 0; i < oct; i++) { s += a * pnoise(uv * per, per, seed + i); per *= 2; a *= gain; } return s;
}
struct Cell { float f1, f2, id; float2 d; };
static Cell worley(float2 uv, int per, float seed, float jit = 0.9) {
    float2 p = uv * per; int2 i = int2(floor(p)); float2 f = fract(p); Cell c; c.f1 = 9; c.f2 = 9; c.id = 0; c.d = 0;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        int2 g = int2(x, y), k = (((i + g) % per) + per) % per;
        float2 o = 0.5 + (hash22(float2(k) + seed * 7.7) - 0.5) * jit, r = float2(g) + o - f; float d = length(r);
        if (d < c.f1) { c.f2 = c.f1; c.f1 = d; c.d = r; c.id = hash12(float2(k) + seed * 3.1 + 0.5); } else if (d < c.f2) c.f2 = d;
    }
    return c;
}

// Couches : 0 prairie, 1 roche, 2 piste, 3 neige, 4 sous-bois, 5 éboulis, 6 écorce
struct MatS { float h; float3 c; float r; };
static float stones(float2 uv, int per, float seed, float fill, thread float& id) {
    Cell c = worley(uv, per, seed, 0.8); id = c.id;
    float size = mix(0.25, 0.62, c.id) * fill; float e = c.f2 - c.f1;
    return smoothstep(0.0, 0.28, e) * sqrt(saturate(1 - pow(c.f1 / size, 2.0)));
}
static MatS matEval(int L, float2 uv) {
    MatS m; float n1 = pfbm(uv, 4, 6, 1), n2 = pfbm(uv, 16, 5, 9), n3 = pfbm(uv, 64, 3, 21); float id = 0;
    if (L == 0) {            // prairie : brins couchés dans plusieurs directions
        float h = 0;
        for (int k = 0; k < 5; k++) {
            float2 q = uv + 0.015 * float2(pnoise(uv * 8, 8, k + 3.), pnoise(uv * 8, 8, k + 11.));
            int2 d = k == 0 ? int2(90, 14) : k == 1 ? int2(14, 90) : k == 2 ? int2(70, 40) : k == 3 ? int2(-40, 74) : int2(-84, 28);
            float2 r = float2(q.x * d.x + q.y * d.y, -q.x * d.y * 0.25 + q.y * d.x * 0.25);
            r.y = floor(r.y * 1.0) * 0.37 + r.y;
            float s = pow(saturate(0.5 + 0.5 * sin(6.2831853 * r.x + 5 * pnoise(uv * 32, 32, k + 40.))), 3.0);
            h = max(h, s * (0.55 + 0.45 * hash12(float2(k, 3))) * smoothstep(-0.25, 0.3, pnoise(uv * 24, 24, k + 70.)));
        }
        m.h = h * 0.7 + 0.3 * (n1 + 0.5);
        float3 dry = float3(0.30, 0.235, 0.095), grn = float3(0.105, 0.135, 0.035), soil = float3(0.085, 0.06, 0.035);
        m.c = mix(grn, dry, saturate(0.42 + n1 * 1.3 + n2 * 0.6)) * (0.45 + 0.85 * h); m.c = mix(soil, m.c, smoothstep(0.12, 0.42, m.h));
        m.r = 0.86 - 0.12 * h;
    } else if (L == 1) {     // roche : strates, fractures et lichens
        float2 w = uv + 0.05 * float2(pfbm(uv, 4, 4, 31), pfbm(uv, 4, 4, 37));
        float r = 0, a = 0.5; int p = 4; for (int i = 0; i < 6; i++) { r += a * (1 - abs(pnoise(w * p, p, 50. + i)) * 2); p *= 2; a *= 0.5; }
        Cell c = worley(w, 5, 3), c2 = worley(w + 0.013 * n2, 13, 5);
        float crack = smoothstep(0.0, 0.07, c.f2 - c.f1) * mix(1, smoothstep(0.0, 0.08, c2.f2 - c2.f1), 0.55);
        m.h = saturate((r * 0.5 + 0.22 + 0.25 * c.id + 0.10 * c2.id) * mix(0.35, 1, crack));
        m.c = mix(float3(0.145, 0.135, 0.125), float3(0.36, 0.335, 0.30), saturate(m.h * 0.95 + n2 * 0.45)) * mix(0.55, 1, crack);
        m.c = mix(m.c, float3(0.33, 0.215, 0.12), 0.45 * smoothstep(0.08, 0.35, n1));
        m.c = mix(m.c, float3(0.27, 0.29, 0.17), 0.6 * smoothstep(0.17, 0.30, pfbm(uv, 24, 4, 77)));
        m.r = mix(0.92, 0.62, saturate(m.h));
    } else if (L == 2) {     // piste : terre tassée et graviers
        float s1 = stones(uv, 30, 2, 0.9, id); float i1 = id; float s2 = stones(uv, 62, 4, 1.0, id); float i2 = id; float s3 = stones(uv, 140, 6, 1.0, id); float i3 = id;
        float k1 = step(0.86, i1) * s1, k2 = step(0.55, i2) * s2, k3 = step(0.3, i3) * s3; float base = 0.30 + n1 * 0.22 + n2 * 0.16 + n3 * 0.10;
        m.h = max(max(base + k1 * 0.55, base + k2 * 0.30), base + k3 * 0.15);
        m.c = mix(float3(0.185, 0.135, 0.088), float3(0.33, 0.255, 0.175), saturate(0.5 + n1 + n2 * 0.7));
        float3 st = mix(float3(0.20, 0.175, 0.145), float3(0.42, 0.375, 0.31), fract(i1 * 7.3 + i2 * 3.1));
        m.c = mix(m.c, st, saturate(max(k1, max(k2 * 0.85, k3 * 0.6)) * 1.5)); m.c *= 0.82 + 0.4 * saturate(m.h);
        m.r = mix(0.93, 0.66, max(k1, k2));
    } else if (L == 3) {     // neige : croûte ventée
        float w = pfbm(uv + 0.03 * float2(n1, n2), 6, 5, 90, 0.45); float sas = pow(saturate(0.5 + 0.5 * sin(6.2831853 * (uv.x * 9 + uv.y * 4) + 6 * w * 2)), 2.0);
        m.h = saturate(0.45 + w * 0.65 + sas * 0.10 + n3 * 0.08);
        m.c = mix(float3(0.74, 0.79, 0.86), float3(0.90, 0.915, 0.93), saturate(m.h * 1.3));
        m.r = 0.42 + 0.34 * saturate(0.5 + n3 * 1.6 + n2);
    } else if (L == 4) {     // sous-bois : aiguilles, mousse
        float h = 0; float3 col = float3(0.075, 0.048, 0.028);
        for (int k = 0; k < 4; k++) {
            Cell c = worley(uv + k * 0.137, 40 + k * 12, 60. + k, 1.0); float a = c.id * 6.2831853; float2 t = float2(cos(a), sin(a));
            float2 q = float2(dot(c.d, t), dot(c.d, float2(-t.y, t.x))); float s = smoothstep(0.075, 0.02, abs(q.y)) * smoothstep(0.62, 0.45, abs(q.x));
            if (s > 0.2) { h = max(h, s * (0.5 + 0.13 * k)); col = mix(col, mix(float3(0.17, 0.095, 0.04), float3(0.32, 0.19, 0.07), fract(c.id * 9.7)), s); }
        }
        float moss = smoothstep(0.10, 0.28, pfbm(uv, 7, 5, 120)); m.h = 0.3 + 0.35 * h + n1 * 0.3 + moss * 0.25;
        m.c = mix(col, float3(0.09, 0.115, 0.03) * (0.7 + n3), moss * 0.85); m.r = 0.9;
    } else if (L == 5) {     // éboulis
        float s1 = stones(uv + 0.035 * float2(n1, n2), 11, 12, 1.15, id); float i1 = id; float s2 = stones(uv + 0.02 * float2(n2, n1), 25, 14, 1.15, id); float i2 = id; float s3 = stones(uv, 60, 16, 1.1, id); float i3 = id;
        float a = s1 * step(0.66, i1), b = s2 * 0.6 * step(0.25, i2), c = s3 * 0.33; m.h = saturate(max(a, max(b, c)) * 0.85 + n2 * 0.12 + 0.05);
        float t = a >= max(b, c) ? i1 : (b > c ? i2 : i3);
        m.c = mix(float3(0.19, 0.175, 0.16), float3(0.40, 0.375, 0.34), fract(t * 5.7)) * (0.42 + 0.75 * m.h) * (1 + 0.35 * n3); m.r = 0.86 - 0.2 * m.h * fract(t * 3.3);
    } else {                 // écorce
        float2 q = float2(uv.x, uv.y * 0.25); Cell c = worley(q + 0.03 * n2, 9, 8, 1.0);
        m.h = smoothstep(0.02, 0.32, c.f2 - c.f1) * 0.8 + 0.2 * (n2 + 0.5); m.c = mix(float3(0.05, 0.035, 0.025), float3(0.215, 0.155, 0.115), m.h) * (1 + n3 * 0.6); m.r = 0.93;
    }
    m.c = max(m.c, 0.0); return m;
}
kernel void genMaterials(texture2d_array<float, access::write> A [[texture(0)]], texture2d_array<float, access::write> B [[texture(1)]],
                         uint3 g [[thread_position_in_grid]]) {
    float s = A.get_width(); float2 uv = (float2(g.xy) + 0.5) / s; int L = int(g.z); MatS m = matEval(L, uv);
    const float amp[7] = {13, 26, 15, 7, 11, 24, 15}; float e = 1.0 / s, k = amp[L] * s / 1024.0;
    float dx = matEval(L, uv + float2(e, 0)).h - matEval(L, uv - float2(e, 0)).h, dy = matEval(L, uv + float2(0, e)).h - matEval(L, uv - float2(0, e)).h;
    float3 n = normalize(float3(-dx * k * 0.5, -dy * k * 0.5, 1));
    float occ = 0; for (int i = 0; i < 12; i++) { float a = i * 2.399963, r = (2 + i * 1.6) / 1024.0; occ += max(0.0, matEval(L, uv + float2(cos(a), sin(a)) * r).h - m.h); }
    float ao = saturate(1 - occ / 12 * 2.6);
    A.write(float4(pow(saturate(m.c), 1 / 2.2), saturate(m.h)), g.xy, g.z);
    B.write(float4(n.xy * 0.5 + 0.5, saturate(m.r), ao), g.xy, g.z);
}
kernel void genNoise(texture2d<float, access::write> O [[texture(0)]], uint2 g [[thread_position_in_grid]]) {
    float2 uv = (float2(g) + 0.5) / float(O.get_width());
    O.write(float4(pfbm(uv, 4, 7, 200) + 0.5, 1 - worley(uv, 16, 201).f1, pfbm(uv, 16, 5, 202) + 0.5, hash12(float2(g))), g);
}

// ---------- Ciel HDR : diffusion atmosphérique et nuages volumiques ----------
struct SkyU { float4 sun; float4 face; };
static float2 sphereHit(float3 o, float3 d, float r) { float b = dot(o, d), c = dot(o, o) - r * r, h = b * b - c; if (h < 0) return float2(1e9, -1e9); h = sqrt(h); return float2(-b - h, -b + h); }
constant float3 bR = float3(5.8e-6, 13.5e-6, 33.1e-6);
constant float bM = 5.5e-6;
constant float3 bO = float3(0.65e-6, 1.88e-6, 0.085e-6);
static float3 opt(float3 o, float3 d, float len, int n) {
    float3 t = 0; float ds = len / n; for (int i = 0; i < n; i++) { float h = max(0.0, length(o + d * (i + 0.5) * ds) - 6360e3); t += (bR * exp(-h / 8000) + bM * 1.1 * exp(-h / 1200) + bO * max(0.0, 1 - abs(h - 25000) / 15000)) * ds; } return t;
}
static float3 atmosphere(float3 rd, float3 sun, float E) {
    float3 o = float3(0, 6360e3 + 900, 0); float len = sphereHit(o, rd, 6420e3).y; float gnd = sphereHit(o, rd, 6360e3).x; if (gnd > 0) len = min(len, gnd);
    float mu = dot(rd, sun), pR = 0.0596831 * (1 + mu * mu), g = 0.78, pM = 0.1193662 * (1 - g * g) * (1 + mu * mu) / ((2 + g * g) * pow(1 + g * g - 2 * g * mu, 1.5));
    float3 L = 0, tau = 0; const int N = 28; float prev = 0;
    for (int i = 0; i < N; i++) {
        float t1 = len * pow((i + 1.0) / N, 2.0), ds = t1 - prev; float3 p = o + rd * (prev + ds * 0.5); prev = t1;
        float h = max(0.0, length(p) - 6360e3), dR = exp(-h / 8000), dM = exp(-h / 1200); float3 ext = (bR * dR + bM * 1.1 * dM + bO * max(0.0, 1 - abs(h - 25000) / 15000)) * ds;
        float3 ts = opt(p, sun, sphereHit(p, sun, 6420e3).y, 8), tr = exp(-(tau + ext * 0.5 + ts));
        L += tr * (bR * dR * pR + bM * dM * pM) * ds; L += exp(-(tau + ext * 0.5)) * (bR * dR + bM * dM) * ds * float3(0.022, 0.026, 0.030); tau += ext;
    }
    return L * E;
}
static float vnoise(float3 p) {
    float3 i = floor(p), f = fract(p); f = f * f * (3 - 2 * f);
    return mix(mix(mix(hash13(i), hash13(i + float3(1, 0, 0)), f.x), mix(hash13(i + float3(0, 1, 0)), hash13(i + float3(1, 1, 0)), f.x), f.y),
               mix(mix(hash13(i + float3(0, 0, 1)), hash13(i + float3(1, 0, 1)), f.x), mix(hash13(i + float3(0, 1, 1)), hash13(i + 1), f.x), f.y), f.z);
}
static float cfbm(float3 p, int o) { float s = 0, a = 0.5; for (int i = 0; i < o; i++) { s += a * vnoise(p); p = p * 2.03 + float3(3.1, 1.7, 5.3); a *= 0.5; } return s; }
constant float cB = 2300, cT = 4100;
static float cloudD(float3 p, int o) {
    float h = (p.y - cB) / (cT - cB); if (h < 0 || h > 1) return 0;
    float cov = smoothstep(0.44, 0.68, cfbm(float3(p.x, 0, p.z) / 5200 + float3(4.3, 0, 8.8), 3));
    float shape = smoothstep(0.0, 0.12, h) * smoothstep(1.0, 0.25, h); float d = cfbm(p / 820, o) - mix(0.78, 0.34, cov * shape);
    return saturate(d * 4.2) * shape * step(0.02, cov);
}
kernel void genSky(texturecube<float, access::write> O [[texture(0)]], constant SkyU& U [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    uint f = uint(U.face.x); float s = O.get_width(); float2 c = (float2(g) + 0.5) / s * 2 - 1; float3 d;
    if (f == 0) d = float3(1, -c.y, -c.x); else if (f == 1) d = float3(-1, -c.y, c.x); else if (f == 2) d = float3(c.x, 1, c.y); else if (f == 3) d = float3(c.x, -1, -c.y); else if (f == 4) d = float3(c.x, -c.y, 1); else d = float3(-c.x, -c.y, -1);
    d = normalize(d); float3 sun = U.sun.xyz; float E = U.sun.w;
    float3 u = normalize(float3(d.x, max(d.y, 0.004), d.z)); float3 L = atmosphere(u, sun, E);
    // Cirrus fins
    if (u.y > 0.02) {
        float2 q = u.xz / (u.y + 0.08) * 1.6; float ci = pow(saturate(cfbm(float3(q.x * 0.7 + q.y * 0.5, q.y * 2.6 - q.x, 2.0) * 1.3, 6) * 1.9 - 0.86), 1.6) * smoothstep(0.02, 0.25, u.y);
        float mu = dot(u, sun); L = mix(L, E * float3(0.055, 0.051, 0.046) * (0.8 + 2.2 * pow(saturate(mu), 12.0)), ci * 0.55);
    }
    // Cumulus
    if (u.y > 0.03) {
        float t0 = cB / u.y, t1 = min(cT / u.y, t0 + 9000); const int N = 72; float ds = (t1 - t0) / N; float3 col = 0; float Tr = 1, mu = dot(u, sun);
        float ph = mix(0.0796 * (1 - 0.64) / pow(1.64 - 1.6 * mu, 1.5), 0.0796 * (1 - 0.09) / pow(1.09 + 0.6 * mu, 1.5), 0.45) + 0.03;
        float3 sunC = E * float3(0.80, 0.63, 0.46), amb = E * float3(0.022, 0.028, 0.037); float j = hash12(float2(g) + f * 31.0), tm = 0, wm = 0;
        for (int i = 0; i < N; i++) {
            float t = t0 + (i + j) * ds; float3 p = u * t; float dn = cloudD(p, 6); if (dn <= 0.001) continue; dn *= 0.0085;
            float od = 0, st = 50; float3 q = p; for (int k = 0; k < 6; k++) { q += sun * st; od += cloudD(q, 4) * 0.0085 * st; st *= 1.6; }
            float h = (p.y - cB) / (cT - cB); float light = exp(-od) + 0.42 * exp(-od * 0.22) + 0.10 * exp(-od * 0.05); float powder = 1 - 0.6 * exp(-dn * 220);
            float3 S = sunC * light * ph * powder * 1.5 + amb * (0.55 + 0.75 * h); float a = exp(-dn * ds); col += Tr * (1 - a) * S; tm += Tr * (1 - a) * t; wm += Tr * (1 - a); Tr *= a; if (Tr < 0.01) break;
        }
        float fade = smoothstep(0.03, 0.13, u.y) * exp(-(wm > 0 ? tm / wm : 0) / 42000); L = mix(L, L * Tr + col, fade);
    }
    if (d.y < 0.004) { float3 gcol = float3(0.16, 0.15, 0.105) / 3.14159 * (E * float3(0.80, 0.63, 0.46) * sun.y * 0.75 + 1.6); L = mix(L, gcol, smoothstep(0.0, -0.07, d.y)); }
    O.write(float4(min(L, 400.0), 1), g, f);
}
kernel void prefilter(texturecube<float, access::write> O [[texture(0)]], texturecube<float> S [[texture(1)]], constant SkyU& U [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    uint f = uint(U.face.x); float s = O.get_width(); float2 c = (float2(g) + 0.5) / s * 2 - 1; float3 N;
    if (f == 0) N = float3(1, -c.y, -c.x); else if (f == 1) N = float3(-1, -c.y, c.x); else if (f == 2) N = float3(c.x, 1, c.y); else if (f == 3) N = float3(c.x, -1, -c.y); else if (f == 4) N = float3(c.x, -c.y, 1); else N = float3(-c.x, -c.y, -1);
    N = normalize(N); float rough = U.face.y, a = rough * rough; float3 up = abs(N.y) < 0.99 ? float3(0, 1, 0) : float3(1, 0, 0), X = normalize(cross(up, N)), Y = cross(N, X); float3 sum = 0; float w = 0; const uint n = 256;
    for (uint i = 0; i < n; i++) {
        float2 xi = float2((i + 0.5) / n, float(reverse_bits(i)) * 2.3283064365386963e-10); float ph = 6.2831853 * xi.x, ct = sqrt((1 - xi.y) / (1 + (a * a - 1) * xi.y)), st = sqrt(1 - ct * ct);
        float3 H = X * (cos(ph) * st) + Y * (sin(ph) * st) + N * ct, L = 2 * dot(N, H) * H - N; float nl = dot(N, L); if (nl <= 0) continue;
        float D = a * a / (3.14159 * pow(ct * ct * (a * a - 1) + 1, 2.0)), pdf = D / 4 + 1e-4, sz = 1.0 / (n * pdf), tx = 12.566 / (6 * 1024.0 * 1024.0); float lod = a < 0.002 ? 0 : 0.5 * log2(sz / tx) + 1;
        sum += min(S.sample(sLin, L, level(max(lod, 0.0))).rgb, 60.0) * nl; w += nl;
    }
    O.write(float4(sum / max(w, 1e-4), 1), g, f);
}

/// Balaye le relief vers le soleil : altitude minimale éclairée + part de ciel visible.
kernel void genTerrainSun(texture2d<float, access::write> O [[texture(0)]], constant Tex& T [[buffer(1)]], constant float4& U [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    float half_ = U.w; float3 sun = U.xyz; float n = O.get_width(); float2 p = (float2(g) + 0.5) / n * 2 * half_ - half_; float2 sd = normalize(sun.xz); float tanE = sun.y / length(sun.xz);
    float h0 = terrainH(p, T), sh = -100, t = half_ > 4000 ? 30 : 7; for (int i = 0; i < 260 && t < 7000; i++) { sh = max(sh, terrainH(p + sd * t, T) - t * tanE); t += max(6.0, t * 0.02); }
    float vis = 0; for (int k = 0; k < 10; k++) { float a = k * 0.6283; float2 d = float2(cos(a), sin(a)); float m = 0, r = 12; for (int i = 0; i < 26; i++) { m = max(m, (terrainH(p + d * r, T) - h0 - 1) / r); r *= 1.27; } vis += 1 - m * m / (1 + m * m); }
    O.write(float4(sh, vis / 10, 0, 0), g);
}

// ---------- Étalonnage : table 3D 33³ ----------
static float3 aces(float3 v) {
    v = float3(dot(v, float3(0.59719, 0.35458, 0.04823)), dot(v, float3(0.07600, 0.90834, 0.01566)), dot(v, float3(0.02840, 0.13383, 0.83777)));
    v = (v * (v + 0.0245786) - 0.000090537) / (v * (0.983729 * v + 0.4329510) + 0.238081);
    return saturate(float3(dot(v, float3(1.60475, -0.53108, -0.07367)), dot(v, float3(-0.10208, 1.10813, -0.00605)), dot(v, float3(-0.00327, -0.07276, 1.07602))));
}
kernel void genLUT(texture3d<float, access::write> O [[texture(0)]], constant uint& look [[buffer(0)]], uint3 g [[thread_position_in_grid]]) {
    float3 c = exp2(float3(g) / 32.0 * 16.0 - 10.0);
    float3 wb, shadowT, highT; float con, sat;
    if (look == 0) { wb = float3(1.035, 1.0, 0.95); shadowT = float3(0.955, 1.0, 1.075); highT = float3(1.04, 1.0, 0.93); con = 1.13; sat = 1.12; }        // Alpin
    else if (look == 1) { wb = float3(1.10, 1.0, 0.82); shadowT = float3(1.04, 1.02, 0.90); highT = float3(1.06, 1.0, 0.84); con = 0.95; sat = 0.84; }   // Pellicule 1985
    else { wb = float3(0.92, 1.0, 1.13); shadowT = float3(0.90, 1.0, 1.14); highT = float3(0.98, 1.0, 1.03); con = 1.16; sat = 0.80; }                    // Froid
    c *= wb; float l = lum(c); c = max(mix(float3(l), c, sat), 0.0);
    c = 0.18 * pow(c / 0.18, con); float k = smoothstep(0.03, 0.9, lum(c)); c *= mix(shadowT, highT, k);
    c = aces(c * 1.75); if (look == 1) c = c * 0.95 + 0.022;
    c = select(1.055 * pow(c, 1 / 2.4) - 0.055, c * 12.92, c < 0.0031308);
    O.write(float4(saturate(c), 1), g);
}
