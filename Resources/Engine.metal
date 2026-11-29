#include <metal_stdlib>
using namespace metal;
// SPECTRAL_TABLES
struct Dab { float4 shape, dynamics; uint grainPhase; float bristleTravel, bristleDirection; };
struct Region { uint4 area; int4 origin; };
struct PaintParams { float4 color; float4 controls; uint4 flags; float4 grain; };
inline float selectedCoverage(texture2d<float, access::read> mask, int4 mapping, int2 pixel) {
    int2 local = pixel - mapping.xy;
    if (mapping.w == 0 || any(local < 0) || any(local >= int2(mask.get_width(), mask.get_height())))
        return float(mapping.z) / 255.f;
    return mask.read(uint2(local)).r;
}
uint hash2(uint2 p) {
    uint h=p.x*1597334677u ^ p.y*3812015801u; h^=h>>16; h*=0x7feb352du; h^=h>>15; return h;
}
float noise(uint2 p) { return float(hash2(p)&65535u)/65535.f; }
float paperTooth(float2 p,float grainScale) {
    // A fixed field in canvas pixels gives overlapping dabs the same irregular paper relief.
    float2 paper=float2(dot(p,float2(.94f,.34f)),dot(p,float2(-.34f,.94f)))*(.55f*grainScale);
    uint2 cell=as_type<uint2>(int2(floor(paper)));
    float2 uv=smoothstep(0.f,1.f,fract(paper));
    float top=mix(noise(cell),noise(cell+uint2(1,0)),uv.x);
    float bottom=mix(noise(cell+uint2(0,1)),noise(cell+uint2(1,1)),uv.x);
    return mix(top,bottom,uv.y);
}
float grainDeposit(Dab d,uint2 pixel,float tooth) {
    // Loose particles move with each dab. Higher pressure reaches more of the paper and fills gaps.
    uint2 phase=uint2(d.grainPhase&65535u,d.grainPhase>>16);
    float pressure=saturate(d.shape.w);
    float cutoff=mix(.68f,.12f,pressure)+(.5f-tooth)*.43f;
    float particles=smoothstep(cutoff,cutoff+.34f,noise(pixel+phase));
    float contact=mix(.24f+.42f*pressure,1.f,smoothstep(.25f,.75f,tooth));
    float packing=.66f*smoothstep(.78f,1.f,pressure);
    return mix(particles*contact,1.f,packing);
}
float bristleNoise(float position,uint seed) {
    float base=floor(position), f=position-base;
    uint cell=uint(int(base));
    return mix(noise(uint2(cell,seed)),noise(uint2(cell+1u,seed)),f*f*(3.f-2.f*f));
}
float bristleTip(Dab d,float2 delta,float2 tipAxis,float2 uv,float n,float minorRadius,float hardness) {
    float hull=mix(max(abs(uv.x),abs(uv.y)),n,.43f);
    if(hull>1.11f+.6f/d.shape.z) return 0.f;
    float pressure=saturate(d.shape.w);
    float2 travelAxis=float2(cos(d.bristleDirection),sin(d.bristleDirection));
    float2 travelNormal=float2(-travelAxis.y,travelAxis.x);
    float2 projectedRadii=float2(dot(travelNormal,tipAxis)*d.shape.z,dot(travelAxis,tipAxis)*minorRadius);
    float contactWidth=length(projectedRadii);
    float detail=smoothstep(2.f,8.f,contactWidth);
    float contact=.32f+.56f*pressure;
    if(detail>0.f) {
        uint seed=d.grainPhase;
        // Tilt turns the head footprint; the bundles leave trails along the direction of the stroke.
        float along=d.bristleTravel+dot(delta,travelAxis)/d.shape.z;
        float transverse=dot(delta,travelNormal)/contactWidth;
        float flex=(bristleNoise(along*.64f,seed)-.5f)*(.27f-.10f*pressure);
        float slip=(bristleNoise(along*.48f+transverse*2.7f,seed^0xa1113ba7u)-.5f)*(.26f-.08f*pressure);
        float across=transverse+flex*(.85f+.56f*transverse)+slip;
        float bundle=bristleNoise(across*4.6f,seed^0x647071d5u);
        float fibers=bristleNoise(across*13.f,seed^0x1edc6f41u);
        float breaks=bristleNoise(along*1.25f+across*4.8f,seed^0xa511e9b3u);
        float contactHeight=.45f*bundle+.30f*fibers+.25f*breaks;
        float touching=smoothstep(.50f-.24f*pressure,.75f-.18f*pressure,contactHeight);
        float loaded=.035f+.19f*pressure*pressure;
        contact=mix(contact,mix(loaded,1.f,touching),detail);
        // Long bundles share a bend, but have different lengths and break independently.
        hull+=detail*(.17f*(.52f-bundle)+.09f*(.55f-breaks));
    }
    float edge=1.f-smoothstep(hardness*max(0.f,1.f-.72f/d.shape.z),1.f+.48f/d.shape.z,hull);
    return d.dynamics.z*edge*contact;
}
float roundedTriangleDistance(float2 p,thread float2 &normal) {
    // Same blunt, off-center tip as BrushTipShape's outline.
    constexpr float2 vertices[3]={float2(-.83f,.55f),float2(.84f,.39f),float2(.25f,-.71f)};
    float distanceSquared=4.f;
    bool inside=true;
    float2 nearestDelta=0.f, nearestEdgeNormal=float2(0.f,1.f);
    for(uint i=0;i<3;i++) {
        float2 offset=p-vertices[i], edge=vertices[(i+1)%3]-vertices[i];
        float2 delta=offset-edge*saturate(dot(offset,edge)/dot(edge,edge));
        float squared=dot(delta,delta);
        if(squared<distanceSquared) {
            distanceSquared=squared;
            nearestDelta=delta;
            nearestEdgeNormal=float2(-edge.y,edge.x);
        }
        inside=inside && edge.x*offset.y-edge.y*offset.x<=0.f;
    }
    float distance=sqrt(distanceSquared);
    normal=distance>1e-5f?nearestDelta/distance:normalize(nearestEdgeNormal);
    return (inside?-1.f:1.f)*distance-.11f;
}
float tip(Dab d,float2 p,uint brush,float fallbackHardness,float grainIntensity,float tooth) {
    float r=d.shape.z; float2 delta=p-d.shape.xy;
    if(any(abs(delta)>r*1.35f+1.f)) return 0;
    float a=d.dynamics.x; float2 axis=float2(cos(a),sin(a));
    float2 local=float2(dot(delta,axis),dot(delta,float2(-axis.y,axis.x)));
    float minorRadius=max(.46f,max(0.10f*r,r*d.dynamics.y));
    float2 uv=local/float2(r,minorRadius); float n=length(uv);
    float edge=1-smoothstep(max(0.f,1-.72f/r),1+.48f/r,n);
    float h=saturate(d.dynamics.w>0.f?d.dynamics.w:fallbackHardness);
    float f=d.dynamics.z;
    if(brush==1) {
        float2 q=abs(uv)-float2(0.76f,0.76f);
        float dist=length(max(q,0.f))+min(max(q.x,q.y),0.f)+0.76f;
        float flatEdge=1-smoothstep(h*max(0.f,1-.72f/r),1+.48f/r,dist);
        return flatEdge*f;
    }
    if(brush==2) {
        return bristleTip(d,delta,axis,uv,n,minorRadius,h);
    }
    if(brush==3) {
        float edgeLimit=1+.48f/r;
        if(n>=edgeLimit) return 0;
        float hEdge=1-smoothstep(h*max(0.f,1-.72f/r),edgeLimit,n);
        float deposit=f*hEdge*(1-.30f*saturate(n*n));
        if(grainIntensity<=0) return deposit;
        return deposit*mix(1.f,grainDeposit(d,uint2(p),tooth),grainIntensity);
    }
    if(brush==4) {
        if(any(abs(uv)>float2(.95f,.82f)+.62f/float2(r,minorRadius))) return 0.f;
        float2 normal;
        float distance=roundedTriangleDistance(uv,normal);
        // Express the antialiasing band in screen pixels even when the tip is thin or subpixel.
        float pixel=.62f*length(normal/float2(r,minorRadius));
        return f*(1.f-smoothstep(-pixel-(1.f-h)*.40f,pixel,distance));
    }
    if(h>=0.99f) return edge*f;
    float t=max(0.f,1.f-n*n);
    float bell=t*t*(.7f+.3f*t)*edge;
    float softEdge=1-smoothstep(h*max(0.f,1-.72f/r),1+.48f/r,n);
    return mix(bell,softEdge,h)*f;
}
kernel void fillTex(texture2d<float,access::write> out [[texture(0)]],constant float4 &color [[buffer(0)]],uint2 p [[thread_position_in_grid]]) {
    if(p.x<out.get_width()&&p.y<out.get_height()) out.write(color,p);
}
inline float4 applyPaint(float4 old, float3 ink, float coverage, uint flags) {
    bool locked = (flags & 1u) != 0;
    if (coverage <= 0.f || (locked && old.a == 0.f)) return old;
    if (flags & 2u) return locked ? old : old * (1.f - coverage);
    if (old.a == 0.f) return float4(ink * coverage, coverage);
    // Mix unassociated colors using the incoming paint's share of the resulting alpha.
    float alpha = locked ? old.a : coverage + old.a * (1.f - coverage);
    float fraction = locked ? coverage : coverage / alpha;
    float3 under = old.rgb / old.a;
    float3 color = (flags & 4u) ? pigment(under, ink, fraction) : mix(under, ink, fraction);
    return float4(color * alpha, alpha);
}
kernel void paintWillow(texture2d<float,access::write> dst [[texture(0)]],
                        texture2d<float,access::read> original [[texture(1)]],
                        texture2d<float,access::read> mask [[texture(2)]],
                        constant float4 &ink [[buffer(0)]], constant uint &flags [[buffer(1)]],
                        uint2 p [[thread_position_in_grid]]) {
    if (p.x >= dst.get_width() || p.y >= dst.get_height()) return;
    dst.write(applyPaint(original.read(p), ink.rgb, mask.read(p).r * ink.a, flags), p);
}
inline float4 ditherPaint(float4 result, uint2 doc, bool locked) {
    uint bits = hash2(doc);
    float alpha = result.a;
    float3 rgb = result.rgb;
    if (!locked && alpha > 0.f && alpha < 1.f) {
        float offset = ((float(bits & 4095u) + .5f) / 4096.f - .5f) / 255.f;
        float ditheredA = floor(saturate(alpha + offset) * 255.f + .5f) / 255.f;
        rgb = rgb * (ditheredA / alpha);
        alpha = ditheredA;
    }
    if (alpha > 0.f) {
        float colorOffset = ((float((bits >> 12) & 4095u) + .5f) / 4096.f - .5f) / 255.f;
        float3 interior = select(float3(0.f), float3(colorOffset), rgb > 1e-5f && rgb < alpha - 1e-5f);
        rgb = clamp(rgb + interior, 0.f, alpha);
    }
    return float4(rgb, alpha);
}
kernel void paint(texture2d<float,access::read_write> dst [[texture(0)]], texture2d<float,access::read> original [[texture(1)]],
                  texture2d<float,access::read_write> coverage [[texture(2)]],texture2d<float,access::read> selection [[texture(3)]],
                  constant Region &region [[buffer(0)]],constant PaintParams &s [[buffer(1)]],const device Dab *dabs [[buffer(2)]],constant int4 &maskMapping [[buffer(3)]], uint2 tid [[thread_position_in_grid]]) {
    if(any(tid>=region.area.zw)) return;
    uint2 p=tid+region.area.xy, doc=uint2(region.origin.xy)+p;
    float mask=s.flags.z?selectedCoverage(selection, maskMapping, int2(doc)):1.f; if(mask<=0) return;
    float2 pixel=float2(doc)+.5f;
    float grainIntensity=saturate(s.grain.x);
    float tooth=s.flags.x==3 && grainIntensity>0 ? paperTooth(pixel,s.grain.y) : 0.f;
    float previous=coverage.read(p).r, accumulated=previous;
    if(s.flags.w&8u) {
        // Flow approaches each dab's pressure ceiling. Lighter passes preserve earlier coverage.
        for(uint i=0;i<s.flags.y;i++) {
            float deposit=tip(dabs[i],pixel,s.flags.x,s.controls.z,grainIntensity,tooth);
            accumulated+=max(saturate(dabs[i].shape.w)-accumulated,0.f)*deposit;
        }
        if(accumulated==previous) return;
    } else {
        float left=1.f;
        for(uint i=0;i<s.flags.y;i++) left*=1-tip(dabs[i],pixel,s.flags.x,s.controls.z,grainIntensity,tooth);
        if(left>=1) return;
        accumulated=1-(1-accumulated)*left;
    }
    coverage.write(float4(accumulated),p);
    float a=saturate(accumulated*s.controls.x*mask);
    float4 painted=applyPaint(original.read(p), s.color.rgb, a, s.flags.w);
    if(s.controls.z<0.99f && a>0.f && (s.flags.w&3u)!=3u) painted=ditherPaint(painted, doc, (s.flags.w&1u)!=0);
    dst.write(painted, p);
}
inline float4 smudgeSample(texture2d<float,access::sample> snapshot,float2 pos,float2 extent) {
    constexpr sampler sam(coord::pixel,address::clamp_to_edge,filter::linear);
    return snapshot.sample(sam,clamp(pos,float2(.5f),extent-.5f));
}
kernel void reduceSmudgeColor(texture2d<float,access::sample> source [[texture(0)]],
                              texture2d<float,access::write> reduced [[texture(1)]],
                              constant uint4 &area [[buffer(0)]],uint2 p [[thread_position_in_grid]]) {
    uint2 reducedSize = (area.xy + area.z - 1u) / area.z;
    if (any(p >= reducedSize) || p.x >= reduced.get_width() || p.y >= reduced.get_height()) return;
    float2 extent=float2(area.xy), start=float2(p*area.z);
    float4 total=0;
    // Integer-grid, box-averaged blocks. Each bilinear read in the block covers four pixels.
    for(uint y=1;y<area.z;y+=2) {
        for(uint x=1;x<area.z;x+=2) total+=smudgeSample(source,start+float2(x,y),extent);
    }
    float side=float(area.z);
    reduced.write(total*(4.f/(side*side)),p);
}
kernel void filterSmudgeColor(texture2d<float,access::sample> source [[texture(0)]],
                              texture2d<float,access::write> filtered [[texture(1)]],
                              constant uint4 &area [[buffer(0)]],constant float2 *weights [[buffer(1)]],
                              uint2 p [[thread_position_in_grid]]) {
    if (any(p >= area.xy) || p.x >= filtered.get_width() || p.y >= filtered.get_height()) return;
    float2 extent=float2(area.xy), center=float2(p)+.5f;
    float2 axis=area.w!=0u?float2(0,1):float2(1,0);
    float4 total=smudgeSample(source,center,extent)*weights[0].y;
    for(uint i=1;i<area.z;i++) {
        float2 offset=axis*weights[i].x;
        total+=(smudgeSample(source,center-offset,extent)+smudgeSample(source,center+offset,extent))*weights[i].y;
    }
    filtered.write(total,p);
}
inline float4 smudgePickup(texture2d<float,access::sample> source,texture2d<float,access::sample> filtered,
                            float2 pos,constant PaintParams &s) {
    if (s.controls.w <= 0.f) return smudgeSample(source, pos, s.color.xy);
    // Sample premultiplied RGB and alpha over the same footprint.
    float4 smooth = smudgeSample(filtered, pos / s.controls.z, s.color.zw);
    if (s.controls.w >= 1.f) return smooth;
    return mix(smudgeSample(source, pos, s.color.xy), smooth, s.controls.w);
}
inline void smudgeRGBTap(float4 q,float w,float3 home,bool hasHome,float oldAlpha,
                         thread float &weight,thread float &alpha,thread float &coverageGain,
                         thread float &colorAlpha,thread float3 &color) {
    weight+=w; alpha+=w*q.a;
    coverageGain+=w*max(q.a-oldAlpha,0.f);
    if(q.a<.001f) return;
    float3 c=q.rgb/q.a;
    float transfer=w*q.a*(hasHome?smoothstep(.002f,.035f,length(c-home)):1.f);
    color+=transfer*c; colorAlpha+=transfer;
}
inline float smudgeAlpha(float oldAlpha,float mixedAlpha,float coverageGain,float contact,bool blendsInPlace) {
    // Only stronger coverage feeds a stationary feather. Transparent samples can't cancel that transfer or thin the painted side.
    return saturate(blendsInPlace?oldAlpha+contact*coverageGain:mixedAlpha);
}
kernel void smudge(texture2d<float,access::read_write> dst [[texture(0)]],texture2d<float,access::sample> snapshot [[texture(1)]],
                   texture2d<float,access::read> selection [[texture(2)]],texture2d<float,access::sample> filtered [[texture(3)]],
                   constant Region &region [[buffer(0)]],
                   constant PaintParams &s [[buffer(1)]],const device Dab *dabs [[buffer(2)]],constant int4 &maskMapping [[buffer(3)]], uint2 tid [[thread_position_in_grid]]) {
    if(any(tid>=region.area.zw)) return;
    uint2 p=tid+region.area.xy, docPixel=uint2(int2(p)+region.origin.xy);
    float2 doc=float2(docPixel)+.5f;
    bool locked=(s.flags.w&1u)!=0;
    float4 old=dst.read(p); if(locked && old.a<.001f) return;
    float mask=s.flags.z?selectedCoverage(selection, maskMapping, int2(docPixel)):1.f;
    // Smudge feeds each dab back into the next snapshot, so this kernel always receives one dab.
    Dab dab=dabs[0];
    float rad=dab.shape.z;
    float2 relative=(doc-dab.shape.xy)/rad;
    float distanceSquared=dot(relative,relative);
    if(distanceSquared>=1.f) return;
    float contact=(1-smoothstep(.26f,1.f,sqrt(distanceSquared)))*dab.dynamics.z;
    float k=contact*mask*s.controls.x;
    if(k<.0005f) return;
    // color.xy carries the valid (canvas-clamped) scratch extent: samples clamp to it, so canvas borders never erode.
    float2 center=doc-float2(region.origin.zw);
    bool blendsInPlace=s.controls.y<=0;
    bool drag=!blendsInPlace && contact>.001f;
    float2 shift=drag?float2(cos(dab.dynamics.x),sin(dab.dynamics.x))*rad*s.controls.y:float2(0);
    // Dual-axis lock: symmetric 17-tap kernel (center + two rings). Drag: upstream pickup that pulls a wet tail.
    float2 b0=center, b1=center, b2=center; float r1=max(1.f,rad*.34f), r2=max(1.5f,rad*.72f), w0=.16f, w1=.42f/8, w2=.42f/8;
    if(drag) { b0=center-shift; b1=center-shift*.65f; b2=b0; r1=max(1.f,rad*.20f); r2=max(1.5f,rad*.42f); w0=.27f; w1=.40f/8; w2=.33f/8; }
    constexpr float2 dirs[8]={{1,0},{-1,0},{0,1},{0,-1},{.7071,.7071},{-.7071,-.7071},{.7071,-.7071},{-.7071,.7071}};
    float4 middle=smudgePickup(snapshot,filtered,b0,s);
    if(s.flags.w&4u) {
        // Keep directional pigment pools separate until the spectral mix. Diagonal and center samples overlap pools.
        float4 shared=middle*(w0*.25f);
        float4 pools[5]={old,shared,shared,shared,shared};
        float coverageGain=w0*max(middle.a-old.a,0.f);
        constexpr uint2 diagonals[4]={{1,3},{2,3},{1,4},{2,4}};
        #pragma unroll
        for(uint i=0;i<8;i++) {
            float4 near=smudgePickup(snapshot,filtered,b1+dirs[i]*r1,s);
            float4 far=smudgePickup(snapshot,filtered,b2+dirs[i]*r2,s);
            coverageGain+=w1*max(near.a-old.a,0.f)+w2*max(far.a-old.a,0.f);
            float4 tap=near*w1+far*w2;
            if(i<4) pools[i+1]+=tap;
            else {
                uint2 adjacent=diagonals[i-4];
                pools[adjacent.x]+=tap*.5f;
                pools[adjacent.y]+=tap*.5f;
            }
        }
        float4 pickup=pools[1]+pools[2]+pools[3]+pools[4];
        // Transfer premultiplied paint continuously through soft edges and into bare pixels.
        pools[0]=(locked?old*(pickup.a/old.a):old)*(1-k);
        #pragma unroll
        for(uint i=1;i<5;i++) pools[i]*=k;
        float4 total=pools[0]+pickup*k;
        if(total.a<.0005f) { if(!locked && old.a>0) dst.write(float4(0),p); return; }
        float outA=locked?old.a:smudgeAlpha(old.a,total.a,coverageGain,k,blendsInPlace);
        dst.write(float4(smudgePigments(pools,total)*outA,outA),p);
        return;
    }
    bool hasHome=old.a>=.001f;
    float3 home=hasHome?old.rgb/old.a:float3(0);
    float weight=0, alpha=0, coverageGain=0, colorAlpha=0; float3 color=0;
    smudgeRGBTap(middle,w0,home,hasHome,old.a,weight,alpha,coverageGain,colorAlpha,color);
    for(uint i=0;i<8;i++) {
        smudgeRGBTap(smudgePickup(snapshot,filtered,b1+dirs[i]*r1,s),w1,home,hasHome,old.a,weight,alpha,coverageGain,colorAlpha,color);
        smudgeRGBTap(smudgePickup(snapshot,filtered,b2+dirs[i]*r2,s),w2,home,hasHome,old.a,weight,alpha,coverageGain,colorAlpha,color);
    }
    alpha/=weight;
    float transferableAlpha=colorAlpha/weight;
    if(locked) {
        if(transferableAlpha<.0001f) return;
        float3 c=mix(home,color/colorAlpha,saturate(k*transferableAlpha/max(.0001f,alpha)));
        dst.write(float4(c*old.a,old.a),p);
        return;
    }
    float mixedA=mix(old.a,alpha,k);
    if(mixedA<.0005f || (!hasHome && transferableAlpha<.00001f)) { if(old.a>0) dst.write(float4(0),p); return; }
    float3 c=home;
    if(!hasHome) c=color/colorAlpha;
    else if(transferableAlpha>=.0001f) {
        c=mix(home,color/colorAlpha,saturate(k*transferableAlpha/max(.0001f,mixedA)));
    }
    float outA=smudgeAlpha(old.a,mixedA,coverageGain,k,blendsInPlace);
    dst.write(float4(c*outA,outA),p);
}
kernel void loadSmudgeTile(texture2d<float,access::read> original [[texture(0)]],
                           texture2d<float,access::write> working [[texture(1)]],uint2 p [[thread_position_in_grid]]) {
    if (p.x >= working.get_width() || p.y >= working.get_height()) return;
    working.write(original.read(p),p);
}
kernel void resolveSmudgeTile(texture2d<float,access::read> working [[texture(0)]],
                              texture2d<float,access::read> original [[texture(1)]],
                              texture2d<float,access::write> dst [[texture(2)]],
                              texture2d<float,access::read> selection [[texture(3)]],
                              constant Region &region [[buffer(0)]],constant uint4 &settings [[buffer(1)]],
                              constant int4 &maskMapping [[buffer(3)]], uint2 tid [[thread_position_in_grid]]) {
    if(any(tid>=region.area.zw)) return;
    uint2 p=tid+region.area.xy, doc=uint2(int2(p)+region.origin.xy);
    float4 wet=working.read(p), before=original.read(p);
    bool lockAlpha=settings.w==2u, keepCoverage=settings.w==1u;
    float alpha=lockAlpha?before.a:(keepCoverage?max(before.a,wet.a):wet.a);
    float3 rgb=wet.rgb;
    if(settings.y!=0u) {
        // Apply noise only at the 8-bit output. Later dabs sample the unquantized working tiles.
        constexpr float halfPrecisionError=.00026f;
        float4 change=abs(wet-before);
        if(any(change>halfPrecisionError)) {
            float mask=settings.z?selectedCoverage(selection, maskMapping, int2(doc)):1.f;
            uint seed=settings.x;
            uint bits=hash2(doc^uint2(seed,seed>>16))&4095u;
            float offset=((float(bits)+.5f)/4096.f-.5f)*mask/255.f;
            if(!lockAlpha && change.a>halfPrecisionError) {
                // Quantize alpha first and keep the same straight color in the translucent fringe.
                alpha=floor(saturate(alpha+offset)*255.f+.5f)/255.f;
                if(keepCoverage) alpha=max(before.a,alpha);
                rgb=wet.a>0.f?wet.rgb*(alpha/wet.a):float3(0);
            }
            float colorOffset=offset*min(1.f,alpha*3.f);
            rgb+=select(float3(0),float3(colorOffset),change.rgb>halfPrecisionError);
        }
    }
    dst.write(float4(clamp(rgb,0.f,alpha),alpha),p);
}
float3 blendRGB(float3 d,float3 s,uint mode) {
    switch(mode) {
        case 1:return d*s; case 2:return d+s-d*s;
        case 3:return select(2*d*s,1-2*(1-d)*(1-s),d>.5f);
        case 4:{float3 g=select(((16*d-12)*d+4)*d,sqrt(d),d>.25f);return select(d-(1-2*s)*d*(1-d),d+(2*s-1)*(g-d),s>.5f);}
        case 5:return select(2*d*s,1-2*(1-d)*(1-s),s>.5f);
        case 6:return min(d,s);case 7:return max(d,s);
        case 8:return select(min(1.f,d/max(.00001f,1-s)),float3(0),d==0);
        case 9:return select(1-min(1.f,(1-d)/max(.00001f,s)),float3(1),d==1);
        case 10:return abs(d-s); case 11:return d+s-2*d*s;case 12:return min(1.f,d+s);
        default:return s;
    }
}
kernel void composite(texture2d<float,access::read_write> dst [[texture(0)]], texture2d<float,access::read> src [[texture(1)]],
                      constant float4 &params [[buffer(0)]],uint2 p [[thread_position_in_grid]]) {
    if (p.x >= dst.get_width() || p.y >= dst.get_height()) return;
    float4 d=dst.read(p),s=src.read(p)*params.x;
    if(s.a<=0) return;
    float3 b=blendRGB(d.rgb/max(.00001f,d.a),s.rgb/max(.00001f,s.a),uint(params.y));
    if(params.z>0) { dst.write(float4(d.rgb*(1-s.a)+b*(d.a*s.a),d.a),p);return; }
    float3 c=(1-s.a)*d.rgb+(1-d.a)*s.rgb+b*(s.a*d.a);
    dst.write(float4(c,s.a+d.a*(1-s.a)),p);
}
kernel void bakeMergeBackdrop(texture2d<float,access::read_write> layer [[texture(0)]],
                              texture2d<float,access::read> backdrop [[texture(1)]],
                              texture2d<float,access::read> appearance [[texture(2)]],uint2 p [[thread_position_in_grid]]) {
    if (p.x >= layer.get_width() || p.y >= layer.get_height()) return;
    float alpha=layer.read(p).a;
    if(alpha<=0) return;
    // Recover the merged source color that reproduces the current composite with normal source-over.
    float3 paint=appearance.read(p).rgb-backdrop.read(p).rgb*(1-alpha);
    layer.write(float4(clamp(paint,0.f,alpha),alpha),p);
}
kernel void editSelection(texture2d<float,access::write> dst [[texture(0)]],texture2d<float,access::read> src [[texture(1)]],
                          texture2d<float,access::read> mask [[texture(2)]],constant Region &r [[buffer(0)]],
                          constant float4 &color [[buffer(1)]],constant uint &mode [[buffer(2)]],constant int4 &maskMapping [[buffer(3)]], uint2 tid [[thread_position_in_grid]]) {
    if(any(tid>=r.area.zw))return;
    uint2 p=tid+r.area.xy,doc=uint2(r.origin.xy)+p;
    float m=selectedCoverage(mask, maskMapping, int2(doc));
    float4 old=src.read(p);
    if(mode==0) dst.write(old*(1-m),p);
    else if(mode==1) dst.write(mix(old,color,m),p);
    else dst.write(float4(mix(old.rgb,color.rgb*old.a,m),old.a),p);
}
inline float gradientTone(float3 rgb, float colorSpace) {
    if (colorSpace == 2.0f) {
        return pow(dot(pow(rgb, float3(2.19921875f)), float3(.29738f,.62735f,.07527f)), 1.0f/2.19921875f);
    }
    float3 linear = select(rgb / 12.92f, pow((rgb + .055f) / 1.055f, float3(2.4f)), rgb > .04045f);
    float3 weights = colorSpace == 1.0f ? float3(.228975f,.691739f,.079287f) : float3(.2126f,.7152f,.0722f);
    float l = dot(linear, weights);
    return l <= .0031308f ? l * 12.92f : 1.055f * pow(l, 1.0f / 2.4f) - .055f;
}

kernel void applyGradient(texture2d<float,access::write> dst [[texture(0)]],
                          texture2d<float,access::read> src [[texture(1)]],
                          texture2d<float,access::read> mask [[texture(2)]],
                          texture2d<float,access::read> ramp [[texture(3)]],
                          constant Region &region [[buffer(0)]], constant float4 &geometry [[buffer(1)]],
                          constant float4 &settings [[buffer(2)]], constant int4 &maskMapping [[buffer(3)]], uint2 tid [[thread_position_in_grid]]) {
    if (any(tid >= region.area.zw)) return;
    uint2 p = tid + region.area.xy, doc = uint2(region.origin.xy) + p;
    float4 old = src.read(p);
    float coverage = selectedCoverage(mask, maskMapping, int2(doc));
    bool preserveAlpha = settings.z > .5f;
    if (coverage == 0.0f || (preserveAlpha && old.a == 0.0f)) {
        dst.write(old, p);
        return;
    }
    float t;
    if (settings.x == 2.0f) {
        t = gradientTone(clamp(old.rgb / old.a, 0.0f, 1.0f), settings.w);
    } else {
        float2 delta = float2(doc) + .5f - geometry.xy;
        float lengthSquared = dot(geometry.zw, geometry.zw);
        t = settings.x == 1.0f ? sqrt(dot(delta,delta) / lengthSquared) : dot(delta,geometry.zw) / lengthSquared;
    }
    float index = saturate(t) * float(ramp.get_width() - 1);
    uint i = uint(index);
    float4 color = mix(ramp.read(uint2(i,0)), ramp.read(uint2(min(i + 1, ramp.get_width() - 1),0)), fract(index));
    float amount = color.a * coverage * settings.y;
    float4 result = mix(old, preserveAlpha ? float4(color.rgb * old.a, old.a) : float4(color.rgb, 1.0f), amount);
    if (t > 0.0f && t < 1.0f && amount > 0.0f) {
        uint noise = doc.x * 1664525u + doc.y * 1013904223u;
        noise ^= noise >> 16;
        noise *= 0x7feb352du;
        noise ^= noise >> 15;
        float dither = (float(noise & 1023u) / 1023.0f - .5f) / 255.0f;
        result.rgb = clamp(result.rgb + dither, 0.0f, result.a);
    }
    dst.write(result, p);
}

inline void includeBounds(device atomic_uint *box, uint2 doc, bool covered) {
    uint x0=simd_min(covered?doc.x:0xffffffffu), y0=simd_min(covered?doc.y:0xffffffffu);
    uint x1=simd_max(covered?doc.x+1:0u), y1=simd_max(covered?doc.y+1:0u);
    if(simd_is_first() && x1>0) {
        atomic_fetch_min_explicit(box,x0,memory_order_relaxed); atomic_fetch_min_explicit(box+1,y0,memory_order_relaxed);
        atomic_fetch_max_explicit(box+2,x1,memory_order_relaxed); atomic_fetch_max_explicit(box+3,y1,memory_order_relaxed);
    }
}
kernel void boundsK(texture2d<float,access::read> src [[texture(0)]],texture2d<float,access::read> mask [[texture(1)]],
                    constant int4 &s [[buffer(0)]],device atomic_uint *box [[buffer(1)]],constant float &background [[buffer(2)]],constant int4 &maskMapping [[buffer(3)]], uint2 p [[thread_position_in_grid]]) {
    if (p.x >= src.get_width() || p.y >= src.get_height()) return;
    uint2 doc=uint2(s.xy)+p;
    float4 value=src.read(p);
    if (background >= 0.f) value = float4(abs(value.r - background));
    float4 pixel=value*selectedCoverage(mask, maskMapping, int2(doc));
    bool inside=all(doc<uint2(s.zw));
    includeBounds(box,doc,inside && pixel.a>=.001f);
    // The user-facing transform handles follow alpha. Include hidden RGB inside
    // those bounds when cutting or resampling to preserve all stored RGBA bytes.
    includeBounds(box+4,doc,inside && any(pixel>=.001f));
}
kernel void lift(texture2d<float,access::write> dst [[texture(0)]],texture2d<float,access::read> src [[texture(1)]],
                 texture2d<float,access::read> mask [[texture(2)]],constant Region &r [[buffer(0)]],constant int4 &maskMapping [[buffer(3)]], uint2 tid [[thread_position_in_grid]]) {
    if(any(tid>=r.area.zw))return;
    uint2 doc=tid+r.area.xy; float m=selectedCoverage(mask, maskMapping, int2(doc));
    dst.write(src.read(doc-uint2(r.origin.xy))*m,doc-uint2(r.origin.zw));
}
struct Warp { float4 invX,invY; int4 source,core,sampleOriginAndPass; };
kernel void warp(texture2d<float,access::write> dst [[texture(0)]],texture2d<float,access::read> src [[texture(1)]],
                 texture2d<float,access::sample> floating [[texture(2)]],texture2d<float,access::read> mask [[texture(3)]],
                 constant int4 &origin [[buffer(0)]],constant Warp &w [[buffer(1)]],constant int4 &maskMapping [[buffer(3)]], uint2 p [[thread_position_in_grid]]) {
    if (p.x >= dst.get_width() || p.y >= dst.get_height()) return;
    int2 doc=int2(p)+origin.xy;
    int gray = w.sampleOriginAndPass.w;
    float4 exterior = gray > 0 ? float4(float3((gray-1)/255.f),1.f) : float4(0);
    if(any(doc>=origin.zw)) {dst.write(exterior,p);return;}
    float4 base=src.read(p);
    if(all(doc>=w.source.xy)&&all(doc<w.source.zw))
        base=mix(base,exterior,selectedCoverage(mask, maskMapping, doc));
    int pass=w.sampleOriginAndPass.z;
    if(pass==0) {dst.write(base,p);return;}
    float3 pos=float3(float2(doc)+.5f,1);
    float2 q=float2(dot(pos,w.invX.xyz),dot(pos,w.invY.xyz))-float2(w.source.xy);
    if(pass==2 && (any(q<float2(w.core.xy-w.source.xy)-.5f) || any(q>float2(w.core.zw-w.source.xy)+.5f)))return;
    constexpr sampler samp(coord::pixel,address::clamp_to_zero,filter::linear);
    float4 f=floating.sample(samp,q-float2(w.sampleOriginAndPass.xy-w.source.xy));
    dst.write(base*(1-f.a)+f,p);
}
struct Viewport { float4 box; float4 view; float4 uv; float4 rowX; float4 rowY; };
// Accumulate box-filtered tile contributions relative to the uniform document background.
// Output pixels that straddle tiles receive the area-weighted contribution from both sides.
kernel void thumbnailGround(texture2d<float, access::write> out [[texture(0)]],
                            texture2d<float, access::read> ground [[texture(1)]], uint2 p [[thread_position_in_grid]]) {
    if (p.x >= out.get_width() || p.y >= out.get_height()) return;
    out.write(ground.read(uint2(0)), p);
}
kernel void thumbnailTile(texture2d<float, access::read_write> out [[texture(0)]],
                          texture2d<float, access::read> tile [[texture(1)]],
                          texture2d<float, access::read> ground [[texture(2)]],
                          constant uint4 &region [[buffer(0)]], constant float2 &scale [[buffer(1)]],
                          uint2 local [[thread_position_in_grid]]) {
    uint2 p = region.zw + local;
    if (p.x >= out.get_width() || p.y >= out.get_height()) return;
    float2 lo = max(float2(0), float2(p) * scale - float2(region.xy));
    float2 hi = min(float2(tile.get_width(), tile.get_height()), float2(p + 1) * scale - float2(region.xy));
    if (any(hi <= lo)) return;
    float4 sum = float4(0);
    for (uint y = uint(lo.y); y < uint(ceil(hi.y)); ++y) {
        float dy = min(hi.y, float(y + 1)) - max(lo.y, float(y));
        for (uint x = uint(lo.x); x < uint(ceil(hi.x)); ++x) {
            float dx = min(hi.x, float(x + 1)) - max(lo.x, float(x));
            sum += tile.read(uint2(x, y)) * (dx * dy);
        }
    }
    float2 extent = hi - lo;
    float4 delta = sum - ground.read(uint2(0)) * (extent.x * extent.y);
    out.write(out.read(p) + delta / (scale.x * scale.y), p);
}
kernel void thumbnailResolve(texture2d<float, access::write> out [[texture(0)]],
                             texture2d<float, access::read> sums [[texture(1)]], uint2 p [[thread_position_in_grid]]) {
    if (p.x >= out.get_width() || p.y >= out.get_height()) return;
    out.write(sums.read(p), p);
}
struct Vertex {float4 position [[position]]; float2 uv;};
vertex Vertex canvasQuad(uint id [[vertex_id]],constant Viewport &u [[buffer(0)]]) {
    float2 corner=float2(id&1,id>>1);
    float2 doc=u.box.xy+corner*u.box.zw;
    float3 d3=float3(doc,1.0f);
    float2 p=float2(dot(d3,u.rowX.xyz),dot(d3,u.rowY.xyz))/u.view.xy;
    return {float4(p.x*2-1,1-p.y*2,0,1),u.uv.xy+corner*u.uv.zw};
}
fragment float4 displayTile(Vertex v [[stage_in]],texture2d<float> src [[texture(0)]],constant float4 &options [[buffer(0)]]) {
    constexpr sampler sam(coord::normalized,address::clamp_to_edge,filter::linear);
    float4 c=src.sample(sam,v.uv); if(options.x==0)return c;
    float checker=fmod(floor(v.position.x/options.y)+floor(v.position.y/options.y),2.f);
    return float4(c.rgb+(1-c.a)*mix(.66f,.80f,checker),1);
}
inline float edgeCoverage(texture2d<float, access::read> mask, int4 mapping, int2 canvas, float2 point) {
    int2 pixel = int2(floor(point));
    if (any(pixel < 0) || any(pixel >= canvas)) return 0;
    return selectedCoverage(mask, mapping, pixel);
}
fragment float4 selectionEdge(Vertex v [[stage_in]], texture2d<float, access::read> mask [[texture(0)]],
                              constant float4 &opt [[buffer(0)]], constant int4 &mapping [[buffer(1)]],
                              constant int2 &canvas [[buffer(2)]]) {
    float2 dx = float2(opt.x, 0), dy = float2(0, opt.y);
    float c = edgeCoverage(mask, mapping, canvas, v.uv);
    if (c < .01f) discard_fragment();
    if (min(min(edgeCoverage(mask, mapping, canvas, v.uv+dx), edgeCoverage(mask, mapping, canvas, v.uv-dx)),
            min(edgeCoverage(mask, mapping, canvas, v.uv+dy), edgeCoverage(mask, mapping, canvas, v.uv-dy))) >= c-.01f)
        discard_fragment();
    float dash=step(.5f,fract((v.position.x+v.position.y)/opt.z+opt.w));
    return float4(float3(dash),1);
}

kernel void applyLayerMask(texture2d<float,access::write> out [[texture(0)]],
                           texture2d<float,access::read> color [[texture(1)]],
                           texture2d<float,access::read> mask [[texture(2)]], uint2 p [[thread_position_in_grid]]) {
    if (p.x < out.get_width() && p.y < out.get_height()) out.write(color.read(p) * mask.read(p).r, p);
}

kernel void invertLayerMask(texture2d<float,access::write> out [[texture(0)]],
                            texture2d<float,access::read> mask [[texture(1)]], uint2 p [[thread_position_in_grid]]) {
    if (p.x < out.get_width() && p.y < out.get_height()) out.write(float4(float3(1.f - mask.read(p).r), 1.f), p);
}

kernel void pasteLayerMask(texture2d<float,access::write> out [[texture(0)]],
                           texture2d<float,access::read> old [[texture(1)]],
                           texture2d<float,access::read> paste [[texture(2)]],
                           texture2d<float,access::read> selection [[texture(3)]],
                           constant int2 &origin [[buffer(0)]], constant int4 &mapping [[buffer(3)]],
                           uint2 p [[thread_position_in_grid]]) {
    if (p.x >= out.get_width() || p.y >= out.get_height()) return;
    float coverage = selectedCoverage(selection, mapping, origin + int2(p));
    float4 ink = paste.read(p);
    float gray = dot(ink.rgb, float3(.2126f,.7152f,.0722f)) * coverage + old.read(p).r * (1 - ink.a * coverage);
    out.write(float4(float3(gray), 1), p);
}

// Sparse, immutable source tiles are addressed in document coordinates, including
// all sixteen taps of the Catmull-Rom reconstruction at a tile or canvas edge.
struct LiquifyTile { texture2d<float, access::read> pixels; };

inline float4 liquifyTexel(device const LiquifyTile *source, int2 p, uint4 geometry) {
    uint2 pixel = uint2(clamp(p, int2(0), int2(geometry.xy) - 1));
    uint side = geometry.z;
    uint columns = (geometry.x + side - 1) / side;
    return source[pixel.y / side * columns + pixel.x / side].pixels.read(pixel % side);
}

inline float4 cubicWeights(float t) {
    float t2 = t*t, t3 = t2*t;
    return float4(-0.5f*t + t2 - 0.5f*t3, 1.f - 2.5f*t2 + 1.5f*t3,
                  0.5f*t + 2.f*t2 - 1.5f*t3, -0.5f*t2 + 0.5f*t3);
}

inline float4 liquifyColor(device const LiquifyTile *source, float2 at, uint4 geometry) {
    int2 base = int2(floor(at));
    float4 wx = cubicWeights(fract(at.x)), wy = cubicWeights(fract(at.y));
    float4 result = 0, low = 1, high = 0;
    for (int y = 0; y < 4; ++y) {
        float4 row = 0;
        for (int x = 0; x < 4; ++x) {
            float4 texel = liquifyTexel(source, base + int2(x-1, y-1), geometry);
            row += wx[x] * texel;
            if ((x == 1 || x == 2) && (y == 1 || y == 2)) {
                low = min(low, texel);
                high = max(high, texel);
            }
        }
        result += wy[y] * row;
    }
    // Limit cubic overshoot to the local range so an ink edge cannot acquire a bright rim.
    result = clamp(result, low, high);
    result.rgb = clamp(result.rgb, 0.f, result.a);
    return result;
}

kernel void liquifyPixels(texture2d<float, access::write> dst [[texture(0)]],
                          texture2d<float, access::write> field [[texture(1)]],
                          texture2d<float, access::read> previous [[texture(2)]],
                          texture2d<float, access::read> selection [[texture(3)]],
                          constant Region &region [[buffer(0)]], constant uint4 &geometry [[buffer(1)]],
                          constant float4 &settings [[buffer(2)]], constant int4 &maskMapping [[buffer(3)]],
                          device const LiquifyTile *source [[buffer(4)]], constant float4 &dab [[buffer(5)]],
                          uint2 tid [[thread_position_in_grid]]) {
    if (any(tid >= region.area.zw)) return;
    uint2 local = tid + region.area.xy;
    int2 pixel = int2(local) + region.origin.xy;
    float2 center = float2(pixel) + 0.5f, q = center;
    int mode = int(settings.y);
    float2 v = q - dab.xy;
    float u = dot(v,v) * settings.x;
    if (u < 1.f) {
        float weight = (1.f-u)*(1.f-u)*(1.f+2.f*u);
        if (mode == 0) {
            q -= dab.zw * weight;
        } else if (mode <= 2) {
            q = dab.xy + v * exp((mode == 1 ? -1.f : 1.f) * dab.z * weight);
        } else {
            // Canvas y increases downward. Backtrace by the opposite visual angle.
            float angle = (mode == 3 ? -1.5f : 1.5f) * dab.z * weight;
            float c, s = sincos(angle, c);
            q = dab.xy + float2(c*v.x-s*v.y, s*v.x+c*v.y);
        }
    }
    bool displaced = any(q != center);
    if (!displaced && !(geometry.w & 2u)) return;
    q = clamp(q - 0.5f, float2(0), float2(geometry.xy) - 1.f);
    if (settings.w != 0.f) {
        float2 uv = q - float2(region.origin.zw);
        int2 base = int2(floor(uv)), hi = int2(previous.get_width(), previous.get_height()) - 1;
        uint2 lo = uint2(clamp(base, int2(0), hi)), up = uint2(clamp(base+1, int2(0), hi));
        float2 a = mix(previous.read(lo).rg, previous.read(uint2(up.x,lo.y)).rg, fract(uv.x));
        float2 b = mix(previous.read(uint2(lo.x,up.y)).rg, previous.read(up).rg, fract(uv.x));
        q += mix(a, b, fract(uv.y));
    }
    if (displaced && (geometry.w & 1u)) field.write(float4(q-float2(pixel), 0, 0), local);
    float coverage = selectedCoverage(selection, maskMapping, pixel);
    if (coverage == 0.f) return;
    float4 color = liquifyColor(source, q, geometry);
    float4 base = liquifyTexel(source, pixel, geometry);
    if (settings.z != 0.f)
        color = color.a > 0.f ? float4(color.rgb * (base.a / color.a), base.a) : base;
    color = mix(base, color, coverage);
    dst.write(color, local);
}


kernel void compareLiquifyTile(texture2d<float, access::read> original [[texture(0)]],
                               texture2d<float, access::read> current [[texture(1)]],
                               device atomic_uint &changed [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    if (p.x >= current.get_width() || p.y >= current.get_height()) return;
    if (simd_any(any(original.read(p) != current.read(p))) && simd_is_first())
        atomic_store_explicit(&changed, 1u, memory_order_relaxed);
}
