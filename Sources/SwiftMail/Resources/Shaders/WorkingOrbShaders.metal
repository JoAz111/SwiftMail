// SPDX-License-Identifier: MIT
//
// This file implements the Working Orb Shaders part of the active SwiftMail codebase. Its public boundary is kept narrow so callers can rely on deterministic behavior and the owning subsystem retains responsibility for side effects.

#include <metal_stdlib>
using namespace metal;

struct WorkingOrbDot {
    float4 geometry;
    float4 color;
};

struct WorkingOrbUniforms {
    float4 viewport;
};

struct WorkingOrbVertexOut {
    float4 position [[position]];
    float2 localPosition;
    float radius [[flat]];
    float4 color;
};

vertex WorkingOrbVertexOut workingOrbVertex(
    uint vertexID [[vertex_id]],
    uint instanceID [[instance_id]],
    const device WorkingOrbDot *dots [[buffer(0)]],
    constant WorkingOrbUniforms &uniforms [[buffer(1)]])
{
    const float2 corners[6] = {
        float2(-1.0, -1.0),
        float2( 1.0, -1.0),
        float2(-1.0,  1.0),
        float2(-1.0,  1.0),
        float2( 1.0, -1.0),
        float2( 1.0,  1.0)
    };

    WorkingOrbDot dot = dots[instanceID];
    float radius = dot.geometry.z;
    float extent = radius + uniforms.viewport.z;
    float2 localPosition = corners[vertexID] * extent;
    float2 point = dot.geometry.xy + localPosition;
    float2 normalized = point / uniforms.viewport.xy;

    WorkingOrbVertexOut out;
    out.position = float4(
        normalized.x * 2.0 - 1.0,
        1.0 - normalized.y * 2.0,
        0.0,
        1.0
    );
    out.localPosition = localPosition;
    out.radius = radius;
    out.color = dot.color;
    return out;
}

fragment half4 workingOrbFragment(WorkingOrbVertexOut in [[stage_in]])
{
    float signedDistance = length(in.localPosition) - in.radius;
    float antialiasWidth = max(fwidth(signedDistance), 0.001);
    float coverage = 1.0 - smoothstep(-antialiasWidth, antialiasWidth, signedDistance);
    half alpha = half(in.color.a * coverage);
    half3 color = half3(in.color.rgb);
    return half4(color * alpha, alpha);
}
