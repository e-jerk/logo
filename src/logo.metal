#include <metal_stdlib>
using namespace metal;

// SDF functions for shape rendering
float sdRoundedBox(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

float sdBox(float2 p, float2 b) {
    float2 d = abs(p) - b;
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
}

// Simple hash for deterministic randomness
float hash(float n) {
    return fract(sin(n) * 43758.5453123);
}

float hash2(float2 p) {
    return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453123);
}

struct BoxState {
    float2 pos;
    float2 vel;
    float rot;
    float rotVel;
};

// Simulate physics with gravity
void simulatePhysics(float totalTime, float boxSize, float bounds,
                     thread float2* positions, thread float* rotations) {
    const float gravity = -1.8;
    const float friction = 0.98;
    const float bounceFriction = 0.75;
    const float rotFriction = 0.995;  // Gentle per-frame decay for smooth bezier-like easing
    const float rotThreshold = 0.02;  // Stop rotation below this threshold
    const float dt = 0.012;
    const int maxSteps = 800;

    float wallLimit = bounds - boxSize - 0.03;
    float floorY = -wallLimit;

    // Initialize boxes - start clustered at center top
    BoxState boxes[9];
    for (int i = 0; i < 9; i++) {
        // Start in a 3x3 grid at center
        int gx = i % 3 - 1;
        int gy = i / 3;
        boxes[i].pos = float2(gx * 0.25, 0.3 + gy * 0.25);

        // Random initial velocities
        float h1 = hash(float(i) * 7.3 + 1.0);
        float h2 = hash(float(i) * 13.7 + 2.0);
        boxes[i].vel = float2((h1 - 0.5) * 0.8, (h2 - 0.5) * 0.3);

        // Random rotation
        boxes[i].rot = 0.0;
        boxes[i].rotVel = (hash(float(i) * 23.1 + 3.0) - 0.5) * 8.0;
    }

    int steps = min(int(totalTime / dt), maxSteps);

    for (int step = 0; step < steps; step++) {
        // Update each box
        for (int i = 0; i < 9; i++) {
            // Apply gravity
            boxes[i].vel.y += gravity * dt;

            // Apply friction
            boxes[i].vel *= friction;
            boxes[i].rotVel *= rotFriction;

            // Stop rotation if below threshold
            if (abs(boxes[i].rotVel) < rotThreshold) {
                boxes[i].rotVel = 0.0;
            }

            // Update position
            boxes[i].pos += boxes[i].vel * dt;
            boxes[i].rot += boxes[i].rotVel * dt;

            // Bounce off walls
            if (boxes[i].pos.x > wallLimit) {
                boxes[i].pos.x = wallLimit;
                boxes[i].vel.x = -boxes[i].vel.x * bounceFriction;
            }
            if (boxes[i].pos.x < -wallLimit) {
                boxes[i].pos.x = -wallLimit;
                boxes[i].vel.x = -boxes[i].vel.x * bounceFriction;
            }

            // Bounce off ceiling
            if (boxes[i].pos.y > wallLimit) {
                boxes[i].pos.y = wallLimit;
                boxes[i].vel.y = -boxes[i].vel.y * bounceFriction;
            }

            // Bounce off floor
            if (boxes[i].pos.y < floorY) {
                boxes[i].pos.y = floorY;
                boxes[i].vel.y = -boxes[i].vel.y * bounceFriction;

                // Box angle determines which corner hits first
                // Normalize angle to [-pi, pi] range
                float angle = fmod(boxes[i].rot, 2.0 * M_PI_F);
                if (angle > M_PI_F) angle -= 2.0 * M_PI_F;
                if (angle < -M_PI_F) angle += 2.0 * M_PI_F;

                // Corner impact creates torque opposing the tilt (gentler)
                float impactTorque = -angle * 1.5 * abs(boxes[i].vel.y);
                boxes[i].rotVel += impactTorque;

                // Horizontal friction on floor
                boxes[i].vel.x *= 0.9;
            }
        }

        // Box-box collisions
        float minDist = boxSize * 2.1;
        for (int i = 0; i < 9; i++) {
            for (int j = i + 1; j < 9; j++) {
                float2 diff = boxes[j].pos - boxes[i].pos;
                float dist = length(diff);
                if (dist < minDist && dist > 0.001) {
                    float2 normal = normalize(diff);
                    float overlap = minDist - dist;

                    // Separate boxes
                    boxes[i].pos -= normal * overlap * 0.5;
                    boxes[j].pos += normal * overlap * 0.5;

                    // Exchange velocities along collision normal
                    float vi = dot(boxes[i].vel, normal);
                    float vj = dot(boxes[j].vel, normal);
                    boxes[i].vel += normal * (vj - vi) * 0.5 * bounceFriction;
                    boxes[j].vel += normal * (vi - vj) * 0.5 * bounceFriction;

                    // Collision causes gentle decay and adds rotation from impact
                    boxes[i].rotVel *= 0.92;
                    boxes[j].rotVel *= 0.92;
                    boxes[i].rotVel += (vj - vi) * 0.2;
                    boxes[j].rotVel -= (vj - vi) * 0.2;
                }
            }
        }
    }

    // Output final positions and rotations
    for (int i = 0; i < 9; i++) {
        positions[i] = boxes[i].pos;
        rotations[i] = boxes[i].rot;
    }
}

// Letter SDFs
float letterE(float2 uv, float scale) {
    uv = uv / scale;
    float vertical = sdBox(uv - float2(-0.3, 0.0), float2(0.1, 0.45));
    float top = sdBox(uv - float2(0.0, 0.35), float2(0.32, 0.1));
    float mid = sdBox(uv - float2(-0.05, 0.0), float2(0.27, 0.08));
    float bot = sdBox(uv - float2(0.0, -0.35), float2(0.32, 0.1));
    return min(min(vertical, top), min(mid, bot)) * scale;
}

float letterSlash(float2 uv, float scale) {
    uv = uv / scale;
    float angle = 0.3;
    float2 rotated = float2(
        uv.x * cos(angle) - uv.y * sin(angle),
        uv.x * sin(angle) + uv.y * cos(angle)
    );
    return sdBox(rotated, float2(0.08, 0.52)) * scale;
}

float letterJ(float2 uv, float scale) {
    uv = uv / scale;
    float thickness = 0.1;
    // Vertical stem on right side
    float vertical = sdBox(uv - float2(0.1, 0.15), float2(thickness, 0.35));
    // Hook - larger arc for the curved bottom
    float2 hookCenter = float2(-0.15, -0.2);
    float hookRadius = 0.25;
    float hookDist = length(uv - hookCenter) - hookRadius;
    float hook = abs(hookDist) - thickness;
    // Keep only the bottom half of the circle
    hook = max(hook, uv.y - hookCenter.y);
    return min(vertical, hook) * scale;
}

float letterR(float2 uv, float scale) {
    uv = uv / scale;
    float thickness = 0.1;
    float vertical = sdBox(uv - float2(-0.2, 0.0), float2(thickness, 0.45));
    float topBar = sdBox(uv - float2(0.0, 0.35), float2(0.18, thickness));
    float midBar = sdBox(uv - float2(0.0, 0.05), float2(0.18, thickness));
    float2 arcCenter = float2(0.08, 0.2);
    float arcRadius = 0.15;
    float arcDist = length(uv - arcCenter) - arcRadius;
    float arc = abs(arcDist) - thickness;
    arc = max(arc, arcCenter.x - uv.x);
    float bump = min(min(topBar, midBar), arc);
    float2 loStart = float2(-0.1, 0.0);
    float2 loEnd = float2(0.24, -0.42);
    float2 loDir = normalize(loEnd - loStart);
    float2 loPerp = float2(-loDir.y, loDir.x);
    float loProj = dot(uv - loStart, loDir);
    float loDist = abs(dot(uv - loStart, loPerp));
    float loLen = length(loEnd - loStart);
    float leg = max(loDist - thickness, max(-loProj, loProj - loLen));
    return min(min(vertical, bump), leg) * scale;
}

float letterK(float2 uv, float scale) {
    uv = uv / scale;
    float vertical = sdBox(uv - float2(-0.2, 0.0), float2(0.1, 0.45));
    float2 upUv = uv;
    float2 upStart = float2(-0.1, 0.0);
    float2 upEnd = float2(0.25, 0.4);
    float2 upDir = normalize(upEnd - upStart);
    float2 upPerp = float2(-upDir.y, upDir.x);
    float upProj = dot(upUv - upStart, upDir);
    float upDist = abs(dot(upUv - upStart, upPerp));
    float upLen = length(upEnd - upStart);
    float upper = max(upDist - 0.1, max(-upProj, upProj - upLen));
    float2 loStart = float2(-0.1, 0.0);
    float2 loEnd = float2(0.28, -0.42);
    float2 loDir = normalize(loEnd - loStart);
    float2 loPerp = float2(-loDir.y, loDir.x);
    float loProj = dot(uv - loStart, loDir);
    float loDist = abs(dot(uv - loStart, loPerp));
    float loLen = length(loEnd - loStart);
    float lower = max(loDist - 0.1, max(-loProj, loProj - loLen));
    return min(vertical, min(upper, lower)) * scale;
}

struct Params {
    uint width;
    uint height;
    float time;
};

kernel void generateLogo(
    device uchar4* output [[buffer(0)]],
    constant Params& params [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint width = params.width;
    uint height = params.height;
    float time = params.time;

    if (gid.x >= width || gid.y >= height) return;

    float2 uv = float2(gid) / float2(width, height);
    uv.y = 1.0 - uv.y;
    float2 p = (uv - 0.5) * 2.0;

    // Wobble animation for text
    float wobbleX = sin(time * 2.0 * M_PI_F) * 0.02;
    float wobbleY = cos(time * 2.0 * M_PI_F * 1.5) * 0.015;
    float wobbleRot = sin(time * 2.0 * M_PI_F * 0.7) * 0.03;

    float c = cos(wobbleRot);
    float s = sin(wobbleRot);
    float2 pText = float2(p.x * c - p.y * s, p.x * s + p.y * c);
    pText += float2(wobbleX, wobbleY);

    // Colors
    float3 bgColor = float3(0.059, 0.059, 0.078);
    float3 purple1 = float3(0.388, 0.400, 0.945);
    float3 pink = float3(0.851, 0.275, 0.937);
    float3 cyan = float3(0.133, 0.827, 0.933);
    float3 white = float3(0.95, 0.95, 0.97);

    float3 color = bgColor;
    float bgRect = sdRoundedBox(p, float2(0.92, 0.92), 0.18);

    // Simulate physics and get box positions/rotations
    float boxSize = 0.10;
    float bounds = 0.92;
    float totalTime = time * 6.0;  // Scale time for animation

    float2 boxPositions[9];
    float boxRotations[9];
    simulatePhysics(totalTime, boxSize, bounds, boxPositions, boxRotations);

    // Draw rotated boxes
    float grid = 1e10;
    for (int i = 0; i < 9; i++) {
        // Transform point to box local space (translate then rotate)
        float2 localP = p - boxPositions[i];
        float cr = cos(-boxRotations[i]);
        float sr = sin(-boxRotations[i]);
        float2 rotatedP = float2(localP.x * cr - localP.y * sr,
                                  localP.x * sr + localP.y * cr);
        float box = sdRoundedBox(rotatedP, float2(boxSize, boxSize), 0.02);
        grid = min(grid, box);
    }

    // Gradient for boxes
    float t = (p.x + p.y + 2.0) / 4.0;
    float3 gridColor = mix(purple1, pink, t);
    gridColor = mix(gridColor, cyan, sin(t * 3.14159) * 0.3);
    float gridOpacity = 0.7;

    // Text "e/jerk"
    float textScale = 0.36;
    float e1 = letterE(pText - float2(-0.68, 0.0), textScale);
    float slash = letterSlash(pText - float2(-0.42, 0.0), textScale);
    float j = letterJ(pText - float2(-0.14, 0.0), textScale);
    float e2 = letterE(pText - float2(0.16, 0.0), textScale);
    float r = letterR(pText - float2(0.46, 0.0), textScale);
    float k = letterK(pText - float2(0.76, 0.0), textScale);
    float text = min(min(min(e1, slash), min(j, e2)), min(r, k));

    // Composite
    if (bgRect < 0.0) {
        color = bgColor;

        if (grid < 0.0) {
            color = mix(color, gridColor, gridOpacity);
        } else if (grid < 0.015) {
            float glow = 1.0 - grid / 0.015;
            color = mix(color, gridColor, glow * 0.25 * gridOpacity);
        }

        if (text < 0.0) {
            color = white;
        } else if (text < 0.012) {
            float aa = 1.0 - text / 0.012;
            color = mix(color, white, aa);
        }
    }

    float vignette = 1.0 - dot(p * 0.5, p * 0.5);
    color *= 0.85 + 0.15 * vignette;

    uint idx = gid.y * width + gid.x;
    output[idx] = uchar4(
        uchar(clamp(color.r * 255.0, 0.0, 255.0)),
        uchar(clamp(color.g * 255.0, 0.0, 255.0)),
        uchar(clamp(color.b * 255.0, 0.0, 255.0)),
        255
    );
}
