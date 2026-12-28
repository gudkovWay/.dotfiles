#version 330 core
// Rift. All positions are in the same 882-high space as Motion.rows().
uniform sampler2D art, icons, labels;
uniform float height, top, px, time, reveal, kick, titleWidth;
uniform bool portrait, searching, darkBackdrop;
uniform int count;
uniform vec4 rows[6];    // icon centre, signed travel from the headline, visibility
uniform vec2 entries[6]; // atlas slot, running
out vec4 result;

const vec3 pearl = vec3(1., .983, .949), foam = vec3(.742, .933, 1.);
const vec3 pink = vec3(1., .648, .713), abyss = vec3(.022, .035, .093);
float t;
vec4 ink = vec4(0.);

float ramp(float a, float b, float v) { return smoothstep(0., 1., (v-a)/(b-a)); }
float bell(float x) { return exp(-x*x); }
float spot(vec2 q) { return exp(-dot(q,q)); }
float hash(float n) { return fract(sin(n*43.27)*1756.983); }
void over(vec3 color, float a) {
    a = clamp(a, 0., 1.);
    ink = vec4(color, 1.)*a + ink*(1.-a);
}

// The middle of the water front leads the edges as it rolls in from the left.
float shore(float y) {
    float curve = 395. + 106.*bell((y-326.)/236.) - 47.*bell((y-792.)/141.)
                + 72.*bell((y-76.)/142.) + 26.*bell((y-517.)/97.);
    float wave = 5.2*sin(.014*y+2.*t) + 2.7*sin(.032*y-2.*t) + 1.17*sin(.080*y+3.*t);
    float lead = 147.*sin(reveal*3.14159265)*bell((y-412.)/202.);
    return mix(-156., curve+wave, reveal) + lead + 7.*kick*sin(.025*y-3.*t);
}

void bead(vec2 d, float r, float a) {
    if (abs(d.x)+abs(d.y) > 2.4*r) return;
    vec2 uv = mat2(.90, .435, -.435, .90)*d/vec2(r, r*1.1);
    float z = length(uv), aa = .64*px/r;
    vec3 glass = mix(abyss, pink, .13+.17*uv.y) + foam*.38*bell((z-.91)/(.06+aa));
    glass += pearl*(1.9*spot((uv-vec2(.1,-.61))/vec2(.46,.19))
                  + .98*spot((uv-vec2(-.21,.69))/vec2(.39,.17)));
    over(abyss, .43*a*bell(z/1.53));
    over(glass, a*ramp(1.+aa,1.-aa,z));
}

void water(vec2 p, float h, float inside) {
    float seam = sin(.11*p.y+2.*t) + .64*sin(.08*p.y-2.*t);
    float edge = bell((h-6.)/18.);
    vec3 light = mix(pink, foam, ramp(194.,649.,p.y));
    // Shadow falls outwards only. The desktop itself shows through the upper pane.
    over(abyss, .67*ramp(-71.,3.,h)*ramp(41.,0.,h));
    over(light, .31*edge);
    if (inside > 0.) {
        float bottom = ramp(290.,536.,p.y);
        float depth = ramp(305.,453.,p.y);
        float wall = ramp(334.,25.,p.x)*ramp(116.,345.,p.y);
        vec3 deep = vec3(.035,.065,.146);
        vec3 paint = deep;
        float opacity = .09 + .87*depth + .30*wall*(1.-depth);
        if (portrait) {
            // Fixed photographic scale through the eye and fringe; only stretch
            // the water below the cheek to carry its colour to the lower edge.
            vec2 uv = p;
            uv.y = min(p.y,341.) + 215.5*(1.-exp(-max(0.,p.y-341.)/207.));
            uv.x += 101.*(1.-reveal) + 2.8*sin(t-uv.y*.01)*ramp(334.,55.,p.x);
            uv.y += 1.6*sin(2.*t) + bottom*3.4*cos(.027*p.x+2.*t);
            uv += vec2(-26.+12.*sin(.029*p.y-2.*t)+4.*sin(.095*p.y+5.*t), 8.*seam)*edge;
            vec3 picture = textureLod(art, uv/vec2(576.,540.), max(0.,log2(px*2.667))+edge).rgb;
            float shade = .91*ramp(298.,461.,p.y)*ramp(982.,726.,p.y);
            paint = mix(picture, deep, shade);
            paint = mix(paint, vec3(.033,.044,.114), .59*wall);
            opacity = 1.;
        }
        // Low underwater caustics, a travelling shaft and suspended specks.
        float u = sin(.052*p.x+.042*p.y+1.93*sin(.034*p.x-2.*t)+2.*t);
        float v = cos(.042*p.x-.077*p.y+1.32*cos(.052*p.y+2.*t)+3.*t);
        float net = bell((u+.78*v-.93)/.092) + .65*bell((u+.78*v+.52)/.088);
        paint += vec3(.021,.071,.11)*net*bottom*(.5+.5*cos(.021*p.x+.009*p.y-2.*t));
        paint += pink*.078*spot((p-vec2(386,514))/vec2(166,230));
        paint += foam*.071*bell((p.x+.56*p.y+5.*seam-391.+39.*cos(t))/32.);
        paint += mix(pink,foam,.5+.5*sin(p.y*.025+t))*.35*bell((h-8.-3.*seam)/5.);
        over(paint, opacity*inside);
        if (bottom > .01) {
            vec2 cell = p/63.;
            float id = dot(floor(cell),vec2(7.21,17.41));
            float seed = hash(id+.7);
            vec2 d = 63.*(fract(cell)-.5) - 13.*sin(vec2(id+t,3.*id+2.*t));
            float a = (.26+.18*sin(id+3.*t))*inside*bottom;
            if (seed > .8) bead(d, 1.+4.*pow(seed,6.), a);
            else if (seed > .37) over(foam, a*spot(d/(.51+1.2*seed)));
        }
    }
    if (abs(h) < 70.) {
        float glint = .56+.42*sin(.047*p.y+3.*t);
        over(light, glint*.49*bell((h+4.*seam+5.)/1.05));
        over(pearl, (.42+.59*glint)*bell((h-1.)/1.25));
        over(foam, .71*bell((h-15.+9.*seam)/.95)*glint);
        // Only the two neighbouring wave segments can contribute a droplet.
        float segment = floor((p.y-76.)/64.);
        for (int i=0; i<2; ++i) {
            float k = segment+float(i), id = k*8.321;
            float y = 76.+64.*k+23.*sin(id+2.*t);
            float room = 1.-.94*bell((y-375.)/153.);
            float x = shore(y)+9.+room*28.*hash(id+.7)+4.*cos(2.*t+id);
            bead(p-vec2(x,y), 1.6+5.4*pow(hash(id+2.),3.), .88*reveal*room);
        }
    }
}

// The atlas contains one 192px icon followed by a double-resolution name per row.
void entry(vec2 p, int i, float inside) {
    vec4 row = rows[i];
    vec2 q = p-row.xy;
    if (abs(q.y) > 37. || row.w <= .001) return;
    float focus = ramp(.98,0.,abs(row.z));
    float a = inside*row.w;
    float size = 28.+31.*focus;
    float y = 192.*entries[i].x+96.;
    if (abs(q.x) < 40.) {
        over(pink, a*focus*.13*spot(q/25.));
        vec2 uv = q/size+.5;
        if (all(greaterThan(uv,vec2(.003))) && all(lessThan(uv,vec2(.997)))) {
            float mip = max(0.,log2(192.*px/size));
            vec4 mask = textureLod(icons,(vec2(96.,y)+q*192./size)/textureSize(icons,0),mip);
            float luma = dot(mask.rgb,vec3(.213,.715,.072))/max(mask.a,.001);
            vec3 enamel = mix(vec3(.26,.32,.45),mix(foam,pearl,focus),smoothstep(.01,.94,luma));
            over(enamel, mask.a*a*(.84+.16*focus));
        }
        if (entries[i].y > .5) {
            float r = length(q-vec2(-22.-14.*focus,0.));
            over(abyss, a*ramp(4.5,3.8,r));
            over(vec3(.57,1.,.88), a*ramp(3.1,2.1,r));
        }
    }
    if (row.z > .28 && q.x > 34. && q.x < 255.) {
        vec2 uv = (vec2(200.,y)+2.*(q-vec2(37.,0.)))/textureSize(icons,0);
        float glyph = textureLod(icons,uv,max(0.,log2(2.*px))).a;
        over(mix(pearl,foam,.31), a*.97*glyph*ramp(.28,.92,row.z));
    }
}

float label(vec2 p, float mip) {
    vec2 uv = (p-vec2(40.,355.))/vec2(420.,192.);
    if (any(lessThan(uv,vec2(0.))) || any(greaterThanEqual(uv,vec2(1.)))) return 0.;
    return textureLod(labels,uv,mip).a;
}

void menu(vec2 p, float inside) {
    float a = inside*ramp(.46,.9,reveal);
    if (a < .001 || p.y < 350. || p.y > 820.) return;
    for (int i=0; i<count; ++i) entry(p,i,inside);
    vec2 at = p+vec2(74.*(1.-reveal),0.);
    float mip = max(0.,log2(2.*px));
    if (p.y < 407.) {
        vec2 star = (at-vec2(49.,382.))/vec2(6.3,8.);
        float d = pow(abs(star.x),.53)+pow(abs(star.y),.53);
        over(pink,.47*a*spot(star*1.58));
        over(pearl,a*ramp(1.08,.88,d));
        over(abyss, .85*a*label(at-vec2(.4,1.3),mip+.7));
        over(mix(vec3(1.,.84,.87),pearl,searching ? 1. : 0.), a*label(at,mip));
        float rule = at.y-403.+.84*sin(.034*at.x+t*3.);
        over(foam, .64*a*bell(rule/.68)*ramp(37.,57.,at.x)*ramp(430.,264.,at.x));
    }
    if (searching && at.y > 511.) over(mix(pearl,foam,.22), a*label(at,mip));
    // Track the nearest moving row. At a crossover both icons stay visible
    // but neither title can bleed into the other's text or the header.
    vec4 hero = count > 0 ? rows[count-1] : vec4(78.,467.,0.,1.);
    vec2 q = p-hero.xy+vec2(78.,467.);
    if (count == 0) q.x += 80.;
    a *= ramp(.5,.12,abs(hero.z));
    if (q.y >= 408. && q.y < 509.) {
        over(abyss, .91*a*label(q-vec2(.4,2.4),mip+1.9));
        over(pearl, a*label(q,mip));
    }
    if (!searching && count > 0) {
        float wake = q.y-513.-1.6*sin(.049*q.x+2.*t);
        if (abs(wake) > 26.) return;
        float ripple = sin(wake*.76+q.x*.03-2.*t)+.67*cos(.086*q.x+.54*wake+2.*t);
        float glyph = label(vec2(q.x+6.*ripple,502.-wake*2.78+3.*ripple),mip+1.65);
        over(pink, .42*a*glyph*ramp(0.,3.,wake)*ramp(25.,1.,wake));
        over(pink, a*bell((wake+.6)/.87)*bell((q.x-132.-titleWidth*.5)/max(38.,titleWidth*.57))*.49);
    }
}

void main() {
    vec2 screen = vec2(gl_FragCoord.x, height-gl_FragCoord.y);
    if (reveal <= .001 || screen.y*px < 27.) discard;
    vec2 p = (screen-vec2(0.,top))*px;
    t = time*.7853981634;
    float h = shore(p.y)-p.x;
    if (h < -72.) discard;
    float inside = ramp(-.94,1.66,h);
    water(p,h,inside);
    menu(p,inside);
    ink *= ramp(.08,.58,reveal);
    if (darkBackdrop) ink += (1.-ink.a)*vec4(.129,.145,.169,1.);
    result = ink;
}
