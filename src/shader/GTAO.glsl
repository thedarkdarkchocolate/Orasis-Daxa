#include <daxa/daxa.inl>

#include <shared.inl>

DAXA_DECL_PUSH_CONSTANT(gtao_ptrs, push)

#define gBuff deref(push.gBuffer).attachments


layout(local_size_x = 8, local_size_y = 8) in;

const float PI = 3.14159265;

const float sliceRotations[6] = {
    0.0f,          // 0
    1.047197551f/2.0,  // 60
    2.094395102f/2.0,  // 120
    3.141592654f/2.0,  // 180
    4.188790205f/2.0,  // 240
    5.235987756f/2.0   // 300
};

// It returns a single float value between 0.0 and 1.0
float random (vec2 st) {
    return fract(sin(dot(st.xy,
                         vec2(12.9898,78.233)))*
        43758.5453123);
}

// http://h14s.p5r.org/2012/09/0x5f3759df.html, [Drobot2014a] Low Level Optimizations for GCN, https://blog.selfshadow.com/publications/s2016-shading-course/activision/s2016_pbs_activision_occlusion.pdf slide 63
float fastSqrt( float x )
{
    return intBitsToFloat( 0x1fbd1df5 + ( floatBitsToInt( x ) >> 1 ) );
}

// input [-1, 1] and output [0, PI], from https://seblagarde.wordpress.com/2014/12/01/inverse-trigonometric-functions-gpu-optimization-for-amd-gcn-architecture/
float fastACos( float inX )
{
    const float PI = 3.141593;
    const float HALF_PI = 1.570796;
    float x = abs(inX);
    float res = -0.156583 * x + HALF_PI;
    res *= fastSqrt(1.0 - x);
    return (inX >= 0) ? res : PI - res;
}


vec3 screenSpaceToViewSpace(ivec2 pixel)
{
    // Reconstruction
    
    vec2 pixelNDC = (vec2((pixel + 0.5) / push.extend) - 0.5) * 2.0;
    // Proj00 = 1/half_width_viewspace and Proj11 = 1/half_height_viewspace
    // Since the dir is calculated to depth 1 we just need to scale it by what the final depth is
    vec3 viewDir = vec3(pixelNDC.xy/vec2(push.proj00, push.proj11), 1);

    float viewDepth = texelFetch(daxa_sampler2D(push.viewDepth, push.sampler_ID), pixel, 0).x;

    return viewDir * viewDepth;
}


void main()
{

    ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);

    // vec3 P = texelFetch(daxa_sampler2D(gBuff[0], push.sampler_ID), pixel, 0).xyz;
    vec3 P = screenSpaceToViewSpace(pixel);

    vec3 omega = normalize(-P);
    vec3 normal = texelFetch(daxa_sampler2D(gBuff[1], push.sampler_ID), pixel, 0).xyz;
 

    float randAnglRad =  (random(omega.xy) * PI ) / sliceRotations.length();
    vec2 searchDir = vec2(cos(randAnglRad), sin(randAnglRad));

    float occlusion = 0;

    for (int i = 0; i < sliceRotations.length(); i++)
    {
        searchDir = vec2(cos(randAnglRad + sliceRotations[i]), sin(randAnglRad + sliceRotations[i]));

        float c1_max = 0.01, c2_max = 0.01;

        for(int j = 1; j <= 20; j++)
        {
            ivec2 currPixel = pixel + ivec2(searchDir * j);

            if(any(lessThan(currPixel, ivec2(0, 0))) || any(greaterThanEqual(currPixel, push.extend))) break;

            // TODO: reconstruct the 3d position of the pixel using depth (for now continue with this approach and the check how to do that since both are the same)
            // vec3 S1 = normalize(texelFetch(daxa_sampler2D(gBuff[0], push.sampler_ID), currPixel, 0).xyz - P);

            // Reconstruction
            vec3 S1 = normalize(screenSpaceToViewSpace(currPixel) - P);    

            float c1 = dot(S1, omega);

            if (c1 > c1_max)
            {
                c1_max = c1;
            }

        }

        for(int j = 2; j <= 20; j++)
        {
            ivec2 opcurrPixel = pixel + ivec2(-searchDir * j);

            if(any(lessThan(opcurrPixel, ivec2(0, 0))) || any(greaterThanEqual(opcurrPixel, push.extend))) break;

            // TODO: reconstruct the 3d position of the pixel using depth (for now continue with this approach and the check how to do that since both are the same)
            vec3 S2 = normalize(texelFetch(daxa_sampler2D(gBuff[0], push.sampler_ID), opcurrPixel, 0).xyz - P);

            float c2 = dot(S2, omega);

            if (c2 > c2_max)
                c2_max = c2;
        }

        vec3 searchDir3d = vec3(searchDir.x, -searchDir.y, 0);
        vec3 searchDirPerpOmega = normalize(searchDir3d - omega * dot(searchDir3d, omega));
        vec3 projNormal = normalize(dot(omega, normal) * omega + dot(searchDirPerpOmega, normal) * searchDirPerpOmega);
        float theta1 = -fastACos(c1_max), theta2 = fastACos(c2_max);
        
        
        float gamma = fastACos(dot(omega, normal));

        if (dot(searchDirPerpOmega, projNormal) >= 0) gamma *= -1;

        occlusion += (0.25 * (-cos(2 * theta1 - gamma) + cos(gamma) + 2 * theta1 * sin(gamma))) + (0.25 * (-cos(2 * theta2 - gamma) + cos(gamma) + 2 * theta2 * sin(gamma)));

    }

    imageStore(daxa_image2D(push.output_view_ID), pixel, vec4(occlusion/sliceRotations.length()));

}

// Promp for teacher
// I'm learning GTAO from Jimenez et al. 2016 "Practical Real-Time Strategies for
// Accurate Indirect Occlusion" and implementing it in Vulkan compute shaders
// (NDC Y+ up, depth 0..1). Reference code: Intel XeGTAO.

// RULES
// - Back-and-forth. I ask, you answer in a few words. No paragraphs.
// - Only answer what I ask. Don't add extra info. If I say "elaborate", go deeper.
// - No code unless I ask for it.
// - Every new term or variable: explain it in a few words the first time.
//   Never use something unexplained.
// - Every explanation gets a small concrete example with numbers.
// - When we discuss a picture, redraw it each time with the new labels.
// - Trig names in Greek: ημ, συν, εφ, συν⁻¹.
// - Angles in formulas are in radians.

// MY NAMES (use exactly these)
// - P = pixel's 3D view-space position
// - ω₀ = normalize(−P), direction to the camera
// - φ = slice angle; randDir = (συν φ, ημ φ), 2D screen direction
// - S1, S2 = sample 3D points (left / right)
// - S1vec = S1 - P; length(S1) = its length; normalized(S1) = S1vec / length(S1)
// - c1, c2 = max of normalized(S)·ω₀ on each side
// - θ1 = −συν⁻¹(c1), θ2 = +συν⁻¹(c2)
// - γ = normal's angle inside the slice, from ω₀

// HIGH-LEVEL STEPS
// 1 Horizon search  2 Integrate  3 Denoise  4 Multi-bounce  (5 optional: specular occlusion)

// IMPLEMENTATION STEPS
// 1 Inputs  2 Rebuild P from depth  3 Pick slice φ (random per pixel)
// 4 Horizon search (c1, c2)  5 Project the normal into the slice (γ)
// 6 Clamp θ1, θ2  7 Slice formula, weight, average
// 8 Spatial denoise  9 Temporal denoise  10 Multi-bounce  11 Apply to indirect light only

// XeGTAO: PrefilterDepths, MainPass, Denoise. No temporal pass (uses TAA), no multi-bounce.

// WHERE WE ARE
// Done: steps 1–4, rebuilding P from depth, θ1/θ2, the slice formula (overview).
// Next: step 5 (projecting the normal, γ) and step 6 (clamping).