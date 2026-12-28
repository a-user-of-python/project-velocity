// Shaders.swift — all Metal shading language source, compiled at runtime
// so shader errors are logged, not silent. Terrain is procedural
// world-space material (grass/forest/rock strata/scree/snow) with baked
// sun-visibility + AO from chunk generation, height fog + aerial
// perspective, ACES-ish tonemap. No textures anywhere.
import Foundation

public enum Shaders {
    public static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float4x4 viewProj;
        float4 camPos;     // xyz world (camera-relative origin), w time
        float4 sunDir;     // xyz toward sun
        float4 sunColor;   // rgb, w intensity
        float4 fogColor;   // rgb, w density
        float4 params;     // x snowline, y theme, z waterLevel, w exposure
        float4 paletteA;   // valley/grass rgb, w forest amount
        float4 paletteB;   // rock rgb, w saturation
    };

    static float hash12(float2 p) {
        uint2 q = uint2(int2(floor(p)) + 32768);
        uint h = q.x * 374761393u + q.y * 668265263u;
        h = (h ^ (h >> 13)) * 1274126177u;
        return float(h ^ (h >> 16)) * (1.0 / 4294967295.0);
    }
    static float vnoise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        float2 u = f * f * (3.0 - 2.0 * f);
        float a = hash12(i);
        float b = hash12(i + float2(1, 0));
        float c = hash12(i + float2(0, 1));
        float d = hash12(i + float2(1, 1));
        return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
    }
    static float fbm(float2 p, int oct) {
        float sum = 0.0;
        float amp = 0.5;
        for (int i = 0; i < oct; i++) {
            sum += amp * vnoise(p);
            p = p * 2.03 + float2(17.3, 9.1);
            amp *= 0.5;
        }
        return sum;
    }
    static float3 aces(float3 x) {
        return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
    }
    static float3 finish(float3 color, float exposure) {
        color = aces(color * exposure);
        return pow(color, float3(0.4545));
    }
    // Height fog + aerial perspective + sun inscatter.
    static float3 applyFog(float3 color, float3 worldRel, float3 camRel,
                           constant Uniforms& u) {
        float3 delta = worldRel - camRel;
        float dist = length(delta);
        float3 dir = delta / max(dist, 0.001);
        float density = u.fogColor.w;
        float fogF = 1.0 - exp(-dist * density);
        // Denser in low valleys.
        float heightF = exp(-max(worldRel.y, 0.0) * 0.0016);
        fogF = clamp(fogF * (0.75 + 0.55 * heightF), 0.0, 0.97);
        float sunAmt = pow(max(dot(dir, normalize(u.sunDir.xyz)), 0.0), 8.0);
        float3 fogCol = u.fogColor.rgb + u.sunColor.rgb * sunAmt * 0.55;
        return mix(color, fogCol, fogF);
    }
    static float3 hemisphere(float3 n) {
        float t = n.y * 0.5 + 0.5;
        return mix(float3(0.23, 0.20, 0.16), float3(0.42, 0.55, 0.75), t);
    }

    // ---------- SKY ----------
    struct SkyOut { float4 pos [[position]]; float3 dir; };
    vertex SkyOut skyVertex(uint vid [[vertex_id]],
                            constant Uniforms& u [[buffer(1)]],
                            constant float4x4& invViewProj [[buffer(2)]]) {
        float2 p = float2((vid << 1) & 2, vid & 2) * 2.0 - 1.0;
        SkyOut o;
        o.pos = float4(p, 0.9999, 1.0);
        float4 world = invViewProj * float4(p, 1.0, 1.0);
        o.dir = world.xyz / world.w;
        return o;
    }
    fragment float4 skyFragment(SkyOut in [[stage_in]],
                                constant Uniforms& u [[buffer(1)]]) {
        float3 dir = normalize(in.dir);
        float h = clamp(dir.y, -0.12, 1.0);
        float3 zenith = float3(0.10, 0.28, 0.62);
        float3 horizon = float3(0.72, 0.80, 0.88);
        float3 col = mix(horizon, zenith, pow(max(h, 0.0), 0.55));
        float3 sunDir = normalize(u.sunDir.xyz);
        float sd = max(dot(dir, sunDir), 0.0);
        col += u.sunColor.rgb * (pow(sd, 350.0) * 6.0 + pow(sd, 24.0) * 0.55 +
                                 pow(sd, 4.0) * 0.16);
        // Procedural cloud layer projected on a high plane.
        if (dir.y > 0.015) {
            float2 cp = dir.xz / (dir.y + 0.12) * 1.4 +
                        float2(u.camPos.w * 0.004, u.camPos.w * 0.0016);
            float cl = fbm(cp * 1.7, 5);
            float cover = smoothstep(0.52, 0.78, cl);
            float shade = fbm(cp * 3.4 + 4.7, 4);
            float3 cloudCol = mix(float3(0.62, 0.66, 0.72),
                                  float3(1.25, 1.22, 1.18), shade);
            cloudCol += u.sunColor.rgb * pow(sd, 6.0) * 0.35;
            float fade = smoothstep(0.015, 0.16, dir.y);
            col = mix(col, cloudCol, cover * 0.82 * fade);
        }
        // Horizon haze band.
        col = mix(u.fogColor.rgb, col, smoothstep(-0.02, 0.14, dir.y));
        return float4(finish(col, u.params.w), 1.0);
    }

    // ---------- TERRAIN ----------
    struct TerrainIn {
        float3 pos [[attribute(0)]];
        float3 normal [[attribute(1)]];
        float2 bake [[attribute(2)]]; // x sun visibility, y AO
    };
    struct TerrainOut {
        float4 pos [[position]];
        float3 world;
        float3 normal;
        float2 bake;
    };
    vertex TerrainOut terrainVertex(TerrainIn in [[stage_in]],
                                    constant Uniforms& u [[buffer(1)]],
                                    constant float4x4& model [[buffer(2)]]) {
        TerrainOut o;
        float4 world = model * float4(in.pos, 1.0);
        o.world = world.xyz;
        o.pos = u.viewProj * world;
        o.normal = normalize((model * float4(in.normal, 0.0)).xyz);
        o.bake = in.bake;
        return o;
    }
    fragment float4 terrainFragment(TerrainOut in [[stage_in]],
                                    constant Uniforms& u [[buffer(1)]]) {
        float3 n = normalize(in.normal);
        float3 wp = in.world;
        float height = wp.y;
        float slope = 1.0 - n.y;
        float theme = u.params.y;
        float snowline = u.params.x;

        // Procedural detail: triplanar-ish noise blend.
        float3 blend = abs(n);
        blend = blend / max(blend.x + blend.y + blend.z, 0.001);
        float detail = fbm(wp.xz * 0.045, 4) * blend.y +
                       fbm(wp.xy * 0.045, 4) * blend.z +
                       fbm(wp.zy * 0.045, 4) * blend.x;
        float fine = vnoise(wp.xz * 0.55) * blend.y +
                     vnoise(wp.xy * 0.55) * blend.z +
                     vnoise(wp.zy * 0.55) * blend.x;
        float moisture = fbm(wp.xz * 0.0009 + 31.0, 3);

        // Bump the normal with detail gradient (cheap, world xz).
        float e = 1.6;
        float hx = fbm((wp.xz + float2(e, 0)) * 0.045, 3) - detail;
        float hz = fbm((wp.xz + float2(0, e)) * 0.045, 3) - detail;
        float3 bn = normalize(n + float3(-hx, 0, -hz) * (0.55 + slope * 1.4));

        // --- albedo layers ---
        float3 grass = u.paletteA.rgb * (0.75 + 0.6 * detail);
        float3 meadow = grass * float3(1.12, 1.05, 0.72);
        float3 forest = float3(0.055, 0.13, 0.055) * (0.7 + 0.8 * fine);
        float3 rock = u.paletteB.rgb * (0.62 + 0.75 * detail);
        // Rock strata bands.
        float strata = sin(height * 0.11 + detail * 9.0) * 0.5 + 0.5;
        rock *= 0.82 + 0.36 * strata;
        float3 scree = float3(0.42, 0.39, 0.35) * (0.7 + 0.6 * fine);
        float3 snow = float3(0.93, 0.95, 1.0) * (0.92 + 0.14 * fine);

        float3 albedo = mix(grass, meadow, smoothstep(0.45, 0.75, moisture));
        float forestMask = smoothstep(0.38, 0.62, moisture + (detail - 0.5) * 0.5) *
            smoothstep(0.62, 0.30, slope) *
            smoothstep(snowline - 60.0, snowline - 320.0, height) *
            u.paletteA.w;
        // Forest speckle reads as canopy at distance.
        float canopy = step(0.42, fine) * 0.5 + 0.5;
        albedo = mix(albedo, forest * canopy, clamp(forestMask, 0.0, 1.0));
        float rockMask = smoothstep(0.28, 0.55, slope + (detail - 0.5) * 0.22);
        albedo = mix(albedo, rock, rockMask);
        float screeMask = smoothstep(0.18, 0.34, slope) *
            (1.0 - smoothstep(0.5, 0.75, slope)) *
            smoothstep(180.0, 420.0, height);
        albedo = mix(albedo, scree, screeMask * 0.7);
        float snowMask = smoothstep(snowline - 90.0, snowline + 130.0,
                                    height + (detail - 0.5) * 240.0) *
            smoothstep(0.78, 0.42, slope);
        if (theme > 2.5) { snowMask = 0.0; } // arid
        albedo = mix(albedo, snow, clamp(snowMask, 0.0, 1.0));
        // Shoreline wet band.
        float wet = smoothstep(6.0, 0.5, abs(height - u.params.z));
        albedo *= 1.0 - wet * 0.38;

        // --- lighting ---
        float3 sunDir = normalize(u.sunDir.xyz);
        float ndl = dot(bn, sunDir);
        float wrap = clamp((ndl + 0.35) / 1.35, 0.0, 1.0);
        float sunVis = in.bake.x;
        float ao = in.bake.y;
        float3 col = albedo * (hemisphere(bn) * 0.85 * ao +
                     u.sunColor.rgb * u.sunColor.w * wrap * sunVis);
        // Specular: wet rock + snow sparkle.
        float3 viewDir = normalize(u.camPos.xyz - wp);
        float3 hv = normalize(sunDir + viewDir);
        float spec = pow(max(dot(bn, hv), 0.0), 70.0);
        float specMask = wet * 0.8 + snowMask * step(0.93, fine) * 1.4 +
                         rockMask * 0.12;
        col += u.sunColor.rgb * spec * specMask * sunVis;
        // Sky fresnel sheen on snow/ice.
        float fres = pow(1.0 - max(dot(bn, viewDir), 0.0), 5.0);
        col += float3(0.35, 0.45, 0.62) * fres * (snowMask * 0.35 + wet * 0.3);

        col = applyFog(col, wp, u.camPos.xyz, u);
        return float4(finish(col, u.params.w), 1.0);
    }

    // ---------- WATER ----------
    struct WaterIn {
        float3 pos [[attribute(0)]];
        float alpha [[attribute(1)]];
    };
    struct WaterOut {
        float4 pos [[position]];
        float3 world;
        float alpha;
    };
    vertex WaterOut waterVertex(WaterIn in [[stage_in]],
                                constant Uniforms& u [[buffer(1)]],
                                constant float4x4& model [[buffer(2)]]) {
        WaterOut o;
        float4 world = model * float4(in.pos, 1.0);
        o.world = world.xyz;
        o.pos = u.viewProj * world;
        o.alpha = in.alpha;
        return o;
    }
    fragment float4 waterFragment(WaterOut in [[stage_in]],
                                  constant Uniforms& u [[buffer(1)]]) {
        float t = u.camPos.w;
        float2 p = in.world.xz;
        float n1 = fbm(p * 0.055 + float2(t * 0.55, t * 0.32), 4);
        float n2 = fbm(p * 0.16 - float2(t * 0.4, t * 0.7), 3);
        float3 n = normalize(float3((n1 - 0.5) * 0.55, 1.0, (n2 - 0.5) * 0.55));
        float3 viewDir = normalize(u.camPos.xyz - in.world);
        float fres = pow(1.0 - max(dot(n, viewDir), 0.0), 3.0);
        float3 deep = float3(0.015, 0.10, 0.14);
        float3 shallow = float3(0.10, 0.32, 0.34);
        float3 skyRef = float3(0.42, 0.58, 0.78);
        float3 col = mix(deep, shallow, in.alpha * 0.7);
        col = mix(col, skyRef, clamp(fres * 1.15, 0.0, 1.0));
        float3 sunDir = normalize(u.sunDir.xyz);
        float3 hv = normalize(sunDir + viewDir);
        col += u.sunColor.rgb * pow(max(dot(n, hv), 0.0), 240.0) * 2.4;
        // Shore foam where alpha (depth proxy) is low.
        float foam = smoothstep(0.34, 0.05, in.alpha) *
                     smoothstep(0.45, 0.8, vnoise(p * 0.8 + t * 0.6));
        col = mix(col, float3(0.9, 0.94, 0.96), foam * 0.75);
        col = applyFog(col, in.world, u.camPos.xyz, u);
        float alpha = clamp(0.35 + in.alpha * 0.62 + fres * 0.3, 0.0, 0.97);
        return float4(finish(col, u.params.w), alpha);
    }

    // ---------- JET / HOSTILES ----------
    struct JetIn {
        float3 pos [[attribute(0)]];
        float3 normal [[attribute(1)]];
        float3 color [[attribute(2)]];
        float2 matPart [[attribute(3)]]; // material, part id
    };
    struct JetOut {
        float4 pos [[position]];
        float3 world;
        float3 normal;
        float3 color;
        float2 matPart;
    };
    struct JetUniforms {
        float4x4 model;
        float4 damageA; // parts 0..3 integrity
        float4 damageB; // parts 4..6 integrity, w exhaust glow
    };
    vertex JetOut jetVertex(JetIn in [[stage_in]],
                            constant Uniforms& u [[buffer(1)]],
                            constant JetUniforms& ju [[buffer(2)]]) {
        JetOut o;
        float4 world = ju.model * float4(in.pos, 1.0);
        o.world = world.xyz;
        o.pos = u.viewProj * world;
        o.normal = normalize((ju.model * float4(in.normal, 0.0)).xyz);
        o.color = in.color;
        o.matPart = in.matPart;
        return o;
    }
    fragment float4 jetFragment(JetOut in [[stage_in]],
                                constant Uniforms& u [[buffer(1)]],
                                constant JetUniforms& ju [[buffer(2)]]) {
        float3 n = normalize(in.normal);
        float part = in.matPart.y;
        float integrity = 1.0;
        if (part < 0.5) { integrity = ju.damageA.x; }
        else if (part < 1.5) { integrity = ju.damageA.y; }
        else if (part < 2.5) { integrity = ju.damageA.z; }
        else if (part < 3.5) { integrity = ju.damageA.w; }
        else if (part < 4.5) { integrity = ju.damageB.x; }
        else if (part < 5.5) { integrity = ju.damageB.y; }
        else if (part < 6.5) { integrity = ju.damageB.z; }
        float3 albedo = in.color;
        // Damage scarring: darken + roughen toward charcoal.
        float scar = 1.0 - integrity;
        float scarNoise = fbm(in.world.xz * 2.2 + in.world.yy * 1.7, 3);
        albedo = mix(albedo, float3(0.05, 0.045, 0.04),
                     clamp(scar * (0.55 + scarNoise), 0.0, 0.92));
        float3 sunDir = normalize(u.sunDir.xyz);
        float ndl = clamp((dot(n, sunDir) + 0.3) / 1.3, 0.0, 1.0);
        float3 col = albedo * (hemisphere(n) * 0.9 +
                     u.sunColor.rgb * u.sunColor.w * ndl);
        float3 viewDir = normalize(u.camPos.xyz - in.world);
        float3 hv = normalize(sunDir + viewDir);
        float material = in.matPart.x;
        float shininess = material < 0.5 ? 46.0 : (material < 1.5 ? 220.0 : 26.0);
        float specAmt = material < 0.5 ? 0.35 : (material < 1.5 ? 1.5 : 0.18);
        col += u.sunColor.rgb * pow(max(dot(n, hv), 0.0), shininess) * specAmt;
        float fres = pow(1.0 - max(dot(n, viewDir), 0.0), 4.0);
        col += float3(0.40, 0.52, 0.72) * fres * (material < 1.5 ? 0.5 : 0.18);
        if (material > 3.5) {
            // Exhaust: hot core glow scaled by throttle.
            col += float3(1.0, 0.42, 0.10) * ju.damageB.w * 1.6;
        }
        col = applyFog(col, in.world, u.camPos.xyz, u);
        return float4(finish(col, u.params.w), 1.0);
    }

    // ---------- TREES (instanced) ----------
    // One stage_in struct: MSL allows only one [[stage_in]] parameter,
    // so per-vertex (0-2) and per-instance (3-4) attributes share it.
    struct TreeIn {
        float3 pos [[attribute(0)]];
        float3 normal [[attribute(1)]];
        float shade [[attribute(2)]];
        float4 posScale [[attribute(3)]]; // xyz world-rel, w scale
        float4 rotShade [[attribute(4)]]; // x rotation, y shade var, z fade
    };
    struct TreeOut {
        float4 pos [[position]];
        float3 world;
        float3 normal;
        float shade;
        float fade;
    };
    vertex TreeOut treeVertex(TreeIn in [[stage_in]],
                              constant Uniforms& u [[buffer(1)]],
                              constant float4& chunkOffset [[buffer(2)]]) {
        float c = cos(in.rotShade.x);
        float s = sin(in.rotShade.x);
        float3 lp = in.pos * in.posScale.w;
        float3 rp = float3(lp.x * c - lp.z * s, lp.y, lp.x * s + lp.z * c);
        float3 world = in.posScale.xyz + chunkOffset.xyz + rp;
        // Distance fade: shrink far trees into the ground (no pop).
        float dist = length(world.xz - u.camPos.xz);
        float fade = 1.0 - smoothstep(1500.0, 2100.0, dist);
        world.y = in.posScale.y + rp.y * fade;
        TreeOut o;
        o.world = world;
        o.pos = u.viewProj * float4(world, 1.0);
        float3 ln = in.normal;
        o.normal = normalize(float3(ln.x * c - ln.z * s, ln.y, ln.x * s + ln.z * c));
        o.shade = in.shade * in.rotShade.y;
        o.fade = fade;
        return o;
    }
    fragment float4 treeFragment(TreeOut in [[stage_in]],
                                 constant Uniforms& u [[buffer(1)]]) {
        if (in.fade < 0.02) { discard_fragment(); }
        float3 n = normalize(in.normal);
        float3 sunDir = normalize(u.sunDir.xyz);
        float ndl = clamp((dot(n, sunDir) + 0.45) / 1.45, 0.0, 1.0);
        float3 albedo = mix(float3(0.030, 0.085, 0.032),
                            float3(0.10, 0.22, 0.07), in.shade);
        if (u.params.y > 2.5) { albedo = float3(0.16, 0.13, 0.07); } // arid scrub
        float3 col = albedo * (hemisphere(n) * 0.8 +
                     u.sunColor.rgb * u.sunColor.w * ndl);
        col = applyFog(col, in.world, u.camPos.xyz, u);
        return float4(finish(col, u.params.w), 1.0);
    }

    // ---------- RIBBONS (contrails) ----------
    struct RibbonIn {
        float3 pos [[attribute(0)]];
        float alpha [[attribute(1)]];
    };
    struct RibbonOut {
        float4 pos [[position]];
        float alpha;
        float3 world;
    };
    vertex RibbonOut ribbonVertex(RibbonIn in [[stage_in]],
                                  constant Uniforms& u [[buffer(1)]]) {
        RibbonOut o;
        o.world = in.pos;
        o.pos = u.viewProj * float4(in.pos, 1.0);
        o.alpha = in.alpha;
        return o;
    }
    fragment float4 ribbonFragment(RibbonOut in [[stage_in]],
                                   constant Uniforms& u [[buffer(1)]]) {
        float3 col = float3(0.92, 0.94, 0.97);
        col = applyFog(col, in.world, u.camPos.xyz, u);
        return float4(finish(col, u.params.w), in.alpha);
    }

    // ---------- ADDITIVE QUADS (tracers, flares, glow) ----------
    // Corners expanded on CPU with camera right/up; uv in [-1,1].
    struct QuadIn {
        float3 pos [[attribute(0)]];
        float4 color [[attribute(1)]];
        float2 uv [[attribute(2)]];
    };
    struct QuadOut {
        float4 pos [[position]];
        float4 color;
        float2 uv;
    };
    vertex QuadOut quadVertex(QuadIn in [[stage_in]],
                              constant Uniforms& u [[buffer(1)]]) {
        QuadOut o;
        o.pos = u.viewProj * float4(in.pos, 1.0);
        o.color = in.color;
        o.uv = in.uv;
        return o;
    }
    fragment float4 quadFragment(QuadOut in [[stage_in]]) {
        float d = length(in.uv);
        float fall = clamp(1.0 - d, 0.0, 1.0);
        fall = fall * fall;
        return float4(in.color.rgb * fall * in.color.a, fall * in.color.a);
    }
    """
}
