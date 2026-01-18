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

// Noise function for smoke effect
float noise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);

    float a = hash2(i);
    float b = hash2(i + float2(1.0, 0.0));
    float c = hash2(i + float2(0.0, 1.0));
    float d = hash2(i + float2(1.0, 1.0));

    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// Fractional Brownian Motion for smoke
float fbm(float2 p) {
    float value = 0.0;
    float amplitude = 0.5;
    for (int i = 0; i < 4; i++) {
        value += amplitude * noise(p);
        p *= 2.0;
        amplitude *= 0.5;
    }
    return value;
}

// Distance from point to line segment
float sdSegment(float2 p, float2 a, float2 b) {
    float2 pa = p - a;
    float2 ba = b - a;
    float h = clamp(dot(pa, ba) / dot(ba, ba), 0.0, 1.0);
    return length(pa - ba * h);
}

// 3D laser system - rotates in 3D and calculates floor intersection
// Returns the 2D screen position where the laser hits the floor
// floorY: the Y position of the floor in screen space
// horizonY: back edge of trapezoid, frontY: front edge of trapezoid
float2 calculateLaserFloorHit(float3 origin3D, float3 dir3D, float floorY, float horizonY, float frontY) {
    // Ray-plane intersection: find t where origin + t*dir hits y = floorY
    if (abs(dir3D.y) < 0.001) return float2(0.0, floorY);

    float t = (floorY - origin3D.y) / dir3D.y;
    if (t < 0.0) return float2(0.0, floorY);

    // 3D intersection point
    float3 hit3D = origin3D + dir3D * t;

    // The hit point x coordinate directly maps to screen x
    // Clamp to stay within reasonable trapezoid bounds
    float hitX = hit3D.x;

    // Calculate the trapezoid width at the hit Y position
    // At frontY (bottom): full width, at horizonY (back): narrow width
    float depth = (floorY - frontY) / (horizonY - frontY);
    depth = clamp(depth, 0.0, 1.0);
    float trapezoidWidth = mix(0.8, 0.2, depth);  // Keep within visible grid area

    // Clamp X to trapezoid bounds
    hitX = clamp(hitX, -trapezoidWidth, trapezoidWidth);

    // Return hit point - Y stays at floor level for proper alignment
    return float2(hitX, floorY);
}

// Render a 3D laser beam from origin to floor hit point
float3 renderLaser3D(float2 p, float2 origin2D, float2 floorHit2D, float3 laserColor, float time, float phaseOffset) {
    // Distance to the beam line
    float dist = sdSegment(p, origin2D, floorHit2D);

    // Core beam (very thin and bright)
    float coreWidth = 0.005;
    float core = smoothstep(coreWidth, 0.0, dist);

    // Inner glow
    float glowWidth = 0.03;
    float glow = smoothstep(glowWidth, 0.0, dist) * 0.6;

    // Outer glow (wider, softer)
    float outerGlow = smoothstep(0.08, 0.0, dist) * 0.2;

    // Combine
    float intensity = core + glow + outerGlow;

    // Add some flicker/pulse
    intensity *= 0.85 + 0.15 * sin(time * 15.0 + phaseOffset);

    return laserColor * intensity;
}

// Calculate 3D laser direction from rotation angles
float3 getLaserDirection(float angleX, float angleZ) {
    // angleX: rotation around X axis (pitch - tilts beam forward/back)
    // angleZ: rotation around Z axis (yaw - sweeps beam left/right)
    // Base direction is pointing down (-Y)

    float3 dir = float3(0.0, -1.0, 0.0);

    // Rotate around Z axis (yaw - left/right sweep)
    float cz = cos(angleZ);
    float sz = sin(angleZ);
    dir = float3(dir.x * cz - dir.y * sz, dir.x * sz + dir.y * cz, dir.z);

    // Rotate around X axis (pitch - forward/back tilt)
    float cx = cos(angleX);
    float sx = sin(angleX);
    dir = float3(dir.x, dir.y * cx - dir.z * sx, dir.y * sx + dir.z * cx);

    return normalize(dir);
}

// Render 3D ground plane as trapezoid with perspective
// Returns color contribution for ground
float3 renderGroundPlane3D(float2 p, float horizonY, float frontY, float time,
                           float2 leftOrigin, float2 rightOrigin,
                           float leftAngles[3], float rightAngles[3]) {
    // Ground exists between front (bottom, most negative y) and horizon (higher y)
    if (p.y < frontY || p.y > horizonY) return float3(0.0);

    // Calculate depth: 0 at front (bottom), 1 at horizon (back)
    float depth = (p.y - frontY) / (horizonY - frontY);

    // Perspective: x range shrinks as we go back (trapezoid effect)
    // At front (depth=0): full width (full image width)
    // At horizon (depth=1): narrow width (converges to center)
    float frontWidth = 2.0;   // Full width at front (extends to edges)
    float backWidth = 0.25;   // Narrow at back
    float perspectiveWidth = mix(frontWidth, backWidth, depth);
    float xInPlane = p.x / perspectiveWidth;

    // Check if within the trapezoid bounds
    if (abs(xInPlane) > 1.0) return float3(0.0);

    // Ground base color - neon-style floor with depth gradient
    float3 groundColor = float3(0.15, 0.08, 0.25) * (1.0 - depth * 0.5);  // Brighter at front

    // Perspective grid - lines converge at horizon
    float gridSpacingX = 0.2;

    // X grid lines (vertical lines on floor, converge with perspective)
    float gridX = abs(fract(xInPlane / gridSpacingX + 0.5) - 0.5);
    float lineWidth = 0.03 + depth * 0.02;  // Lines get thinner with depth
    float gridLineX = 1.0 - smoothstep(0.0, lineWidth, gridX);

    // Z grid lines (horizontal lines on floor, get closer together with depth)
    // Use exponential spacing for more realistic perspective
    float zCoord = pow(depth, 0.7) * 8.0;
    float gridZ = abs(fract(zCoord + 0.5) - 0.5);
    float gridLineZ = 1.0 - smoothstep(0.0, 0.08, gridZ);

    // Combine grid lines with glow
    float gridIntensity = max(gridLineX, gridLineZ);
    float3 gridColor = float3(0.6, 0.3, 1.0);  // Bright purple/magenta grid lines

    // Add glow around grid lines
    float glowX = smoothstep(0.2, 0.0, gridX) * 0.5;
    float glowZ = smoothstep(0.25, 0.0, gridZ) * 0.5;
    float glow = max(glowX, glowZ);

    groundColor = mix(groundColor, gridColor, gridIntensity);
    groundColor += gridColor * glow * (1.0 - depth * 0.3);

    // Laser impact effects are now rendered separately after the lasers
    // (removed old impact code that was misaligned with 3D laser system)

    // Fade with depth (distant parts darker)
    groundColor *= (1.0 - depth * 0.4);

    // Soft edge at the sides of trapezoid
    float edgeFade = smoothstep(1.0, 0.8, abs(xInPlane));
    groundColor *= edgeFade;

    // Soft edge at horizon
    float horizonFade = smoothstep(1.0, 0.85, depth);
    groundColor *= horizonFade;

    return groundColor;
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
    float floorY = -0.75;  // Boxes land ~10% from bottom (floor at -0.92, so -0.75 is near bottom)

    // Initialize boxes - start clustered where text is (upper third)
    BoxState boxes[9];
    for (int i = 0; i < 9; i++) {
        // Start in a 3x3 grid centered at text position (upper third)
        int gx = i % 3 - 1;
        int gy = i / 3;
        boxes[i].pos = float2(gx * 0.2, 0.45 + gy * 0.2);  // Start in upper third where text is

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

    // 3D viewing angle - subtle parallax effect
    float viewSway = sin(time * 2.0 * M_PI_F * 0.2) * 0.015;

    // Simple parallax - text in front, boxes behind
    float2 pText3D = p + float2(viewSway * 0.5, 0.0);
    float2 pBox3D = p + float2(viewSway * -0.5, 0.0);

    // Wobble animation for text (on top of parallax)
    float wobbleX = sin(time * 2.0 * M_PI_F) * 0.02;
    float wobbleY = cos(time * 2.0 * M_PI_F * 1.5) * 0.015;
    float wobbleRot = sin(time * 2.0 * M_PI_F * 0.7) * 0.03;

    float c = cos(wobbleRot);
    float s = sin(wobbleRot);
    float2 pTextFinal = float2(pText3D.x * c - pText3D.y * s, pText3D.x * s + pText3D.y * c);
    pTextFinal += float2(wobbleX, wobbleY);

    // Colors
    float3 bgColor = float3(0.059, 0.059, 0.078);
    float3 purple1 = float3(0.388, 0.400, 0.945);
    float3 pink = float3(0.851, 0.275, 0.937);
    float3 cyan = float3(0.133, 0.827, 0.933);
    float3 white = float3(0.95, 0.95, 0.97);

    float3 color = bgColor;

    // Add ambient glow to upper corners - visible content at edges
    float cornerGlowLeft = smoothstep(1.5, 0.0, length(p - float2(-1.0, 1.0))) * 0.2;
    float cornerGlowRight = smoothstep(1.5, 0.0, length(p - float2(1.0, 1.0))) * 0.2;
    float cornerGlowBL = smoothstep(1.5, 0.0, length(p - float2(-1.0, -1.0))) * 0.1;
    float cornerGlowBR = smoothstep(1.5, 0.0, length(p - float2(1.0, -1.0))) * 0.1;
    float3 ambientGlow = float3(0.2, 0.1, 0.3);  // Subtle purple ambient
    color += ambientGlow * (cornerGlowLeft + cornerGlowRight + cornerGlowBL + cornerGlowBR);

    // Ground plane parameters - trapezoid at bottom extending back to horizon
    // Extended to full image bounds
    float frontY = -1.0;     // Front edge (full bottom of image)
    float horizonY = -0.65;  // Horizon line where boxes land

    // Laser setup - extended to full image corners
    float2 leftOrigin = float2(-0.95, 0.95);   // Top-left corner
    float2 rightOrigin = float2(0.95, 0.95);   // Top-right corner

    // Rotating beam angles for left corner
    float baseAngleLeft = 0.4;
    float leftAngles[3];
    leftAngles[0] = baseAngleLeft + sin(time * 2.0 * M_PI_F * 0.3) * 0.3;
    leftAngles[1] = baseAngleLeft + sin(time * 2.0 * M_PI_F * 0.4 + 2.1) * 0.35;
    leftAngles[2] = baseAngleLeft + sin(time * 2.0 * M_PI_F * 0.5 + 4.2) * 0.25;

    // Rotating beam angles for right corner
    float baseAngleRight = -0.4;
    float rightAngles[3];
    rightAngles[0] = baseAngleRight + sin(time * 2.0 * M_PI_F * 0.35 + 1.0) * 0.3;
    rightAngles[1] = baseAngleRight + sin(time * 2.0 * M_PI_F * 0.45 + 3.1) * 0.35;
    rightAngles[2] = baseAngleRight + sin(time * 2.0 * M_PI_F * 0.55 + 5.2) * 0.25;

    // Simulate physics and get box positions/rotations
    float boxSize = 0.12;  // Slightly larger boxes
    float bounds = 0.92;
    float totalTime = time * 6.0;

    float2 boxPositions[9];
    float boxRotations[9];
    simulatePhysics(totalTime, boxSize, bounds, boxPositions, boxRotations);

    // Composite scene (full image, no rounded corners)
    {
        // 1. RENDER GROUND PLANE (back layer) - trapezoid with perspective
        float3 groundContrib = renderGroundPlane3D(p, horizonY, frontY, time,
                                                    leftOrigin, rightOrigin, leftAngles, rightAngles);
        color += groundContrib;

        // 2. LASER BEAMS - True 3D rotation with independent floor intersections
        float3 redLaser = float3(1.0, 0.1, 0.1);
        float3 greenLaser = float3(0.1, 1.0, 0.1);
        float3 blueLaser = float3(0.1, 0.3, 1.0);

        // 3D floor Y position for ray-plane intersection (within trapezoid)
        float laserFloorY3D = mix(frontY, horizonY, 0.4);  // Hit point within visible floor

        // 3D positions of laser sources (x, y, z) - z is depth
        float3 leftOrigin3D = float3(-0.95, 0.95, 0.0);   // Left corner, at screen plane
        float3 rightOrigin3D = float3(0.95, 0.95, 0.0);   // Right corner, at screen plane

        // Each laser rotates independently in 3D
        // Left corner lasers - 3 beams with different rotation patterns
        // Yaw points inward (positive for left side), pitch tilts forward/back
        float3 leftDir1 = getLaserDirection(
            sin(time * 2.0 * M_PI_F * 0.2) * 0.2,           // Pitch (small forward/back tilt)
            0.35 + sin(time * 2.0 * M_PI_F * 0.3) * 0.15   // Yaw (sweep toward center)
        );
        float3 leftDir2 = getLaserDirection(
            sin(time * 2.0 * M_PI_F * 0.25 + 1.5) * 0.15,
            0.25 + sin(time * 2.0 * M_PI_F * 0.35 + 2.0) * 0.2
        );
        float3 leftDir3 = getLaserDirection(
            sin(time * 2.0 * M_PI_F * 0.3 + 3.0) * 0.18,
            0.45 + sin(time * 2.0 * M_PI_F * 0.4 + 4.0) * 0.12
        );

        // Right corner lasers - 3 beams with different rotation patterns
        // Yaw points inward (negative for right side)
        float3 rightDir1 = getLaserDirection(
            sin(time * 2.0 * M_PI_F * 0.22 + 0.5) * 0.2,
            -0.35 + sin(time * 2.0 * M_PI_F * 0.28 + 1.0) * 0.15
        );
        float3 rightDir2 = getLaserDirection(
            sin(time * 2.0 * M_PI_F * 0.27 + 2.5) * 0.15,
            -0.25 + sin(time * 2.0 * M_PI_F * 0.33 + 3.5) * 0.2
        );
        float3 rightDir3 = getLaserDirection(
            sin(time * 2.0 * M_PI_F * 0.32 + 4.5) * 0.18,
            -0.45 + sin(time * 2.0 * M_PI_F * 0.38 + 5.5) * 0.12
        );

        // Calculate where each laser hits the floor (independent intersections)
        // Pass floor bounds to constrain hits within trapezoid
        float2 leftHit1 = calculateLaserFloorHit(leftOrigin3D, leftDir1, laserFloorY3D, horizonY, frontY);
        float2 leftHit2 = calculateLaserFloorHit(leftOrigin3D, leftDir2, laserFloorY3D, horizonY, frontY);
        float2 leftHit3 = calculateLaserFloorHit(leftOrigin3D, leftDir3, laserFloorY3D, horizonY, frontY);

        float2 rightHit1 = calculateLaserFloorHit(rightOrigin3D, rightDir1, laserFloorY3D, horizonY, frontY);
        float2 rightHit2 = calculateLaserFloorHit(rightOrigin3D, rightDir2, laserFloorY3D, horizonY, frontY);
        float2 rightHit3 = calculateLaserFloorHit(rightOrigin3D, rightDir3, laserFloorY3D, horizonY, frontY);

        // Render all 6 lasers independently
        color += renderLaser3D(p, leftOrigin, leftHit1, redLaser, time, 0.0);
        color += renderLaser3D(p, leftOrigin, leftHit2, greenLaser, time, 1.0);
        color += renderLaser3D(p, leftOrigin, leftHit3, blueLaser, time, 2.0);

        color += renderLaser3D(p, rightOrigin, rightHit1, redLaser, time, 0.5);
        color += renderLaser3D(p, rightOrigin, rightHit2, greenLaser, time, 1.5);
        color += renderLaser3D(p, rightOrigin, rightHit3, blueLaser, time, 2.5);

        // Add bright glow at laser origin points (upper corners)
        float originGlowRadius = 0.25;
        float originGlowIntensity = 0.4;
        float leftOriginGlow = smoothstep(originGlowRadius, 0.0, length(p - leftOrigin)) * originGlowIntensity;
        float rightOriginGlow = smoothstep(originGlowRadius, 0.0, length(p - rightOrigin)) * originGlowIntensity;

        // Mix all laser colors at their origins
        float3 leftMixColor = (redLaser + greenLaser + blueLaser) / 3.0;
        float3 rightMixColor = (redLaser + greenLaser + blueLaser) / 3.0;
        color += leftMixColor * leftOriginGlow * (1.0 + 0.2 * sin(time * 10.0));
        color += rightMixColor * rightOriginGlow * (1.0 + 0.2 * sin(time * 10.0 + 1.5));

        // Add impact glow at each laser hit point
        float glowRadius = 0.08;
        float glowIntensity = 0.6;

        float leftGlow1 = smoothstep(glowRadius, 0.0, length(p - leftHit1)) * glowIntensity;
        float leftGlow2 = smoothstep(glowRadius, 0.0, length(p - leftHit2)) * glowIntensity;
        float leftGlow3 = smoothstep(glowRadius, 0.0, length(p - leftHit3)) * glowIntensity;

        float rightGlow1 = smoothstep(glowRadius, 0.0, length(p - rightHit1)) * glowIntensity;
        float rightGlow2 = smoothstep(glowRadius, 0.0, length(p - rightHit2)) * glowIntensity;
        float rightGlow3 = smoothstep(glowRadius, 0.0, length(p - rightHit3)) * glowIntensity;

        color += redLaser * leftGlow1 + greenLaser * leftGlow2 + blueLaser * leftGlow3;
        color += redLaser * rightGlow1 + greenLaser * rightGlow2 + blueLaser * rightGlow3;

        // 3. RENDER BOXES (in front of lasers)
        float grid = 1e10;
        float gridBlur = 0.0;
        float blurRadius = 0.04;

        // Sample multiple offsets for blur effect
        float2 blurOffsets[8] = {
            float2(1.0, 0.0), float2(-1.0, 0.0),
            float2(0.0, 1.0), float2(0.0, -1.0),
            float2(0.707, 0.707), float2(-0.707, 0.707),
            float2(0.707, -0.707), float2(-0.707, -0.707)
        };

        for (int i = 0; i < 9; i++) {
            float cr = cos(-boxRotations[i]);
            float sr = sin(-boxRotations[i]);

            // Main box distance
            float2 localP = pBox3D - boxPositions[i];
            float2 rotatedP = float2(localP.x * cr - localP.y * sr,
                                      localP.x * sr + localP.y * cr);
            float box = sdRoundedBox(rotatedP, float2(boxSize, boxSize), 0.02);
            grid = min(grid, box);

            // Accumulate blur samples around the box
            for (int s = 0; s < 8; s++) {
                float2 offset = blurOffsets[s] * blurRadius;
                float2 blurP = pBox3D - boxPositions[i] + offset;
                float2 rotatedBlur = float2(blurP.x * cr - blurP.y * sr,
                                            blurP.x * sr + blurP.y * cr);
                float blurDist = sdRoundedBox(rotatedBlur, float2(boxSize, boxSize), 0.02);
                gridBlur += smoothstep(0.03, -0.02, blurDist) / 8.0;
            }
        }

        // Gradient for boxes
        float boxT = (pBox3D.x + pBox3D.y + 2.0) / 4.0;
        float3 boxColor = mix(purple1, pink, boxT);
        boxColor = mix(boxColor, cyan, sin(boxT * 3.14159) * 0.3);

        // Apply blur effect - soft glow around boxes (50% more opaque)
        if (gridBlur > 0.01) {
            float blurIntensity = gridBlur * 0.75;  // Increased from 0.5
            color = mix(color, boxColor * 0.8, blurIntensity);
        }

        // Core box with increased opacity (50% more opaque)
        if (grid < 0.0) {
            float coreIntensity = smoothstep(0.0, -0.03, grid);
            color = mix(color, boxColor, coreIntensity * 0.95);  // Increased from 0.8 (now ~0.95)
            // Highlight edge
            float edge = smoothstep(-0.02, 0.0, grid);
            color = mix(color, boxColor * 1.3, edge * 0.3);
        } else if (grid < 0.02) {
            float glow = 1.0 - grid / 0.02;
            color = mix(color, boxColor, glow * 0.45);  // Increased from 0.3
        }

        // 4. RENDER TEXT
        float textScale = 0.36;
        float2 textOffset = float2(0.0, 0.45);  // Move text to upper third
        float e1 = letterE(pTextFinal - float2(-0.68, 0.0) - textOffset, textScale);
        float slash = letterSlash(pTextFinal - float2(-0.42, 0.0) - textOffset, textScale);
        float j = letterJ(pTextFinal - float2(-0.14, 0.0) - textOffset, textScale);
        float e2 = letterE(pTextFinal - float2(0.16, 0.0) - textOffset, textScale);
        float r = letterR(pTextFinal - float2(0.46, 0.0) - textOffset, textScale);
        float k = letterK(pTextFinal - float2(0.76, 0.0) - textOffset, textScale);
        float text = min(min(min(e1, slash), min(j, e2)), min(r, k));

        // Text shadow for 3D depth
        float2 textShadowOffset = float2(0.015, -0.015);
        float e1s = letterE(pTextFinal - float2(-0.68, 0.0) - textOffset - textShadowOffset, textScale);
        float slashs = letterSlash(pTextFinal - float2(-0.42, 0.0) - textOffset - textShadowOffset, textScale);
        float js = letterJ(pTextFinal - float2(-0.14, 0.0) - textOffset - textShadowOffset, textScale);
        float e2s = letterE(pTextFinal - float2(0.16, 0.0) - textOffset - textShadowOffset, textScale);
        float rs = letterR(pTextFinal - float2(0.46, 0.0) - textOffset - textShadowOffset, textScale);
        float ks = letterK(pTextFinal - float2(0.76, 0.0) - textOffset - textShadowOffset, textScale);
        float textShadow = min(min(min(e1s, slashs), min(js, e2s)), min(rs, ks));

        // Draw text shadow
        if (textShadow < 0.0 && text >= 0.0) {
            color = mix(color, float3(0.0), 0.4);
        }

        // Draw text with highlight edge
        if (text < 0.0) {
            color = white;
            float edgeHighlight = smoothstep(-0.02, -0.005, text);
            color = mix(color, float3(1.0), edgeHighlight * 0.2);
        } else if (text < 0.012) {
            float aa = 1.0 - text / 0.012;
            color = mix(color, white, aa);
        }

        // 5. BILLOWING SMOKE (atmospheric overlay - rendered last)
        float2 smokeUV = p;
        smokeUV.y -= time * 0.3;
        smokeUV.x += sin(time * 1.5 + p.y * 6.0) * 0.05;
        float smokeBase = fbm(smokeUV * 3.0);
        smokeBase = smoothstep(0.3, 0.7, smokeBase);
        float smokeDensity = smokeBase;
        float3 smokeColor = float3(0.4, 0.4, 0.4);
        color = mix(color, smokeColor, smokeDensity * 0.25);

    }

    // No vignette - full edge-to-edge rendering

    uint idx = gid.y * width + gid.x;
    output[idx] = uchar4(
        uchar(clamp(color.r * 255.0, 0.0, 255.0)),
        uchar(clamp(color.g * 255.0, 0.0, 255.0)),
        uchar(clamp(color.b * 255.0, 0.0, 255.0)),
        255
    );
}
