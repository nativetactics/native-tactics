#include <metal_stdlib>
using namespace metal;
vertex float4 triangle(uint id [[vertex_id]]) {
    constexpr float2 corners[] = { {-1,-1}, {3,-1}, {-1,3} };
    return float4(corners[id], 0, 1);
}
fragment float4 scene(constant float& opacity [[buffer(0)]]) {
    return float4(0.25f, 0.5f, 0.75f, opacity);
}
