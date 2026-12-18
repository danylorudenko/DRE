#ifndef _DDGI_COMMON_H_
#define _DDGI_COMMON_H_

#include "common/shaders_defines.slang"

#ifndef __cplusplus
#include "common/utils/octahedron.slang"
#endif // __cplusplus

#define DDGI_MAX_SAMPLES_PER_PROBE 64

#define DDGI_IRRADIANCE_PROBE_RESOLUTION 6
#define DDGI_VISIBILITY_PROBE_RESOLUTION 16

#define DDGI_VISUALIZATION_MODE_COLOR 0
#define DDGI_VISUALIZATION_MODE_NORMAL 1
#define DDGI_VISUALIZATION_MODE_UV 2
#define DDGI_VISUALIZETION_MODE_DISTANCE_MEAN 3
#define DDGI_VISUALIZATION_MODE_UPDATE_STATUS 4

#define DDGI_RAY_DISTRIBUTION_STABLE 0
#define DDGI_RAY_DISTRIBUTION_RANDOM 1

#define DDGI_RADIX_SORT_BITS_PER_PASS 4
#define DDGI_RADIX_SORT_BUCKET_COUNT (1 << DDGI_RADIX_SORT_BITS_PER_PASS)


struct DDGIProbeEncodedData
{
    float3  position;
    uint    data0; // priority and shDifferenceEMA short
    float4  luminanceSH; // r - first band, gba - second band
};

struct DDGIProbeData
{
    float3  position;
    float   priority;
    float   shDifferenceEMA;
    float4  luminanceSH; // r - first band, gba - second band
};

struct DDGIConstantBuffer
{
    uint3 probeGridDimentions;
    float probeDebugScale;

    DDGIProbeEncodedData* ddgiProbeData;
    uint totalProbeCount;
    uint tracedProbeCount; // first N probes of the sorted index LUT are updated this frame

    float4 probesWorldDistance; // w - max from x,y,z

    float3 probeWorldOffset;
    uint rayCountPerProbe;

    int probeGeometryVertexCount;
    int probeGeometryIndexCount;
    uint probeIrradianceResolution; // hight and width of 1 probe in irradiance atlas
    uint probeVisibilityResolution; // hight and width of 1 probe in visibility atlas

    uint irradianceAtlasTextureID;
    uint irradianceHistoryTextureID;
    uint visibilityAtlasTextureID;
    uint visibilityHistoryTextureID;

    float updateRate;
    uint rayDistributionMode; // DDGI_RAY_DISTRIBUTION_*
    uint visualizationMode;
    uint drawSelectedCage;

    uint3 debugProbeFocus;
    uint debugDrawRays;

    uint debugHighlightProbeTile;
    uint pad0;
    uint pad1;
    uint pad2;

};

struct DDGISample
{
    float3 radiance;
    float distance;
    float3 direction;
};

struct DDGIProbeSamples
{
    uint sampleCount;
    DDGISample samples[DDGI_MAX_SAMPLES_PER_PROBE];
};

struct BucketCounts
{
    uint buckets[DDGI_RADIX_SORT_BUCKET_COUNT];
};

struct PrefixSums
{
    uint sums[DDGI_RADIX_SORT_BUCKET_COUNT];
};


#ifndef __cplusplus

DDGIProbeEncodedData EncodeProbeData(DDGIProbeData probeData)
{
    DDGIProbeEncodedData encoded;
    encoded.position = probeData.position;
    // low 16 bits - priority, high 16 bits - shDifferenceEMA, both half floats
    encoded.data0 = f32tof16(probeData.priority) | (f32tof16(probeData.shDifferenceEMA) << 16);
    encoded.luminanceSH = probeData.luminanceSH;
    return encoded;
}

DDGIProbeData DecodeProbeData(DDGIProbeEncodedData encoded)
{
    DDGIProbeData probeData;
    probeData.position = encoded.position;
    probeData.priority = f16tof32(encoded.data0 & 0xFFFF);
    probeData.shDifferenceEMA = f16tof32(encoded.data0 >> 16);
    probeData.luminanceSH = encoded.luminanceSH;
    return probeData;
}


uint GetProbeIndex(uint3 probeGridDimentions, uint3 DTid)
{
    uint sliceStart = probeGridDimentions.x * probeGridDimentions.y * DTid.z;
    uint columnStart = sliceStart + probeGridDimentions.x * DTid.y;
    uint probeIndex = columnStart + DTid.x;
    return probeIndex;
}

uint3 GetProbe3DIndex(uint3 probeGridDimentions, uint globalProbeIndex)
{
    uint slice = globalProbeIndex / (probeGridDimentions.x * probeGridDimentions.y);
    uint offsetInSlice = globalProbeIndex % (probeGridDimentions.x * probeGridDimentions.y);
    uint offsetInRow = offsetInSlice % probeGridDimentions.x;
    uint offsetInColumn = offsetInSlice / probeGridDimentions.x;

    return uint3(offsetInRow, offsetInColumn, slice);
}

uint2 GetProbeAtlasProbeStart(uint probeIndex, uint2 probeResolution, uint3 probeGridDimentions)
{
    uint3 gridPos = GetProbe3DIndex(probeGridDimentions, probeIndex);

    uint2 topLeft = gridPos.xy * probeResolution;
    topLeft.x += gridPos.z * probeGridDimentions.x * probeResolution.x;
    return topLeft;
}

// includes border pixels, returns full rect
uint4 GetDDGIProbeRect(uint probeIndex, uint2 probeResolution, uint3 probeGridDimentions)
{
    uint2 probeStart = GetProbeAtlasProbeStart(probeIndex, probeResolution, probeGridDimentions);
    uint2 probeEnd = probeStart + probeResolution;
    return uint4(probeStart, probeEnd);
}

uint3 GetProbe3DIndexFromPixel(uint2 atlasPixel, uint2 probeResolution, uint3 probeGridDimentions)
{
    uint sliceWidth = probeGridDimentions.x * probeResolution.x;
    uint slice = atlasPixel.x / sliceWidth;

    uint2 inSlicePixel = uint2(atlasPixel.x - (slice * sliceWidth), atlasPixel.y);
    uint2 inSliceProbe = inSlicePixel / probeResolution;
    
    return uint3(inSliceProbe, slice);
}

uint GetProbeIndexFromPixel(uint2 atlasPixel, uint2 probeResolution, uint3 probeGridDimentions)
{
    uint3 probe3DIndex = GetProbe3DIndexFromPixel(atlasPixel, probeResolution, probeGridDimentions);
    return GetProbeIndex(probeGridDimentions, probe3DIndex);
}

uint2 GetProbeAtlasResolution(uint2 probeResolution, uint3 probeGridDimentions)
{
    return probeResolution * uint2(probeGridDimentions.x, probeGridDimentions.y) * uint2(probeGridDimentions.z, 1);
}

// does not include border pixels, returns only inner rect
float4 GetProbeAtlasUVRect(uint probeIndex, uint2 probeResolution, uint3 probeGridDimentions)
{
    uint4 probeRect = GetDDGIProbeRect(probeIndex, probeResolution, probeGridDimentions);
    uint2 atlasSize = GetProbeAtlasResolution(probeResolution, probeGridDimentions);

    float4 probeRectF = (float4)probeRect + float4(1.0, 1.0, -1.0, -1.0); // we delibarately specify UV corners to be on the edge of innder pixels, because we want the whole sampling space to be mapped to the sphere
    float2 uvStart = probeRectF.xy / (float2)atlasSize;
    float2 uvEnd = probeRectF.zw / (float2)atlasSize;

    return float4(uvStart, uvEnd);
}

float3 GetProbeWorldPosition(uint probeIndex, float3 probeWorldOffset, float3 probesWorldDistance, uint3 probeGridDimentions)
{
    uint3 probe3DIndex = GetProbe3DIndex(probeGridDimentions, probeIndex);
    float3 probesCoordinateStart = -((float3(probeGridDimentions) * probesWorldDistance) / 2.0f) + probeWorldOffset;
    return probesCoordinateStart + probesWorldDistance * float3(probe3DIndex);
}

float3 SampleProbeRadiance(uint probeIndex, float3 direction, Texture2D probeAtlasIrradiance, SamplerState sampler, uint2 probeResolution, uint3 probeGridDimentions)
{
    float2 probeUV = OctahedronEncode(direction);
    float4 uvRect = GetProbeAtlasUVRect(probeIndex, probeResolution, probeGridDimentions);

    float2 samplingUV = uvRect.xy + probeUV * (uvRect.zw - uvRect.xy);
    return probeAtlasIrradiance.SampleLevel(sampler, samplingUV, 0).rgb;
}

float GetVisibilityDistanceClamp(in DDGIConstantBuffer cb)
{
    return cb.probesWorldDistance.w * 2;
}

float2 SampleProbeVisibility(uint probeIndex, float3 direction, Texture2D probeAtlasVisibility, SamplerState sampler, uint2 probeResolution, uint3 probeGridDimentions)
{
    float2 probeUV = OctahedronEncode(direction);
    float4 uvRect = GetProbeAtlasUVRect(probeIndex, probeResolution, probeGridDimentions);

    float2 samplingUV = uvRect.xy + probeUV * (uvRect.zw - uvRect.xy);
    return probeAtlasVisibility.SampleLevel(sampler, samplingUV, 0).xy;
}


struct DDGIProbeNeighborhood
{
    static const uint ProbeCount = 8;

    uint indices[ProbeCount];
    float weights[ProbeCount];
};

DDGIProbeNeighborhood GetProbeNeighborhood(float3 worldPosition, in DDGIConstantBuffer cb)
{
    float3 gridSpaceCoord = (worldPosition - cb.probeWorldOffset) / max(cb.probesWorldDistance.xyz, 0.001f) + float3(cb.probeGridDimentions) * 0.5f;
    uint3 baseProbeIndex = (uint3)floor(gridSpaceCoord);

    DDGIProbeNeighborhood neighborhood;
    for (int i = 0; i < DDGIProbeNeighborhood::ProbeCount; i++)
    {
        uint3 offset = uint3(i & 1, (i >> 1) & 1, (i >> 2) & 1);
        uint3 probeIndex = baseProbeIndex + offset;
        neighborhood.indices[i] = GetProbeIndex(cb.probeGridDimentions, probeIndex);
        neighborhood.weights[i] = (1.0f - abs(gridSpaceCoord.x - probeIndex.x)) *
                                  (1.0f - abs(gridSpaceCoord.y - probeIndex.y)) *
                                  (1.0f - abs(gridSpaceCoord.z - probeIndex.z));
    }

    return neighborhood;
}


// key is inverted so that ascending radix sort puts highest weights first
uint GetProbeSortingKey(DDGIProbeData probeData)
{
    return (~f32tof16(probeData.priority)) & 0xFFFF; // masking required because we don't want to consider inversed significant bits
}

// used for mirroring border pixels of the probe
uint2 GetSourcePixelForBorderLocal(uint2 pixel, uint2 probeResolution)
{
    uint2 maxPixel = probeResolution - 1;
    bool2 isBorder = (pixel == 0) | (pixel == maxPixel);
    uint2 sourcePixel = select(isBorder.yx, maxPixel - pixel, pixel); // border on X should mirror y coord and vice versa
    return clamp(sourcePixel, 1, maxPixel - 1); // clamp to interiors
}


#endif // !__cplusplus

#endif // _DDGI_COMMON_H_