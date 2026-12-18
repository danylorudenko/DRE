#include "common/shaders_common.slang"
#include "common/global_illumination/ddgi_common.slang"
#include "common/vertex/dre_vertex_layout.slang"

[[vk::binding(0, 3)]] RWStructuredBuffer<DrawIndexedIndirectCommand>    indirectArgBuffer;
[[vk::binding(1, 3)]] StructuredBuffer<DDGIProbeEncodedData>            probeData;
[[vk::binding(2, 3)]] ConstantBuffer<DDGIConstantBuffer>                ddgiCB;
[[vk::binding(3, 3)]] StructuredBuffer<uint>                            sortedProbeIndices;

float4 RemapDisplayValue(float4 value, float lowBound, float highBound)
{
    float distance = highBound - lowBound;
    return (value - lowBound) / distance;
}

[numthreads(4, 4, 4)]
void indirectArgsFillCS(uint3 DTid : SV_DispatchThreadID)
{
    if (all(DTid == uint3(0, 0, 0)))
    {
        indirectArgBuffer[0].indexCount = ddgiCB.probeGeometryIndexCount;
        // everything else is zeroed from CPU
    }

    if (all(DTid < ddgiCB.probeGridDimentions))
    {
        uint probeIndex = GetProbeIndex(ddgiCB.probeGridDimentions, DTid);
        InterlockedAdd(indirectArgBuffer[0].instanceCount, 1u);
    }
}


struct PSInput
{
    float4 ndc_pos : SV_POSITION;
    float3 wpos : WORLDPOSITION;
    float3 norm : NORMAL;
    float2 uv : TEXCOORD0;
    nointerpolation uint probeIndex : TEXCOORD1;
    nointerpolation uint isUpdated : TEXCOORD2;
};

// instances are drawn in sorted LUT order: instanceID is the sorted slot, first tracedProbeCount slots are updated this frame
[shader("vertex")]
PSInput drawVS(DREVertex input, uint instanceID : SV_InstanceID)
{
    PSInput output;
    output.wpos = input.pos * ddgiCB.probeDebugScale;

    uint probeIndex = sortedProbeIndices[instanceID];
    DDGIProbeData probeData = DecodeProbeData(probeData[probeIndex]);
    output.wpos += probeData.position.xyz;

    float4 ndc_pos = mul(GetCameraViewProjM(), float4(output.wpos, 1.0));
    ndc_pos.xy += (GetJitter() * ndc_pos.w); // perspective-correct jitter

    output.ndc_pos = ndc_pos;

    output.norm = input.norm;
    output.uv = input.uv;
    output.probeIndex = probeIndex;
    output.isUpdated = instanceID < ddgiCB.tracedProbeCount ? 1u : 0u;

    return output;
}

// generate static array of random colors here
static const float3 debugColors[8] =
{
    float3(1.0, 0.0, 0.0),
    float3(0.0, 1.0, 0.0),
    float3(0.0, 0.0, 1.0),
    float3(1.0, 1.0, 0.0),
    float3(1.0, 0.0, 1.0),
    float3(0.0, 1.0, 1.0),
    float3(1.0, 0.5, 0.0),
    float3(0.5, 0.0, 1.0)
};

[shader("pixel")]
float4 drawPS(PSInput input) : SV_Target0
{
    float3 probeColor = debugColors[input.probeIndex % 8];

    if (ddgiCB.visualizationMode == DDGI_VISUALIZATION_MODE_COLOR)
    {
        float3 radiance = SampleProbeRadiance(
            input.probeIndex,
            normalize(input.norm),
            GetGlobalTextureObject(ddgiCB.irradianceAtlasTextureID),
            GetSamplerLinear(),
            ddgiCB.probeIrradianceResolution,
            ddgiCB.probeGridDimentions);

        return float4(radiance * GetGlobalExposureCompensation(), 1.0);
    }
    else if (ddgiCB.visualizationMode == DDGI_VISUALIZATION_MODE_UV)
    {
        return float4(input.uv, 0.0, 1.0);
    }
    else if (ddgiCB.visualizationMode == DDGI_VISUALIZATION_MODE_NORMAL)
    {
        return float4(input.norm * 0.5 + 0.5, 1.0);
    }
    else if (ddgiCB.visualizationMode == DDGI_VISUALIZETION_MODE_DISTANCE_MEAN)
    {
        float2 moments = SampleProbeVisibility(
            input.probeIndex,
            normalize(input.norm),
            GetGlobalTextureObject(ddgiCB.visibilityAtlasTextureID),
            GetSamplerLinear(),
            ddgiCB.probeVisibilityResolution,
            ddgiCB.probeGridDimentions);

        return float4(moments.xxx / GetVisibilityDistanceClamp(ddgiCB), 1.0f);
    }
    else if (ddgiCB.visualizationMode == DDGI_VISUALIZATION_MODE_UPDATE_STATUS)
    {
        return input.isUpdated != 0 ? float4(0.0, 1.0, 0.0, 1.0) : float4(1.0, 0.0, 0.0, 1.0);
    }
    
    return float4(1,1,1, 1.0);
}