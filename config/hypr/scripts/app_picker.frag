#version 330 core

// Tide. Screen pixels, the cover-cropped artwork and the uncropped
// crescent have separate transforms. The latter is also used for hit testing.
uniform sampler2D art, icons, labels;
uniform vec2 viewport, origin;
uniform float time, px, opened, closed, travel, kick, titleOffset, titleWidth;
uniform bool hasArt, darkBackdrop;
uniform int count;
uniform vec4 lenses[8];  // centre.xy, radius, focus
uniform vec4 optics[8];  // opacity, tension, texture row, running
layout(location=0) out vec4 result;
const float TAU = 6.28318530718;
const vec2 stage = vec2(1568,882);
float t;
float sat(float v){return clamp(v,0.,1.);}
float sq(float a){return a*a;}
float bell(float s){return exp(-s*s);}
float spot(vec2 d,vec2 size){d/=size; return exp(-dot(d,d));}
float ramp(float a,float b,float x){float u=sat((x-a)/(b-a));return u*u*(3.-2.*u);}
vec3 photo(vec2 p,float lod){return textureLod(art,p/stage,lod).rgb;}
float luma(vec3 x){return dot(x,vec3(.2126,.7152,.0722));}
// All positions trace the original illustration, not the screenshot's crops or widgets.
float farWave(float x){
    return 266. - .098*x - 20.*sin(x*.005+1.1) + 10.*sin(x*.009+1.5) + 42.*ramp(1260.,1568.,x);
}
float nearWave(float x){
    return 645. + 19.*sin(.004*x-.55) + 23.*sin(.006*x+2.6) - 117.*ramp(910.,1540.,x);
}
float droplet(vec2 p, vec2 c, vec2 s){return ramp(1.48,.78,length((p-c)/s));}
vec2 current(vec2 p){
    float x=p.x, y=p.y;
    float f=y-farWave(x), n=y-nearWave(x);
    float a=bell(f/77.0), b=ramp(-36.,58.,n);
    float swell=x*.011+sin(y*.019+t)*.55;
    vec2 high=vec2(8.7*sin(swell-2.*t+.014*y)+4.2*cos(x*.019+t+f*.039)+2.25*sin(.054*x+.092*y-3.*t),
              8.4*sin(.009*x-t+.3*cos(x*.021+2.*t))+3.9*cos(x*.020+2.*t+.014*f)+1.55*sin(.039*x+.065*f-3.*t));
    vec2 low=vec2(15.*cos(.009*x+.013*n+t)+7.3*sin(x*.016-.043*y-2.*t)+2.8*cos(.066*n-3.*t+.026*x),
                   11.2*sin(x*.008-2.*t+.006*n)+5.7*cos(.017*x+t-.019*n)+1.7*sin(x*.028-3.*t+.059*n));
    vec2 d=a*high+b*low;
    // Advect only the free ends of the hair. The bridge of the nose, eyelids and irises stay fixed.
    float hair=ramp(615.,92.,x)*ramp(266.,470.,y)*ramp(746.,584.,y);
    float fringe=ramp(1207.,1518.,x)*ramp(206.,377.,y)*ramp(630.,489.,y);
    d+=hair*vec2(4.3*sin(y*.021+t+.006*x),5.0*sin(.007*x+y*.006-2.*t)+2.85*cos(.025*y+t));
    d+=fringe*vec2(4.7*cos(.018*x+.01*y-t),2.6*sin(.013*x+.022*y+2.*t));
    d+=spot(p-vec2(546,526),vec2(71,97))*vec2(2.6*sin(.013*y+t),2.55*cos(t+.007*y));
    d+=spot(p-vec2(899,540),vec2(79,98))*vec2(1.8*sin(.008*y+t),2.1*cos(t+.012*y));
    d+=droplet(p,vec2(121,452),vec2(85,106))*vec2(3.5*sin(t+1.),10.*sin(t-.46)+2.7*sin(2.*t));
    d+=droplet(p,vec2(1279,383),vec2(37,44))*vec2(2.*sin(t),6.2*cos(2.*t));
    d+=droplet(p,vec2(957,604),vec2(29,38))*vec2(2.5*sin(t),6.7*cos(t-.26));
    d+=droplet(p,vec2(458,511),vec2(27,30))*vec2(2.1*cos(2.*t),5.8*sin(t));
    d+=droplet(p,vec2(85,81),vec2(38,42))*vec2(3.3*sin(t),5.4*sin(2.*t+.55));
    // Keep borders fully covered at every phase, including when downsizing.
    d*=smoothstep(vec2(3.),vec2(86.,60.),min(p,stage-p));
    return d;
}
// Wayland surfaces use premultiplied alpha.
vec4 ink=vec4(0.);
void over(vec3 color, float a){a=sat(a); ink=vec4(clamp(color,0.,1.)*a,a)+ink*(1.-a);}
float hash1(float x){vec3 r=fract(vec3(x)*vec3(.1031,.1030,.0973));r+=dot(r,r.yzx+33.33);return fract((r.x+r.y)*r.z);}
mat2 rot(float a){return mat2(cos(a),-sin(a),sin(a),cos(a));}

// Moving paint: long glints broken up by the two water surfaces, tiny pools of skylight, air.
void bead(vec2 q,float r,float a){
    vec2 u=(rot(.35*sin(q.x*.008-t))*q)/vec2(r,r*1.082);
    float d=length(u);
    if (d>1.3) return;
    float aa=.48/r;
    float edge=ramp(1.+aa,1.-aa,d);
    float spec=spot(u-vec2(.34,-.6),vec2(.31,.17));
    float back=spot(u+vec2(.32,-.64),vec2(.44,.135));
    float rim=bell((d-.84)/(.12+aa*.65));
    float arc=rim*(.25+.75*sq(u.y));
    over(vec3(.10,.10,.26),edge*a*.44);
    over(vec3(.67,.87,1.),a*edge*(.19+arc*.87));
    over(vec3(1.,.96,.97),a*edge*(1.9*back+2.45*spec+arc*.4));
}
void flare(vec2 q,float brightness,float size){
    q=rot(-.17)*q/size;
    float wide=spot(q,vec2(24,7));
    float blade=bell(q.y/1.26)*bell(q.x/30.);
    over(vec3(1.,.85,.88),brightness*(wide*.44+.38*blade));
    over(vec3(1.,.995,.93),brightness*(.94*spot(q,vec2(9,2.4))+.83*spot(q,vec2(2.1,4.0))));
}
void water(vec2 p){
    vec2 v=p+current(p);
    vec3 plate=photo(v,0.);
    ink=vec4(plate,1.);
    float x=v.x, y=v.y;
    float top=y-farWave(x), bot=y-nearWave(x);
    float sea=bell(top/61.)+ramp(-16.,56.,bot);
    float value=luma(plate);
    float ray=x+.54*y+24.*sin(.021*y+2.*t)+12.*sin(x*.034-t)+60.*sin(.004*x+t);
    // Caustics are long and broken like the brushwork. No full-frame exposure shift.
    float strip=sin(.019*ray+2.*t)+.56*sin(.042*ray-t)+.32*sin(.086*ray+3.*t);
    float wet=ramp(-35.,42.,top)*ramp(45.,-44.,bot);
    float edge=ramp(655.,226.,x)+ramp(1142.,1413.,x);
    float sun=wet*(.02+.83*edge+.32*bell((top-50.)/77.));
    float prism=bell((strip-.47)/.32);
    over(vec3(.55,.93,1.),(.066*prism+.044*max(strip,0.))*sun);
    float mirror=sin(.017*x+.037*y+t)+.36*cos(.021*x-.112*y-2.*t)+.18*sin(.068*x+.09*y+3.*t);
    float light=sea*(.36+.64*ramp(.28,.92,value));
    over(vec3(.99,.88,.92),(.12*bell((mirror-.7)/.24)+.07*ramp(.36,1.23,mirror))*light);
    over(vec3(.09,.18,.38),.082*sea*ramp(-.28,-1.35,mirror));
    // The pair of irises catch the same narrow reflection but the eyelashes stay untouched.
    vec2 le=rot(.16)*(v-vec2(719.,402.));
    vec2 re=rot(-.655)*(v-vec2(1102.,457.));
    float mask=max(spot(le,vec2(49.,37.)),spot(re,vec2(46.,23.)))*ramp(.0,.105,plate.g-plate.r);
    float iris=ramp(0.,.97,cos(t*2.-.005*x));
    float shimmer=bell((y-.14*x+12.*sin(.036*x+t)-294.-21.*sin(t*2.)) / 5.);
    over(vec3(.36,.97,1.),mask*(.028+.27*iris+.37*shimmer));
    over(vec3(1.,.38,.49),(.055+.144*sq(sin(t+.12)))*(spot(v-vec2(717,397),vec2(14,17))+spot(re+vec2(13,6),vec2(17,9))));
    // Fixed contact points remain registered to the moving painting. Different phases, never a strobe.
    flare(v-vec2(680.,272.),.88*pow(max(0.,cos(2.*t-.35)),9.),.83);
    flare(v-vec2(940.,209.),.78*pow(max(0.,cos(t-2.25)),12.),1.24);
    flare(v-vec2(1377.,188.),.65*pow(max(0.,cos(t-2.97)),12.),1.1);
    flare(v-vec2(586.,633.),.68*pow(max(0.,cos(2.*t+1.38)),12.),.93);
    flare(v-vec2(1115.,748.),.92*pow(max(0.,cos(2.*t-2.47)),8.),1.87);
    flare(v-vec2(119.,399.),.58*pow(max(0.,cos(t-3.)),14.),.83);
    flare(v-vec2(762.,416.),.76*pow(max(0.,cos(t-3.75)),21.),.48);
    flare(v-vec2(1122.,465.),.61*pow(max(0.,cos(t-3.94)),22.),.37);
    // Clusters, not uniformly distributed snow. Fade to zero before particles wrap.
    const vec2 source[6]=vec2[](vec2(205,605),vec2(462,633),vec2(942,671),vec2(1299,571),vec2(64,532),vec2(1431,514));
    for(int k=0;k<6;k++){
        vec2 s=source[k]; if (abs(p.x-s.x)>112. || p.y>s.y+35. || p.y<farWave(s.x)-10.) continue;
        for(int j=0;j<6;j++){
            float i=float(k*11+j+3);
            float seed=hash1(i);
            float life=fract(time/8.+hash1(i*14.77));
            float y0=s.y, y1=farWave(s.x)+26.;
            float h=mix(y0,y1,life);
            float drift=13.*sin(life*7.+i)+9.*cos(life*12.+seed*21.)+18.*sin(t+i*.39);
            vec2 q=p-vec2(s.x+45.*(seed-.5)+drift,h);
            float r=(j==0?7.3:j<3?3.7:1.55)*(.58+.84*hash1(i*7.7))*(1.+.21*sin(t*3.+i));
            float a=ramp(.015,.16,life)*ramp(.987,.81,life)*(.38+.45*seed);
            if (j<3) bead(q,r,a); else over(vec3(.95,.983,1.),spot(q,vec2(r*.85,r*1.13))*a);
        }
    }
}
const vec3 pearl=vec3(1.,.98,.96), rose=vec3(1.,.60,.70), ice=vec3(.59,.91,1.);
const vec2 focus=vec2(134.,452.), radii=vec2(349.,287.);
float show(float delay){
    return ramp(delay,delay+.29,opened)*ramp(.55-delay,.18-delay,closed);
}
vec2 pos(float a){return focus+radii*vec2(1.-cos(a),sin(a));}
vec4 mark(vec2 uv,int index,float scale){
    if(any(greaterThan(abs(uv),vec2(.5))))return vec4(0.);
    vec2 at=(uv+vec2(.5,.5+float(index)))/vec2(1.,8.);
    return textureLod(icons,at,max(0.,log2(float(textureSize(icons,0).x)*px/scale)));
}
void gem(vec2 q,float radius,float k){
    if(abs(q.x)+abs(q.y)>radius*2.7)return;
    q=rot(.09)*q/radius;
    float r=length(q);
    float plus=pow(abs(q.x),.62)+pow(.76*abs(q.y),.62);
    over(rose,.59*k*bell(r*1.95));
    over(pearl,k*ramp(1.09,.87,plus));
}
void dropletUI(vec2 d,float r,float a){
    if (r<.4 || length(d)>r*1.5)return;
    vec2 v=rot(.52)*d/vec2(r,r*1.09);
    float h=length(v), aa=.51/r;
    float mask=a*ramp(1.+aa,1.-aa,h);
    over(vec3(.103,.13,.24),.4*mask);
    over(mix(ice,rose,.35+.35*v.y),mask*(.3+.59*bell((h-.8)/(.17+aa))));
    over(pearl,mask*(2.1*spot(v-vec2(.1,-.60),vec2(.46,.19))+.88*spot(v+vec2(.1,-.73),vec2(.51,.21))));
}
void wake(vec2 p,float amount,float travel){
    vec2 q=(p-focus)/radii-vec2(1.,0.);
    float a=atan(q.y,-q.x), s=abs(a);
    float e=amount*ramp(1.60,1.22,s)*ramp(.25,.55,s);
    float h=(length(q)-1.)*310.;
    if(e<.001 || abs(h)>100.) return;
    float w=8.*sin(4.2*a+2.*t)+3.6*sin(a*13.-t*.8);
    float drift=sin(a*8.+5.*t+travel*2.7);
    vec3 hue=mix(ice,rose,ramp(-.9,.85,a));
    float silk=bell((h-w)/1.01)*(.42+.33*drift)+.24*bell((h-1.6*w-4.)/.57);
    over(mix(hue,pearl,.55),e*silk);
    over(hue,e*.24*bell((h-w)/4.3));
    over(hue,e*.31*bell((h+24.+9.*sin(a*4.+t))/.75)*sq(sin(4.*a+2.*t)));
    for(int k=0;k<25;k++){
        float id=float(k)*1.31+2.35;
        float aa=(hash1(id)>.5?1.:-1.)*(.25+1.23*hash1(id+4.));
        aa+=.014*sin(t*3.+id*1.75)-.035*travel;
        if(abs(a-aa)>.09)continue;
        vec2 center=pos(aa)+vec2(-cos(aa),sin(aa))*(33.*sin(2.1*id)+8.7*sin(id+t*2.));
        dropletUI(p-center,1.+5.7*pow(hash1(id*1.46),3.),amount*(.54+.32*hash1(4.*id)));
    }
}
void orb(vec2 p,vec2 c,float r,float k,float alpha,int id,float impulse){
    if(alpha<.001||r<.01)return;
    vec2 q=(p-c)/r;
    if(dot(q,q)>3.)return;
    float phase=float(id)*2.4;
    // Imperfect air/water boundary, rounded at rest, briefly stretches with the current.
    float angle=atan(q.y,q.x);
    float tension=.011+.029*impulse;
    float warp=1.+tension*sin(angle*3.+phase+2.*t)+tension*.57*cos(5.*angle-phase-t);
    q/=vec2(1.-impulse*.055,1.+impulse*.092)*warp;
    float d=length(q),aa=.66/r;
    vec2 n=q/max(.001,d);
    float facing=dot(n,vec2(.61,-.79)),rim=pow(sat(d),4.);
    float edge=ramp(1.+aa,1.-aa,d);
    float gap=max(d-1.,0.);
    float intensity=.66+.34*k;
    vec3 halo=mix(ice,rose,sat(.24+.54*n.x+.34*n.y));
    over(vec3(.051,.059,.14),.58*alpha*bell(length(q-vec2(.05,.13))*.92));
    over(halo,alpha*intensity*bell(gap/.125)*(.19+.23*sq(facing)));
    over(pearl,alpha*k*bell((d-1.091)/.009)*ramp(.68,.96,sin(angle*2.8+t*2.))*.66);
    if(d>1.+aa)return;
    float halfZ=sqrt(max(0.,1.-d*d));
    // Bend two views of the original scene through the meniscus; most detail sits near its edge.
    vec2 at=c+r*q*(.49+.74*(1.-halfZ))-.5*r*vec2(.04,-.23);
    vec3 base=photo(at+current(at),2.65-.95*rim);
    vec2 reflection=c+vec2(-n.x,n.y)*r*(.42+.59*halfZ)+vec2(81.,-194.);
    vec3 sky=photo(reflection,2.1);
    float glow=spot(q-vec2(.24,-.56),vec2(1.,.52));
    float under=spot(q-vec2(-.21,.69),vec2(.8,.33));
    vec3 deep=mix(vec3(.067,.098,.196),vec3(.20,.117,.23),k);
    vec3 col=mix(deep,base,.25+.29*rim)+.13*sky*glow;
    col+=mix(vec3(.055,.185,.30),vec3(.44,.082,.135),k)*under;
    col=mix(col,sky,.29*rim);
    col*=1.-.37*bell((d-.84)/.091);
    // Secondary water rings and reflected arcs: opposite sky and sunlight.
    float coldArc=ramp(.22,1.,-facing);
    float brightArc=ramp(-.16,1.,facing);
    col+=rose*k*spot(q-vec2(.52,.46),vec2(.44,.54))*.2;
    col+=mix(ice,rose,k*.53)*(.11+.49*coldArc+.31*brightArc)*bell((d-.928)/.036);
    col+=ice*.50*bell((d-.79+.042*sin(3.*angle+t))/.021)*coldArc;
    col+=vec3(1.,.65,.53)*bell((d-.98)/.018)*(.21+.46*brightArc);
    col+=pearl*(.46+.47*brightArc)*bell((d-.989)/(.009+aa));
    col+=mix(ice,rose,k)*rim*.16;
    // Painted crescents, not a homogenous white stroke.
    vec2 z=rot(.62+.12*cos(t+phase))*q;
    float crest=spot(vec2(z.x+.13,z.y+.827-.55*sq(z.x)),vec2(.35,.063));
    float gleam=spot(vec2(z.x-.30,z.y+.822-.60*sq(z.x)),vec2(.073,.032));
    float lower=spot(vec2(z.x+.22,z.y-.885+.42*sq(z.x)),vec2(.32,.048));
    col+=pearl*(1.1*crest+gleam+lower*.91);
    col+=vec3(1.,.94,.97)*.47*spot(q-vec2(-.72,-.38),vec2(.025,.135));
    float dim=1.24+.022*k;
    vec4 shape=mark(q/dim,id,r*dim);
    float drop=mark((q-vec2(.0,.041))/dim,id,r*dim).a;
    col=mix(col,vec3(.088,.064,.148),.5*drop);
    // Unthemed XDG icons are often opaque, saturated tiles. Keep the
    // contrast of the artwork but light them with the same pearl as masks.
    float tone=luma(shape.rgb)/max(.001,shape.a);
    vec3 tint=mix(vec3(.79,.90,1.),pearl,.27+k*.73);
    vec3 enamel=mix(vec3(.14,.155,.255),tint,smoothstep(.01,.94,tone));
    col=mix(col,enamel*(1.-.12*max(0.,q.y)),shape.a*(.70+.30*tone));
    over(col,alpha*edge);
}

float label(vec2 p,float mip){
    if(p.x<0.||p.x>=384.||p.y<0.||p.y>=208.)return 0.;
    return textureLod(labels,p/vec2(384.,208.),mip).a;
}
void words(vec2 p,float a){
    if(a<.001)return;
    vec2 q=p-vec2(252.,375.);
    q.x+=17.*(1.-a);
    if(q.x< -12. || q.x>388. || q.y<0. || q.y>208.)return;
    float mip=max(0.,log2(2.*px));
    if(q.y<44. || q.y>135.){
        over(vec3(.07,.04,.16),a*.89*label(q-vec2(0.,1.4),mip+1.6));
        over(q.y<44.?vec3(1.,.89,.91):vec3(.86,.91,1.),a*label(q,mip));
        gem(q-vec2(15.,31.),6.6,a);
        return;
    }
    float blend=a*ramp(.55,.14,abs(titleOffset));
    vec2 at=q+vec2(0.,titleOffset*31.);
    at.x+=(1.-blend)*5.*sin(at.y*.17-9.*time);
    float y=at.y-116.;
    float ripple=sin(.068*at.x+1.35*y-2.*t)+.56*sin(y*.83+.017*at.x+t);
    vec2 mirror=vec2(at.x+3.8*ripple,108.-y*2.6+3.*ripple);
    float reflection=label(mirror,mip+1.)*ramp(18.,1.,y)*ramp(0.,2.,y);
    over(vec3(.98,.65,.76),blend*reflection*(.24+.12*ripple));
    float face=blend*ramp(43.,48.,at.y)*ramp(119.,111.,at.y);
    over(vec3(.045,.044,.121),face*.83*label(at-vec2(1.,2.8),mip+2.35));
    over(mix(pearl,vec3(1.,.84,.85),ramp(76.,127.,at.y)),face*label(at,mip));
    float x=(q.x-7.)/titleWidth;
    float w=q.y-118.5-1.3*sin(x*8.+2.*t)-1.5*sin(4.2*x-t);
    float sweep=ramp(-.1,.2,x)*ramp(1.05,.72,x);
    over(mix(rose,ice,x),a*sweep*.34*bell(w/.62));
}

void picker(vec2 p){
    float alpha=show(.13);
    float screen=show(.05)*ramp(683.,426.,p.x);
    float driver=length(p-focus);
    // Local density, not a desktop-sized scrim. The eyes are outside it.
    float ground=.42*spot(p-vec2(188,448),vec2(310,330))+.17*spot(p-vec2(233,256),vec2(271,228));
    float shade=spot(p-vec2(396,453),vec2(254,102));
    over(vec3(.042,.072,.16),screen*ground);
    over(vec3(.055,.033,.115),(.48*shade+.15*bell((p.y-448.)/69.)*ramp(645.,507.,p.x)+.21*spot(p-vec2(552.,460.),vec2(68.,50.)))*alpha*ramp(646.,573.,p.x));
    // An expanding disturbance carries focus out of the existing large air bubble.
    float u=sat(opened/.66), end=sat((closed-.18)/.64);
    float wave=1.-sq(1.-u), last=1.-sq(1.-end);
    for (int i=0;i<2;i++){
        float progress=i==0?wave:last;
        float amplitude=ramp(0.,.12,progress)*ramp(1.,.64,progress);
        float dist=driver-(55.+314.*progress);
        float line=bell(dist/8.)*amplitude;
        vec2 at=p+(p-focus)/max(driver,.01)*7.4*line;
        if(hasArt)over(photo(at+current(at),.2),line*.78);
        over(mix(rose,ice,ramp(353.,615.,p.y)),.32*amplitude*bell((dist-1.)/1.1));
    }
    // Broken reflections across the wave faces, following the two receding ends of the arc.
    if (p.x>124. && p.x<545. && abs(p.y-focus.y)>153.){
        vec2 v0=p+current(p);
        float dist0=p.y>focus.y?v0.y-nearWave(v0.x)-29.:v0.y-farWave(v0.x)+7.;
        float glint=bell((dist0+8.*sin(.033*v0.x+3.*t)+2.*cos(.107*p.x+t))/3.2);
        float path=bell((p.x-327.)/107.)*sq(sin(.037*v0.x+2.*t+.06*dist0));
        over(p.y>focus.y?rose:ice,alpha*path*(.57*glint+.15*bell(dist0/17.)));
    }
    if(count>1)wake(p,alpha,travel);
    for(int i=0;i<count;i++){
        vec2 c=lenses[i].xy;
        float r=lenses[i].z, k=lenses[i].w, fade=optics[i].x;
        if(abs(p.x-c.x)>1.75*r || abs(p.y-c.y)>1.75*r)continue;
        orb(p,c,r,k,fade,int(optics[i].z),optics[i].y);
        if(k>.3){
            gem(p-c-vec2(.686,-.673)*r,11.+8.*sq(cos(2.*t)),k*fade*.91);
            dropletUI(p-c-vec2(.99*r,-.53*r+3.*sin(2.*t)),.079*r,fade*k);
            dropletUI(p-c-vec2(-.66*r,.91*r+2.2*sin(2.*t+1.)),.049*r,fade*k);
        }
        if(optics[i].w>.5){
            float d=length(p-c-vec2(.71,.71)*r);
            over(vec3(.025,.08,.16),fade*ramp(6.6,5.4,d));
            over(vec3(.57,1.,.88),fade*ramp(4.7,3.8,d));
        }
    }
    words(p,show(.165));
}

void main(){
    t=time*TAU/8.;
    vec2 screen=vec2(gl_FragCoord.x,viewport.y-gl_FragCoord.y);
    if(hasArt){
        vec2 scale=stage/viewport;
        water(stage*.5+(screen-viewport*.5)*min(scale.x,scale.y));
        ink*=ramp(0.,.20,opened)*ramp(.74,.37,closed);
    }else if(darkBackdrop){
        ink=vec4(.129,.145,.169,1.);
    }
    vec2 p=(screen-origin)*px;
    if(p.x<700.)picker(p);
    if(!hasArt && !darkBackdrop)ink*=ramp(3.,96.,min(p.y,stage.y-p.y));
    result=ink;
}
