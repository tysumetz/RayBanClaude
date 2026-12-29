/// The look of the orb: three translucent veils cut from the official J.A.R.V.I.S. image, each drifting in its own current.
/// Compiled on the device at the first start (Metal source as text), so building the app needs no extra tools.
enum OrbShader {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    #define vec2 float2
    #define vec3 float3
    #define vec4 float4
    #define VEIL texture2d<float> orb, sampler smp
    struct Uniforms { float time, drift, level, swirl, sweep, pulse, muted, dark; };
    struct Corner { float4 position [[position]]; float2 point; };
    vertex Corner orbVertex(uint id [[vertex_id]]) {
      float2 p = float2((id << 1) & 2, id & 2);
      Corner out; out.position = float4(p * 2.0 - 1.0, 0, 1); out.point = float2(p.x * 2.0 - 1.0, 1.0 - p.y * 2.0) * 1.12;
      return out;
    }
    // Whole numbers on purpose: with fractions the graphics chip rounds neighbouring tiles differently → blocky lines
    static float hash(int2 p){ uint n=uint(p.x)*1597334677u^uint(p.y)*3812015801u; n=(n^(n>>15))*2246822519u; n^=n>>13; return float(n&0xffffu)/65535.0; }
    static float noise(vec2 p){ vec2 c=floor(p),f=p-c; int2 i=int2(c); f=f*f*(3.0-2.0*f);
      return mix(mix(hash(i),hash(i+int2(1,0)),f.x),mix(hash(i+int2(0,1)),hash(i+int2(1,1)),f.x),f.y); }
    static float potential(vec2 p,float t){ return noise(p*1.7+vec2(t*0.13,-t*0.09))+0.5*noise(p*3.1+vec2(-t*0.11,t*0.17)); }
    static vec2 curl(vec2 p,float t){ float e=0.02; 
      float a=potential(p+vec2(0,e),t)-potential(p-vec2(0,e),t); float b=potential(p+vec2(e,0),t)-potential(p-vec2(e,0),t);
      return vec2(a,-b)/(2.0*e); }
    static vec4 tex(VEIL, vec2 p){ vec2 uv=p*0.5+0.5; vec4 c=orb.sample(smp,uv); return c; }
    // Endless flow: two copies drift along and fade into each other, so nothing ever stretches out
    static vec4 flow(VEIL, vec2 p,vec2 v,float t,float rate){ 
      float a=fract(t*rate), b=fract(t*rate+0.5); float w=abs(a*2.0-1.0);
      return mix(tex(orb,smp,p-v*(a-0.5)),tex(orb,smp,p-v*(b-0.5)),w); }
    static vec4 orbColor(VEIL, vec2 p,float time,float drift,float level,float swirl,float sweep,float pulse,float muted,float dark){
      float r=length(p); float ang=atan2(p.y,p.x);
      float body=smoothstep(1.05,0.2,r);
      // breathing, and an outline that answers the voice
      float edge=noise(vec2(cos(ang),sin(ang))*1.6+vec2(time*0.7,-time*0.5))-0.5;
      p/=1.0+0.018*sin(time*0.9)+0.07*level+level*edge*0.22+0.05*pulse;
      vec2 tangent=vec2(-p.y,p.x); 
      // three veils with their own currents
      vec2 c1=curl(p,drift)*0.085, c2=curl(p*1.3+4.0,drift*1.2+7.0)*0.10, c3=curl(p*0.8-3.0,drift*0.8+13.0)*0.12;
      vec2 pull=(tangent*0.55-p*0.22)*swirl*body;
      float k=1.0+level*0.8;
      vec4 a=flow(orb,smp,p+c1*0.35,c1*k+pull,drift,0.16);
      vec4 b=flow(orb,smp,p*1.015+c2*0.4,c2*k+pull*1.25+tangent*0.03,drift+0.37,0.13);
      vec4 c=flow(orb,smp,p*0.985+c3*0.4,c3*k+pull*0.8-tangent*0.03,drift+0.71,0.11);
      float m1=smoothstep(0.32,0.68,noise(p*1.5+vec2(drift*0.10,drift*0.07)));
      float m2=smoothstep(0.34,0.70,noise(p*1.4+vec2(-drift*0.08,drift*0.11)+9.0));
      vec4 o=mix(mix(a,b,m1*0.75),c,m2*0.65);
      vec3 col=o.a>0.001?o.rgb/o.a:vec3(1.0);
      float lum=dot(col,vec3(0.3,0.5,0.2));
      // folds catch the light
      float fold=smoothstep(0.62,0.98,lum);
      float wander=0.5+0.5*sin(ang*2.0+time*0.5+noise(p*2.0+time*0.1)*4.0);
      col+=vec3(0.05,0.10,0.12)*fold*wander*0.6*o.a;
      // searching: a light travels through the layers
      float d=ang-time*2.4; float beam=pow(0.5+0.5*cos(d+r*2.5),10.0);
      col=mix(col,mix(col*1.05+vec3(0.08,0.22,0.20),vec3(0.75,1.0,1.0),fold*0.6),beam*sweep*0.8*o.a);
      // speaking: glow from the middle
      col=mix(col,vec3(1.0),level*0.30*smoothstep(0.55,0.0,length(p-vec2(0.02,-0.03))));
      // success: cyan ripple
      float ring=exp(-pow((r-(1.0-pulse)*1.1)/0.16,2.0))*pulse;
      col=mix(col,vec3(0.28,0.90,0.96),ring*0.65);
      // on a dark background the outer veils are blue glass, not white paper
      col=mix(col,col*vec3(0.42,0.72,1.0),dark*smoothstep(0.45,0.95,r)*smoothstep(0.55,0.95,lum)*0.85);
      // offline: soft, muted blue
      float grey=dot(col,vec3(0.3,0.55,0.15)); col=mix(col,mix(vec3(0.50,0.64,0.82),vec3(0.90,0.95,1.0),smoothstep(0.35,0.98,grey)),muted*0.85);
      float alpha=o.a*mix(1.0,0.8,muted)*mix(1.0,1.0-0.55*smoothstep(0.6,1.0,r),dark);
      return vec4(clamp(col,0.0,1.0)*alpha,alpha);
    }
    fragment float4 orbFragment(Corner in [[stage_in]], constant Uniforms &u [[buffer(0)]], texture2d<float> orb [[texture(0)]]) {
      constexpr sampler smp(filter::linear, address::clamp_to_edge);
      return orbColor(orb, smp, in.point, u.time, u.drift, u.level, u.swirl, u.sweep, u.pulse, u.muted, u.dark);
    }
    """
}
