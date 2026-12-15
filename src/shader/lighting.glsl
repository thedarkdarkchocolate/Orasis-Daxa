#define DAXA_RAY_TRACING 1
#extension GL_EXT_ray_query : enable

#include <daxa/daxa.inl>

#include <shared.inl>


// Enables the push constant MyPushConstant 
DAXA_DECL_PUSH_CONSTANT(lighting_ptrs, push)

// ---------------- VERTEX START ----------------
#if DAXA_SHADER_STAGE == DAXA_SHADER_STAGE_VERTEX

#define fr (deref(push.f_info))

const vec2 wholeScreenTriangle[3] = {{-1, 3}, {-1, -1}, {3, -1}};

layout(location = 0) out vec2 out_uv;
layout(location = 1) out vec4 out_Frag_world_pos;

void main()
{
    vec2 pos = wholeScreenTriangle[gl_VertexIndex];

    gl_Position = daxa_f32vec4(pos, 0.0, 1.0);
    out_uv = pos * 0.5 + 0.5; 

    // Here I calculate the the world space position for 3 vertices(All fragments) from NDC coords 
    // It is used to find the direction for the skybox 
    out_Frag_world_pos = fr.viewToWorld * fr.projToView * vec4(pos.x , pos.y, 1, 1);
}






// ---------------- VERTEX END ----------------



#elif DAXA_SHADER_STAGE == DAXA_SHADER_STAGE_FRAGMENT


// ---------------- FRAGMENT START ----------------


#define tlas daxa_accelerationStructureEXT(push.tlas_ID)
#define fr (deref(push.f_info))

layout(location = 0) in vec2 FragUV;
// This frag pos is calculated with z = 1 so max depth 
layout(location = 1) in vec4 in_Frag_world_pos;

layout(location = 0) out daxa_f32vec4 outColor;
layout(location = 1) out daxa_f32vec4 outBloomColor;


float ambientStrenght = 0.001;


bool trace_ray(vec3 ray_origin, vec3 ray_direction, rayQueryEXT rayQ, uint flags, uint cull_mask, float ray_t_min, float ray_t_max)
{

    rayQueryInitializeEXT(rayQ, tlas, flags, cull_mask, ray_origin, ray_t_min, ray_direction, ray_t_max);

    // The geometry is opaque so you do not need to check the return value
    rayQueryProceedEXT(rayQ);

    const bool committed_intersection = true;
    return rayQueryGetIntersectionTypeEXT(rayQ, committed_intersection) != gl_RayQueryCommittedIntersectionNoneEXT;


}

bool rayTracingShadowCalculation(vec3 ray_orig, vec3 ray_direction, vec3 normal, float ray_range)
{
    if (dot(normal, ray_direction) <= 0)
        // Skip fragments that are not facing the light
        return false;

    rayQueryEXT rayQ;
    uint flags = gl_RayFlagsCullNoOpaqueEXT | gl_RayFlagsTerminateOnFirstHitEXT;
    uint cull_mask = 0xFF;

    float ray_t_min = 0.001;
    float ray_t_max = ray_range;

    return !trace_ray(ray_orig, ray_direction, rayQ, flags, cull_mask, ray_t_min, ray_t_max);

}




void main()
{
    vec3 FragPos = texture(daxa_sampler2D(deref(push.gBuffer).attachments[0], push.sampler_ID), FragUV).xyz;

    if (FragPos == vec3(0))
    {
        outColor = texture(daxa_samplerCube(push.skybox_view_ID, push.sampler_ID), in_Frag_world_pos.xyz/in_Frag_world_pos.w - fr.cameraPos);
        outBloomColor = vec4(0.0, 0.0, 0.0, 1.0);
        return;
    }
    vec3 worldFragPos = vec3((fr.viewToWorld) * vec4(FragPos, 1.0));

    vec4 tmpNorm = texture(daxa_sampler2D(deref(push.gBuffer).attachments[1], push.sampler_ID), FragUV);
    vec3 FragAlbido = texture(daxa_sampler2D(deref(push.gBuffer).attachments[2], push.sampler_ID), FragUV).xyz;

    // The w comp stores light intensity so if the fragment is owned by a light its value is > 0
    if (tmpNorm.w > 0.0)
    {
        outColor = vec4(FragAlbido * tmpNorm.w, 1.0);
        outBloomColor = outColor;
        return;
    }

    vec3 FragNorm = normalize(tmpNorm.xyz);
    vec3 worldSpaceNorm = normalize((mat3(fr.viewToWorld)) * tmpNorm.xyz);

    float AmbientOcclusion = texture(daxa_sampler2D(push.ssao_view_ID, push.sampler_ID), FragUV).r;
    
    vec3 lighting_result = vec3(0);


    for (int i = 0; i < fr.plightCount; i++)
    {
        vec3 lightPos = vec3(deref(push.proj_view_matrices).view * vec4(fr.plights[i].position, 1.0));
        
        float dist = distance(lightPos, FragPos);
        float attenuation = 1.0/max((dist * dist), 0.01); 

        if (attenuation * fr.plights[i].intensity < 0.01) continue;

        vec3 lightDir = normalize(lightPos - FragPos);
        vec3 diffuse = max(dot(lightDir, FragNorm), 0.0) * fr.plights[i].color;
        // The reflect excpect the vector to be from the lights source to the fragment so we have to recverse the lightdir
        float spec = pow(max(dot(reflect(-lightDir, FragNorm), normalize(-FragPos)), 0.0), 64);

        float shadow = 1.0;
        if(!rayTracingShadowCalculation(worldFragPos, normalize(fr.plights[i].position - worldFragPos), worldSpaceNorm, dist))
            shadow = 0.0;

        lighting_result += (diffuse + spec * fr.plights[i].color) * attenuation * fr.plights[i].intensity * shadow;

    }

    for (int i = 0; i < fr.dlightCount; i++)
    {
        vec3 l_dir = normalize(mat3(deref(push.proj_view_matrices).view) * -fr.dlights[i].dir);

        vec3 diffuse = max(dot(l_dir, FragNorm), 0.0) * fr.dlights[i].color;
        // The reflect excpect the vector to be from the lights source to the fragment so we have to recverse the lightdir
        float spec = pow(max(dot(reflect(-l_dir, FragNorm), normalize(-FragPos)), 0.0), 64);

        float shadow = 1.0;
        if(!rayTracingShadowCalculation(worldFragPos, -fr.dlights[i].dir, worldSpaceNorm, 1e4))
            shadow = 0.0;

        lighting_result += (diffuse + spec * fr.dlights[i].color) * fr.dlights[i].intensity * shadow;
            
    }


    lighting_result += ambientStrenght;
    lighting_result *= AmbientOcclusion;

    outColor = vec4(FragAlbido, 1.0) * vec4(lighting_result, 1.0);


    float brightness = dot(outColor.rgb, vec3(0.2126, 0.7152, 0.0722));
    if(brightness > 1.0)
        outBloomColor = vec4(outColor.rgb, 1.0);
    else
        outBloomColor = vec4(0.0, 0.0, 0.0, 1.0);
}






// ---------------- FRAGMENT END ----------------

#endif