#include "common/shaders_common.slang"

#include "common/global_illumination/ddgi_common.slang"
#include "common/lighting/lighting.slang"
#include "common/utils/octahedron.slang"
#include "common/vertex/dre_vertex_layout.slang"

[[vk::binding(0, 3)]] ConstantBuffer<DDGIConstantBuffer>        ddgiCB;
[[vk::binding(1, 3)]] RWStructuredBuffer<DDGIProbeSamples>      ddgiSampleBuffer;
[[vk::binding(2, 3)]] RWStructuredBuffer<DDGIProbeEncodedData>  ddgiProbeData;
[[vk::binding(3, 3)]] StructuredBuffer<uint>                    sortedProbeIndices;

struct ProbeTraceMetaData
{
    float4 luminanceSHAccum;
    float m2;
};

void AddTracedSample(inout uint rayCounter, uint probeIndex, in DDGIProbeData probeData, inout ProbeTraceMetaData metaData, float3 rayDir, float rayT, float3 hitPosition, S_INSTANCE* hitInstance, float2 hitGeometryUV, float3x3 TBN)
{
    S_MATERIAL *material = GetMaterial(hitInstance);

    ComputeMaterialTextureSampler sampler = { 0.0f };
    S_MATERIAL_PROPERTIES MaterialProperties = ReadMaterialProperties(material, hitGeometryUV, TBN, sampler);

    S_SURFACE surface = {};

    surface.diffuseSpectrum = MaterialProperties.diffuse;
    surface.roughness = MaterialProperties.roughness;
    surface.normal = MaterialProperties.normal;
    surface.metalness = MaterialProperties.metalness;
    surface.ao = 1;
    surface.wpos = hitPosition;
    surface.prevWpos = hitPosition;

    S_LIGHTING_RESULT sampleDirectRadiance = CalculateDirectLighting(surface, probeData.position.xyz, ShaderStage::Compute);
    S_LIGHTING_RESULT sampleIndirect = CalculateIndirectLighting(ddgiCB.ddgiProbeData, surface, ddgiCB.irradianceHistoryTextureID, ddgiCB.visibilityHistoryTextureID);

    DDGISample sample;
    sample.radiance = sampleDirectRadiance.finalRadiance + sampleIndirect.finalRadiance;
    sample.distance = rayT;
    sample.direction = rayDir;

    float luminance = RGB2Luminance(sample.radiance);
    float3 shL1 = luminance * rayDir;
    metaData.luminanceSHAccum += float4(luminance, shL1);
    metaData.m2 += luminance * luminance;

    uint3 probeIndex3D = GetProbe3DIndex(ddgiCB.probeGridDimentions, probeIndex);
    if (ddgiCB.debugDrawRays != 0 && all(probeIndex3D == ddgiCB.debugProbeFocus))
    {
        DrawDebugCrossAligned(hitPosition, 0.5f, sample.radiance);
    }

    uint sampleIndex = rayCounter++;
    ddgiSampleBuffer[probeIndex].samples[sampleIndex] = sample;
}

void AddBackfaceSample(inout uint rayCounter, uint probeIndex, float3 rayDir)
{
    DDGISample sample;
    sample.radiance = float3(0, 0, 0);
    sample.distance = 0.0f;
    sample.direction = rayDir;

    uint sampleIndex = rayCounter++;
    ddgiSampleBuffer[probeIndex].samples[sampleIndex] = sample;
}

void AddSkySample(inout uint rayCounter, uint probeIndex, float3 rayDir, float rayT)
{
    DDGISample sample;
    //sample.radiance = float3(135.0, 206.0, 235.0) / 255.0;
    sample.radiance = float3(0,0,0);
    sample.distance = rayT;
    sample.direction = rayDir;

    uint sampleIndex = rayCounter++;
    ddgiSampleBuffer[probeIndex].samples[sampleIndex] = sample;
}

void TraceProbeRay(inout uint rayCounter, inout bool hitValidSurface, in DDGIProbeData probeData, inout ProbeTraceMetaData metaData, uint probeIndex, float3 rayOrigin, float3 rayDir)
{
    float2 probeLocalUV = OctahedronEncode(rayDir);
    uint3 probeIndex3D = GetProbe3DIndex(ddgiCB.probeGridDimentions, probeIndex);

    // 3. trace ray from the probe location towards the chosen direction
    RayDesc ray;
    ray.Origin = rayOrigin;
    ray.Direction = rayDir;
    ray.TMin = 0.01;
    ray.TMax = 1000.0;

    RayQuery<RAY_FLAG_CULL_NON_OPAQUE | RAY_FLAG_SKIP_PROCEDURAL_PRIMITIVES> rayQuery;
    rayQuery.TraceRayInline(g_TLAS, RAY_FLAG_NONE, 0xFFFFFFFF, ray);

    rayQuery.Proceed();

    if (rayQuery.CommittedStatus() == COMMITTED_TRIANGLE_HIT)
    {
        if (rayQuery.CommittedTriangleFrontFace())
        {
            // 3.1 from the primitive index, get triangle indicies
            uint instanceID = rayQuery.CommittedInstanceID();
            S_INSTANCE* instance = GetInstance(instanceID);
            
            uint primitiveID = rayQuery.CommittedPrimitiveIndex();
            uint* indexOffset = (uint*)GetGlobalGeometry(instance->indexOffset + sizeof(uint) * primitiveID * 3);
            
            // 3.2 from triangle indicies get vertex attributes
            DREVertex* vertices = (DREVertex*)GetGlobalGeometry(instance->vertexOffset);
            DREVertex v0 = vertices[indexOffset[0]];
            DREVertex v1 = vertices[indexOffset[1]];
            DREVertex v2 = vertices[indexOffset[2]];
            
            // 3.3 calculate 3rd barycentric weight
            float3 barycentric = float3(0.0, rayQuery.CommittedTriangleBarycentrics());
            barycentric.x = 1.0 - (barycentric.y + barycentric.z);
            
            // 3.4 interpolate vertex attributes with barycentrics
            float2 hitUV = v0.uv * barycentric.x + v1.uv * barycentric.y + v2.uv * barycentric.z;
            S_MATERIAL *material = GetMaterial(instance);
            
            float3 wPos = ray.Origin + ray.Direction * rayQuery.CommittedRayT();
            
            if (ddgiCB.debugDrawRays != 0 && all(probeIndex3D == ddgiCB.debugProbeFocus))
            {
                DrawDebugLine(rayOrigin, wPos, float3(1, 1, 0));
                DrawDebugCross(wPos, 0.5f, float3(0, 1, 0));
            }
            
            float3 T = v0.tan * barycentric.x + v1.tan * barycentric.y + v2.tan * barycentric.z;
            float3 B = v0.btan * barycentric.x + v1.btan * barycentric.y + v2.btan * barycentric.z;
            float3 N = v0.norm * barycentric.x + v1.norm * barycentric.y + v2.norm * barycentric.z;
            
            float4x4 model_mat = GetWorldTransform(instance);
            float3x3 TBN = float3x3(
                normalize(mul(model_mat, float4(T, 0.0)).xyz),
                normalize(mul(model_mat, float4(B, 0.0)).xyz),
                normalize(mul(model_mat, float4(N, 0.0)).xyz)
            );

            AddTracedSample(rayCounter, probeIndex, probeData, metaData, ray.Direction, rayQuery.CommittedRayT(), wPos, instance, hitUV, TBN);
            hitValidSurface = true;
        }
        else
        {
            AddBackfaceSample(rayCounter, probeIndex, ray.Direction);
        }
    }
    else
    {
        AddSkySample(rayCounter, probeIndex, ray.Direction, ray.TMax);
        hitValidSurface = true;

        if (ddgiCB.debugDrawRays != 0 && all(probeIndex3D == ddgiCB.debugProbeFocus))
        {
            DrawDebugLine(rayOrigin, rayOrigin + rayDir * ray.TMax, float3(1, 0, 0));
        }
    }
}


[require(spvRayQueryKHR)]
[shader("compute")]
[numthreads(64, 1, 1)]
void mainCS(uint3 DTid : SV_DispatchThreadID)
{
    // trace only the most important probes, sorted index LUT has them first
    uint sortedSlot = DTid.x;
    if (sortedSlot >= ddgiCB.tracedProbeCount)
        return;

    uint probeIndex = sortedProbeIndices[sortedSlot];
    DDGIProbeData probeData = DecodeProbeData(ddgiProbeData[probeIndex]);
    probeData.priority = 0.0f; // was just updated

    ProbeTraceMetaData metaData;
    metaData.luminanceSHAccum = float4(0, 0, 0, 0);
    metaData.m2 = 0.0f;

    uint probeSeed = probeIndex + GetFrameNumber();
    uint rayCounter = 0;
    bool hitValidSurface = false;

    for (uint i = 0; i < ddgiCB.rayCountPerProbe; i++)
    {
        float alpha = PcgHash(probeSeed) * (1.0/float(0xFFFFFFFFu)) * PI;
        float theta = PcgHash(probeSeed) * (1.0/float(0xFFFFFFFFu)) * PI * 2.0;

        float3 rayOrigin = probeData.position.xyz;
        float3 rayDir = PolarToCartesian(alpha, theta);

        TraceProbeRay(rayCounter, hitValidSurface, probeData, metaData, probeIndex, rayOrigin, rayDir);
    }

    // finalize metadata
    float n = float(rayCounter);
    metaData.luminanceSHAccum /= n;
    metaData.m2 /= n;

    float shL0Variance = metaData.m2 - metaData.luminanceSHAccum.x * metaData.luminanceSHAccum.x; // var = m2 - mean^2
    float shL1Variance = metaData.m2 - dot(metaData.luminanceSHAccum.yzw, metaData.luminanceSHAccum.yzw);

    float rayVariance = shL0Variance + shL1Variance; // how different are the rays from each other
    float varianceOfAverage = rayVariance / n; // if I redo the trace again with n samples, how different the average would be. (as you add more samples - the averages converge better -> bigger n - less variance of averages)

    float difference = distance(metaData.luminanceSHAccum, probeData.luminanceSH);
    float relativeDifference = (difference.x * difference.x) / max(varianceOfAverage, 1e-6);
    relativeDifference = min(relativeDifference, 1000.0f); // because we pack to f16 later

    probeData.luminanceSH = metaData.luminanceSHAccum;
    probeData.shDifferenceEMA = lerp(probeData.shDifferenceEMA, relativeDifference, 0.25); // soften up the variance

    if (hitValidSurface)
    {
        //probeData.isActive = true;
        //probeData.framesSinceUpdate = 0;
    }

    ddgiProbeData[probeIndex] = EncodeProbeData(probeData);
    ddgiSampleBuffer[probeIndex].sampleCount = rayCounter;
}