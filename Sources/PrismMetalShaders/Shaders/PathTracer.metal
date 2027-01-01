// Prism Metal: BVH path tracer, denoiser and tonemapper.
//
// Every function has a counterpart in PrismMetalCore (BVH.swift, Sampling.swift,
// ReferenceTracer.swift, PostProcess.swift) with the same operations in the same order, and the
// parity checks compare the two bit by bit. For that reason this file:
//   - is compiled without fast math and without fused multiply-adds;
//   - uses only operations that IEEE 754 rounds exactly (+ - * / sqrt) on the path tracing side, and
//     its own dot, cross and sine instead of the library versions, whose rounding is unspecified.

#include <metal_stdlib>

#pragma METAL fp contract(off)

using namespace metal;

// MARK: Shared layouts (GPUTypes.swift)

struct BVHNode {
    packed_float3 lower;
    uint first;  // Leaf: first primitive. Interior: left child, with the right child next to it.
    packed_float3 upper;
    uint count;  // Number of primitives, 0 for interior nodes.
};

struct Primitive {
    float4 a;  // Triangle: first vertex, normal.x. Sphere: centre, radius.
    float4 b;  // Triangle: first edge, normal.y.
    float4 c;  // Triangle: second edge, normal.z.
    uint kind;
    uint material;
    uint light;
    uint reserved;
};

struct Material {
    float4 baseRoughness;
    float4 emissionMetallic;
    float ior;
    uint kind;
    uint reserved0;
    uint reserved1;
};

struct Light {
    uint primitive;
    float probability;
    float cumulative;
    float area;
};

struct TraceParameters {
    float4 origin;    // w: lens radius
    float4 right;     // Half the image plane's width at distance 1. w: focus distance
    float4 up;        // Half the image plane's height at distance 1. w: glass IOR override, or 0
    float4 forward;
    float4 lensRight;
    float4 lensUp;
    float4 skyHorizon;
    float4 skyZenith;
    uint4 frame;      // width, height, sample index, seed
    uint4 limits;     // light count, maximum bounces
};

struct RayRecord {
    float4 origin;
    float4 direction;
};

struct HitRecord {
    float t;
    uint primitive;
    uint2 reserved;
    float4 normal;
};

struct DenoiseParameters {
    uint4 frame;  // width, height, step (0 clamps fireflies instead of filtering)
    float4 sigma; // x: relative luminance tolerance
};

struct TonemapParameters {
    uint4 frame;  // width, height
    float4 exposure;
};

constant uint kTriangle = 0;
constant uint kDiffuse = 0;
constant uint kGlass = 2;
constant uint kEmissive = 3;
constant uint kNone = 0xFFFFFFFFu;
constant float kFar = 1e30f;
constant float kPi = 3.14159274f;
constant float kInversePi = 0.318309873f;
constant uint kStackSize = 64;
constant uint kRouletteStart = 3;

// MARK: Maths

inline float dot3(float3 a, float3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; }

inline float3 cross3(float3 a, float3 b) {
    return float3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x);
}

inline float3 unit(float3 v) { return v / sqrt(dot3(v, v)); }

inline float luminance(float3 c) { return dot3(c, float3(0.2126f, 0.7152f, 0.0722f)); }

/// (cos, sin) of a full turn times u.
inline float2 cosSinTurn(float u) {
    float scaled = u * 4.0f;
    float quadrant = floor(scaled + 0.5f);
    float a = (scaled - quadrant) * 1.57079637f;
    float a2 = a * a;
    float s = a * (1.0f - a2 * (0.166666672f - a2 * (0.00833333377f - a2 * 0.000198412701f)));
    float c = 1.0f - a2 * (0.5f - a2 * (0.0416666679f - a2 * (0.00138888892f - a2 * 0.0000248015876f)));
    switch (uint(quadrant) & 3u) {
        case 0: return float2(c, s);
        case 1: return float2(-s, c);
        case 2: return float2(-c, -s);
        default: return float2(s, -c);
    }
}

struct Basis {
    float3 x;
    float3 y;
    float3 z;

    float3 world(float3 v) const { return x * v.x + y * v.y + z * v.z; }
    float3 local(float3 v) const { return float3(dot3(v, x), dot3(v, y), dot3(v, z)); }
};

inline Basis makeBasis(float3 n) {
    float s = n.z >= 0.0f ? 1.0f : -1.0f;
    float a = -1.0f / (s + n.z);
    float b = n.x * n.y * a;
    Basis basis;
    basis.x = float3(1.0f + s * n.x * n.x * a, s * b, -s * n.x);
    basis.y = float3(b, s + n.y * n.y * a, -n.y);
    basis.z = n;
    return basis;
}

// MARK: PCG32

struct PCG32 {
    ulong state;
    ulong increment;

    uint next() {
        ulong old = state;
        state = old * 6364136223846793005ul + increment;
        uint shifted = uint(((old >> 18) ^ old) >> 27);
        uint rotation = uint(old >> 59);
        return (shifted >> rotation) | (shifted << ((32u - rotation) & 31u));
    }

    /// Uniform in [0, 1).
    float uniform() { return float(next() >> 8) * 5.9604644775390625e-8f; }
};

inline ulong mix64(ulong value) {
    ulong z = value + 0x9E3779B97F4A7C15ul;
    z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ul;
    z = (z ^ (z >> 27)) * 0x94D049BB133111EBul;
    return z ^ (z >> 31);
}

inline PCG32 makeRandom(uint pixel, uint sample, uint seed) {
    PCG32 random;
    random.state = 0;
    random.increment = (ulong(sample) << 1) | 1ul;
    random.next();
    random.state += mix64((ulong(seed) << 32) | ulong(pixel));
    random.next();
    return random;
}

// MARK: Intersection

struct Ray {
    float3 origin;
    float3 direction;  // Unit length.
};

struct Hit {
    float t;
    uint primitive;
};

struct SceneData {
    device const BVHNode *nodes;
    device const Primitive *primitives;
    device const Material *materials;
    device const Light *lights;
};

inline float safeInverse(float d) { return abs(d) < 1e-12f ? (d < 0.0f ? -1e12f : 1e12f) : 1.0f / d; }

/// Entry distance into the box, or kFar when the ray misses it or enters beyond `limit`.
inline float intersectBox(device const BVHNode &node, float3 origin, float3 inverse, float limit) {
    float3 t0 = (float3(node.lower) - origin) * inverse;
    float3 t1 = (float3(node.upper) - origin) * inverse;
    float3 entry = min(t0, t1);
    float3 exit = max(t0, t1);
    float tNear = max(max(entry.x, entry.y), max(entry.z, 0.0f));
    // The factor covers the rounding of the three slab distances.
    float tFar = min(min(exit.x, exit.y), exit.z) * 1.0000005f;
    return tNear <= tFar && tNear <= limit ? tNear : kFar;
}

/// Möller-Trumbore. Returns kFar for a miss.
inline float intersectTriangle(device const Primitive &p, Ray ray) {
    float3 e1 = p.b.xyz;
    float3 e2 = p.c.xyz;
    float3 h = cross3(ray.direction, e2);
    float determinant = dot3(e1, h);
    if (abs(determinant) < 1e-12f) { return kFar; }
    float inverse = 1.0f / determinant;
    float3 s = ray.origin - p.a.xyz;
    float u = dot3(s, h) * inverse;
    if (!(u >= 0.0f && u <= 1.0f)) { return kFar; }
    float3 q = cross3(s, e1);
    float v = dot3(ray.direction, q) * inverse;
    if (!(v >= 0.0f && u + v <= 1.0f)) { return kFar; }
    float t = dot3(e2, q) * inverse;
    return t > 0.0f ? t : kFar;
}

/// Measures the discriminant from the closest approach, which stays accurate for small, distant spheres.
inline float intersectSphere(device const Primitive &p, Ray ray) {
    float radius = p.a.w;
    float3 f = ray.origin - p.a.xyz;
    float b = -dot3(f, ray.direction);
    float3 nearest = f + ray.direction * b;
    float discriminant = radius * radius - dot3(nearest, nearest);
    if (discriminant < 0.0f) { return kFar; }
    float root = sqrt(discriminant);
    float q = b >= 0.0f ? b + root : b - root;
    float c = dot3(f, f) - radius * radius;
    float other = q == 0.0f ? 0.0f : c / q;
    float t0 = min(q, other);
    float t1 = max(q, other);
    return t0 > 0.0f ? t0 : (t1 > 0.0f ? t1 : kFar);
}

inline float intersect(device const Primitive &p, Ray ray) {
    return p.kind == kTriangle ? intersectTriangle(p, ray) : intersectSphere(p, ray);
}

/// Outward unit normal.
inline float3 normalAt(device const Primitive &p, float3 position) {
    return p.kind == kTriangle ? float3(p.a.w, p.b.w, p.c.w) : unit(position - p.a.xyz);
}

/// The nearest hit. Equal distances resolve to the lower primitive index, so the result does not
/// depend on the traversal order.
inline Hit closestHit(SceneData scene, Ray ray) {
    float3 inverse = float3(safeInverse(ray.direction.x), safeInverse(ray.direction.y), safeInverse(ray.direction.z));
    Hit best = {kFar, kNone};
    uint stack[kStackSize];
    uint depth = 0;
    uint current = 0;
    if (intersectBox(scene.nodes[0], ray.origin, inverse, kFar) == kFar) { return best; }
    while (true) {
        device const BVHNode &node = scene.nodes[current];
        if (node.count > 0) {
            for (uint i = node.first; i < node.first + node.count; i++) {
                float t = intersect(scene.primitives[i], ray);
                if (t < best.t || (t == best.t && i < best.primitive && t < kFar)) {
                    best.t = t;
                    best.primitive = i;
                }
            }
        } else {
            uint closer = node.first;
            uint farther = node.first + 1;
            float closerT = intersectBox(scene.nodes[closer], ray.origin, inverse, best.t);
            float fartherT = intersectBox(scene.nodes[farther], ray.origin, inverse, best.t);
            if (fartherT < closerT) {
                uint index = closer;
                closer = farther;
                farther = index;
                float t = closerT;
                closerT = fartherT;
                fartherT = t;
            }
            if (closerT < kFar) {
                if (fartherT < kFar) { stack[depth++] = farther; }
                current = closer;
                continue;
            }
        }
        if (depth == 0) { break; }
        current = stack[--depth];
    }
    return best;
}

/// Whether anything lies closer than `limit`.
inline bool isOccluded(SceneData scene, Ray ray, float limit) {
    float3 inverse = float3(safeInverse(ray.direction.x), safeInverse(ray.direction.y), safeInverse(ray.direction.z));
    uint stack[kStackSize];
    uint depth = 0;
    stack[depth++] = 0;
    while (depth > 0) {
        device const BVHNode &node = scene.nodes[stack[--depth]];
        if (intersectBox(node, ray.origin, inverse, limit) == kFar) { continue; }
        if (node.count > 0) {
            for (uint i = node.first; i < node.first + node.count; i++) {
                if (intersect(scene.primitives[i], ray) < limit) { return true; }
            }
        } else {
            stack[depth++] = node.first + 1;
            stack[depth++] = node.first;
        }
    }
    return false;
}

// MARK: Materials

inline float pow5(float x) {
    float x2 = x * x;
    return x2 * x2 * x;
}

inline float3 cosineHemisphere(float u1, float u2) {
    float radius = sqrt(u1);
    float2 turn = cosSinTurn(u2);
    return float3(radius * turn.x, radius * turn.y, sqrt(max(0.0f, 1.0f - u1)));
}

struct BSDFValue {
    float3 value;  // BSDF times the cosine of the light direction.
    float pdf;
};

inline float3 specularF0(device const Material &m) {
    float metallic = m.emissionMetallic.w;
    return float3(0.04f * (1.0f - metallic)) + m.baseRoughness.xyz * metallic;
}

/// Chance of sampling the GGX lobe rather than the diffuse one.
inline float specularProbability(device const Material &m, float nv) {
    float metallic = m.emissionMetallic.w;
    float diffuse = luminance(m.baseRoughness.xyz) * (1.0f - metallic);
    if (diffuse <= 0.0f) { return 1.0f; }
    float f0 = luminance(specularF0(m));
    float specular = f0 + (1.0f - f0) * pow5(1.0f - nv);
    return min(max(specular / (specular + diffuse), 0.1f), 0.9f);
}

/// Lambert, or GGX with height-correlated Smith masking over a Lambert base.
inline BSDFValue evaluateBSDF(device const Material &m, float3 n, float3 v, float3 l) {
    BSDFValue result = {float3(0.0f), 0.0f};
    float nl = dot3(n, l);
    if (nl <= 0.0f) { return result; }
    float3 base = m.baseRoughness.xyz;
    if (m.kind == kDiffuse) {
        result.value = base * (kInversePi * nl);
        result.pdf = kInversePi * nl;
        return result;
    }
    float metallic = m.emissionMetallic.w;
    float nv = max(dot3(n, v), 1e-4f);
    float3 h = unit(v + l);
    float nh = max(dot3(n, h), 0.0f);
    float vh = min(max(dot3(v, h), 0.0f), 1.0f);
    float alpha = m.baseRoughness.w * m.baseRoughness.w;
    float a2 = alpha * alpha;
    float k = nh * nh * (a2 - 1.0f) + 1.0f;
    float distribution = a2 / (kPi * k * k);
    float rootV = sqrt(nv * nv * (1.0f - a2) + a2);
    float rootL = sqrt(nl * nl * (1.0f - a2) + a2);
    float visibility = 0.5f / (nl * rootV + nv * rootL);
    float3 f0 = specularF0(m);
    float3 fresnel = f0 + (float3(1.0f) - f0) * pow5(1.0f - vh);
    float3 specular = fresnel * (distribution * visibility);
    float3 diffuse = (float3(1.0f) - fresnel) * base * ((1.0f - metallic) * kInversePi);
    float chance = specularProbability(m, nv);
    float specularPdf = distribution * 0.5f / (nv + rootV);
    result.value = (specular + diffuse) * nl;
    result.pdf = chance * specularPdf + (1.0f - chance) * (kInversePi * nl);
    return result;
}

/// A direction for the next bounce. It can point below the surface; evaluateBSDF then returns zero.
inline float3 sampleBSDF(device const Material &m, float3 n, float3 v, float u0, float u1, float u2) {
    Basis basis = makeBasis(n);
    if (m.kind == kDiffuse || u0 >= specularProbability(m, max(dot3(n, v), 1e-4f))) {
        return basis.world(cosineHemisphere(u1, u2));
    }
    // Visible GGX normals through a spherical cap (Dupuy and Benyoub, 2023).
    float alpha = m.baseRoughness.w * m.baseRoughness.w;
    float3 local = basis.local(v);
    float3 stretched = unit(float3(local.x * alpha, local.y * alpha, max(local.z, 1e-4f)));
    float z = (1.0f - u1) * (1.0f + stretched.z) - stretched.z;
    float radius = sqrt(max(0.0f, 1.0f - z * z));
    float2 turn = cosSinTurn(u2);
    float3 cap = float3(radius * turn.x, radius * turn.y, z) + stretched;
    float3 h = basis.world(unit(float3(cap.x * alpha, cap.y * alpha, max(cap.z, 1e-6f))));
    return unit(h * (2.0f * dot3(v, h)) - v);
}

/// Schlick reflectance of a smooth interface. `eta` is the incident index over the transmitted one.
inline float schlickDielectric(float cosine, float eta) {
    // Schlick's curve always reaches 1 at grazing angles, but an index-matched interface is invisible.
    if (eta == 1.0f) { return 0.0f; }
    float sin2 = eta * eta * (1.0f - cosine * cosine);
    if (sin2 >= 1.0f) { return 1.0f; }
    float c = eta > 1.0f ? sqrt(1.0f - sin2) : cosine;
    float r = (eta - 1.0f) / (eta + 1.0f);
    float r0 = r * r;
    return r0 + (1.0f - r0) * pow5(1.0f - c);
}

/// Snell refraction about the normal `n` on the incident side. Needs sin2 < 1.
inline float3 refractRay(float3 direction, float3 n, float cosine, float eta) {
    float sin2 = eta * eta * (1.0f - cosine * cosine);
    return unit(direction * eta + n * (eta * cosine - sqrt(max(0.0f, 1.0f - sin2))));
}

// MARK: Lights

struct LightSample {
    float3 direction;
    float3 emission;
    float distance;
    float pdf;  // Per solid angle, including the choice of light. 0 when there is no sample.
};

/// 1 - cos of the half angle that the sphere covers, without cancellation. 0 from inside.
inline float coneHeight(float distance2, float radius) {
    float sin2 = radius * radius / distance2;
    return sin2 >= 1.0f ? 0.0f : sin2 / (1.0f + sqrt(1.0f - sin2));
}

inline LightSample sampleLight(SceneData scene, uint lightCount, float3 origin, float u0, float u1, float u2) {
    LightSample result = {float3(0.0f), float3(0.0f), 0.0f, 0.0f};
    uint index = 0;
    while (index + 1 < lightCount && u0 >= scene.lights[index].cumulative) { index++; }
    device const Light &light = scene.lights[index];
    device const Primitive &p = scene.primitives[light.primitive];
    result.emission = scene.materials[p.material].emissionMetallic.xyz;
    if (p.kind == kTriangle) {
        float root = sqrt(u1);
        float3 point = p.a.xyz + p.b.xyz * (root * (1.0f - u2)) + p.c.xyz * (root * u2);
        float3 offset = point - origin;
        float distance2 = dot3(offset, offset);
        float distance = sqrt(distance2);
        float3 direction = offset / distance;
        float cosine = abs(dot3(direction, float3(p.a.w, p.b.w, p.c.w)));
        if (cosine < 1e-6f) { return result; }
        result.direction = direction;
        result.distance = distance;
        result.pdf = light.probability * distance2 / (cosine * light.area);
        return result;
    }
    float3 offset = p.a.xyz - origin;
    float distance2 = dot3(offset, offset);
    float height = coneHeight(distance2, p.a.w);
    if (height <= 0.0f) { return result; }
    float z = 1.0f - u1 * height;
    float radius = sqrt(max(0.0f, 1.0f - z * z));
    float2 turn = cosSinTurn(u2);
    Basis basis = makeBasis(offset / sqrt(distance2));
    Ray ray = {origin, unit(basis.world(float3(radius * turn.x, radius * turn.y, z)))};
    float t = intersectSphere(p, ray);
    if (t >= kFar) { return result; }
    result.direction = ray.direction;
    result.distance = t;
    result.pdf = light.probability / (2.0f * kPi * height);
    return result;
}

/// Density with which sampleLight would have produced this hit.
inline float lightPdf(SceneData scene, device const Primitive &p, Ray ray, float t) {
    device const Light &light = scene.lights[p.light];
    if (p.kind == kTriangle) {
        float cosine = abs(dot3(ray.direction, float3(p.a.w, p.b.w, p.c.w)));
        return cosine < 1e-6f ? 0.0f : light.probability * (t * t) / (cosine * light.area);
    }
    float3 offset = p.a.xyz - ray.origin;
    float height = coneHeight(dot3(offset, offset), p.a.w);
    return height <= 0.0f ? 0.0f : light.probability / (2.0f * kPi * height);
}

inline float powerHeuristic(float a, float b) {
    float a2 = a * a;
    return a2 / (a2 + b * b);
}

// MARK: Path tracing

inline float3 offsetPoint(float3 p, float3 n) {
    float scale = max(1.0f, max(abs(p.x), max(abs(p.y), abs(p.z))));
    return p + n * (1e-4f * scale);
}

inline float3 sky(constant TraceParameters &parameters, float3 direction) {
    float height = max(direction.y, 0.0f);
    return parameters.skyHorizon.xyz + (parameters.skyZenith.xyz - parameters.skyHorizon.xyz) * height;
}

inline Ray cameraRay(constant TraceParameters &parameters, uint2 pixel, thread PCG32 &random) {
    float x = (float(pixel.x) + random.uniform()) / float(parameters.frame.x) * 2.0f - 1.0f;
    float y = 1.0f - (float(pixel.y) + random.uniform()) / float(parameters.frame.y) * 2.0f;
    float lens = sqrt(random.uniform()) * parameters.origin.w;
    float2 turn = cosSinTurn(random.uniform());
    float3 direction = parameters.forward.xyz + parameters.right.xyz * x + parameters.up.xyz * y;
    float3 offset = parameters.lensRight.xyz * (lens * turn.x) + parameters.lensUp.xyz * (lens * turn.y);
    Ray ray;
    ray.origin = parameters.origin.xyz + offset;
    ray.direction = unit(direction * parameters.right.w - offset);
    return ray;
}

/// Radiance along one camera path. `guide` receives the first hit's facing normal and distance.
inline float3 tracePath(SceneData scene, constant TraceParameters &parameters, Ray ray, thread PCG32 &random,
                        thread float4 &guide) {
    uint lightCount = parameters.limits.x;
    uint maxBounces = parameters.limits.y;
    float3 radiance = float3(0.0f);
    float3 throughput = float3(1.0f);
    float scatterPdf = 0.0f;  // 0 after the camera and after glass, which lights cannot be sampled through.
    guide = float4(0.0f);

    for (uint bounce = 0; bounce <= maxBounces; bounce++) {
        Hit hit = closestHit(scene, ray);
        if (hit.primitive == kNone) {
            radiance += throughput * sky(parameters, ray.direction);
            break;
        }
        device const Primitive &primitive = scene.primitives[hit.primitive];
        device const Material &material = scene.materials[primitive.material];
        float3 position = ray.origin + ray.direction * hit.t;
        float3 outward = normalAt(primitive, position);
        float facing = dot3(ray.direction, outward);
        float3 normal = facing < 0.0f ? outward : -outward;
        if (bounce == 0) { guide = float4(normal, hit.t); }

        if (material.kind == kEmissive) {
            float weight = scatterPdf > 0.0f
                ? powerHeuristic(scatterPdf, lightPdf(scene, primitive, ray, hit.t)) : 1.0f;
            radiance += throughput * material.emissionMetallic.xyz * weight;
            break;
        }
        if (bounce == maxBounces) { break; }

        if (material.kind == kGlass) {
            float ior = parameters.up.w > 0.0f ? parameters.up.w : material.ior;
            float eta = facing < 0.0f ? 1.0f / ior : ior;
            float cosine = min(abs(facing), 1.0f);
            // Radiance scales by eta squared on entry and back on exit, so it is left out of both.
            if (random.uniform() < schlickDielectric(cosine, eta)) {
                ray.origin = offsetPoint(position, normal);
                ray.direction = unit(ray.direction + normal * (2.0f * cosine));
            } else {
                ray.origin = offsetPoint(position, -normal);
                ray.direction = refractRay(ray.direction, normal, cosine, eta);
                throughput *= material.baseRoughness.xyz;
            }
            scatterPdf = 0.0f;
        } else {
            float3 view = -ray.direction;
            float3 origin = offsetPoint(position, normal);
            if (lightCount > 0) {
                float u0 = random.uniform();
                float u1 = random.uniform();
                float u2 = random.uniform();
                LightSample light = sampleLight(scene, lightCount, origin, u0, u1, u2);
                if (light.pdf > 0.0f) {
                    BSDFValue scatter = evaluateBSDF(material, normal, view, light.direction);
                    Ray shadow = {origin, light.direction};
                    if (scatter.pdf > 0.0f && !isOccluded(scene, shadow, light.distance * 0.9995f)) {
                        float weight = powerHeuristic(light.pdf, scatter.pdf);
                        radiance += throughput * scatter.value * light.emission * (weight / light.pdf);
                    }
                }
            }
            float u0 = random.uniform();
            float u1 = random.uniform();
            float u2 = random.uniform();
            float3 direction = sampleBSDF(material, normal, view, u0, u1, u2);
            BSDFValue scatter = evaluateBSDF(material, normal, view, direction);
            if (scatter.pdf <= 0.0f) { break; }
            throughput *= scatter.value / scatter.pdf;
            scatterPdf = scatter.pdf;
            ray.origin = origin;
            ray.direction = direction;
        }

        if (bounce >= kRouletteStart) {
            float survival = min(max(max(throughput.x, max(throughput.y, throughput.z)), 0.05f), 0.95f);
            if (random.uniform() >= survival) { break; }
            throughput /= survival;
        }
    }
    return radiance;
}

// MARK: Kernels

/// Closest hits of arbitrary rays, for comparison with the CPU.
kernel void bvh_raycast_parity(device const BVHNode *nodes [[buffer(0)]],
                               device const Primitive *primitives [[buffer(1)]],
                               device const RayRecord *rays [[buffer(2)]],
                               device HitRecord *hits [[buffer(3)]],
                               constant uint &count [[buffer(4)]],
                               uint index [[thread_position_in_grid]]) {
    if (index >= count) { return; }
    SceneData scene = {nodes, primitives, nullptr, nullptr};
    Ray ray = {rays[index].origin.xyz, rays[index].direction.xyz};
    Hit hit = closestHit(scene, ray);
    HitRecord record = {hit.t, hit.primitive, uint2(0), float4(0.0f)};
    if (hit.primitive != kNone) {
        record.normal = float4(normalAt(primitives[hit.primitive], ray.origin + ray.direction * hit.t), 0.0f);
    }
    hits[index] = record;
}

/// The first four draws of each pixel's generator, for comparison with the CPU.
kernel void pcg32_parity(device uint4 *draws [[buffer(0)]],
                         constant uint4 &parameters [[buffer(1)]],  // count, sample, seed
                         uint index [[thread_position_in_grid]]) {
    if (index >= parameters.x) { return; }
    PCG32 random = makeRandom(index, parameters.y, parameters.z);
    uint4 values;
    for (uint i = 0; i < 4; i++) { values[i] = random.next(); }
    draws[index] = values;
}

/// Adds one sample per pixel to the running means.
kernel void path_trace_accumulate(device const BVHNode *nodes [[buffer(0)]],
                                  device const Primitive *primitives [[buffer(1)]],
                                  device const Material *materials [[buffer(2)]],
                                  device const Light *lights [[buffer(3)]],
                                  constant TraceParameters &parameters [[buffer(4)]],
                                  device float4 *accumulation [[buffer(5)]],
                                  device float4 *guides [[buffer(6)]],
                                  uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= parameters.frame.x || pixel.y >= parameters.frame.y) { return; }
    uint index = pixel.y * parameters.frame.x + pixel.x;
    uint sample = parameters.frame.z;
    PCG32 random = makeRandom(index, sample, parameters.frame.w);
    Ray ray = cameraRay(parameters, pixel, random);
    SceneData scene = {nodes, primitives, materials, lights};
    float4 guide;
    float4 color = float4(tracePath(scene, parameters, ray, random, guide), 1.0f);
    if (sample == 0) {
        accumulation[index] = color;
        guides[index] = guide;
    } else {
        float count = float(sample + 1);
        float4 mean = accumulation[index];
        float4 guideMean = guides[index];
        accumulation[index] = mean + (color - mean) / count;
        guides[index] = guideMean + (guide - guideMean) / count;
    }
}

/// One pass of the edge-preserving filter. Step 0 limits each pixel to its brightest neighbour; the
/// following passes blur over a 3x3 kernel with holes, guided by normal, distance and luminance.
kernel void atrous_denoise(device const float4 *source [[buffer(0)]],
                           device const float4 *guides [[buffer(1)]],
                           device float4 *destination [[buffer(2)]],
                           constant DenoiseParameters &parameters [[buffer(3)]],
                           uint2 pixel [[thread_position_in_grid]]) {
    int width = int(parameters.frame.x);
    int height = int(parameters.frame.y);
    int2 position = int2(pixel);
    if (position.x >= width || position.y >= height) { return; }
    int index = position.y * width + position.x;
    int step = int(parameters.frame.z);
    int reach = max(step, 1);
    float3 center = source[index].xyz;
    float4 guide = guides[index];
    float centerLuminance = luminance(center);

    float brightest = 0.0f;
    float3 sum = center * 0.25f;
    float total = 0.25f;
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            int x = position.x + dx * reach;
            int y = position.y + dy * reach;
            if ((dx == 0 && dy == 0) || x < 0 || y < 0 || x >= width || y >= height) { continue; }
            float3 color = source[y * width + x].xyz;
            float4 other = guides[y * width + x];
            float value = luminance(color);
            brightest = max(brightest, value);

            float normal = max(dot3(guide.xyz, other.xyz), 0.0f);
            for (int i = 0; i < 5; i++) { normal *= normal; }
            float depth = (other.w - guide.w) / (0.02f * float(reach) * guide.w + 1e-4f);
            float light = (value - centerLuminance) / (parameters.sigma.x * (centerLuminance + 0.05f));
            float spatial = dx == 0 || dy == 0 ? 0.125f : 0.0625f;
            float weight = spatial * normal / ((1.0f + depth * depth) * (1.0f + light * light));
            sum += color * weight;
            total += weight;
        }
    }
    if (step == 0) {
        float scale = centerLuminance > brightest ? brightest / centerLuminance : 1.0f;
        destination[index] = float4(center * scale, 1.0f);
    } else {
        destination[index] = float4(sum / total, 1.0f);
    }
}

/// Filmic curve fitted to the ACES reference rendering (Narkowicz, 2015).
inline float3 acesFilmic(float3 x) {
    return clamp((x * (x * 2.51f + 0.03f)) / (x * (x * 2.43f + 0.59f) + 0.14f), 0.0f, 1.0f);
}

inline float encodeSRGB(float c) {
    return c <= 0.0031308f ? c * 12.92f : 1.055f * pow(c, 1.0f / 2.4f) - 0.055f;
}

kernel void tonemap_present(device const float4 *source [[buffer(0)]],
                            constant TonemapParameters &parameters [[buffer(1)]],
                            texture2d<float, access::write> destination [[texture(0)]],
                            uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= parameters.frame.x || pixel.y >= parameters.frame.y) { return; }
    float3 color = acesFilmic(source[pixel.y * parameters.frame.x + pixel.x].xyz * parameters.exposure.x);
    destination.write(float4(encodeSRGB(color.x), encodeSRGB(color.y), encodeSRGB(color.z), 1.0f), pixel);
}
