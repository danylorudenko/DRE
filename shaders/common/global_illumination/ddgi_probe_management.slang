#include "common/shaders_common.slang"
#include "common/global_illumination/ddgi_common.slang"

[[vk::binding(0, 3)]] ConstantBuffer<DDGIConstantBuffer>        ddgiCB;
[[vk::binding(1, 3)]] RWStructuredBuffer<DDGIProbeEncodedData>  ddgiProbeData;

[shader("compute")]
[numthreads(4, 4, 4)]
void primeProbesCS(uint3 DTid : SV_DispatchThreadID)
{
    float3 probesCoordinateStart = -((float3(ddgiCB.probeGridDimentions) * ddgiCB.probesWorldDistance.xyz) / 2) + ddgiCB.probeWorldOffset;
    if (all(DTid < ddgiCB.probeGridDimentions))
    {
        uint probeIndex = GetProbeIndex(ddgiCB.probeGridDimentions, DTid);

        uint seed = probeIndex;
        DDGIProbeData probeData;
        probeData.position = probesCoordinateStart + ddgiCB.probesWorldDistance.xyz * float3(DTid);
        probeData.priority = PcgHash(seed) * (1.0f / float(0xFFFFFFFFu));
        probeData.shDifferenceEMA = 0.0f;
        probeData.luminanceSH = float4(0.0, 0.0, 0.0, 0.0);

        ddgiProbeData[probeIndex] = EncodeProbeData(probeData);
    }
}

[shader("compute")]
[numthreads(4, 4, 4)]
void probeUpdateCS(uint3 DTid : SV_DispatchThreadID)
{
    const float basePriority = 1.0f;
    const float variancePriority = 0.5f;

    if (all(DTid < ddgiCB.probeGridDimentions))
    {
        uint probeIndex = GetProbeIndex(ddgiCB.probeGridDimentions, DTid);

        DDGIProbeData probeData = DecodeProbeData(ddgiProbeData[probeIndex]);
        probeData.priority += basePriority + max(probeData.shDifferenceEMA - 2.0f, 0.0f) * variancePriority;

        ddgiProbeData[probeIndex] = EncodeProbeData(probeData);
    }
}