import Foundation
import PhasmaCore

enum DistortEffects {
    private static let category = "Distort"
    static let displacement = MapFragmentEffect(effect: FragmentEffect("distort.displacementMap", "Displacement Map", category, [
        .layer("map", "Displacement Map Layer"), .mode("horizontal", "Use For Horizontal Displacement", ChannelEffects.channels),
        .mode("vertical", "Use For Vertical Displacement", ChannelEffects.channels, 1),
        .px("maxHorizontal", "Max Horizontal Displacement", 12, -512...512),
        .px("maxVertical", "Max Vertical Displacement", 12, -512...512), .flag("wrap", "Wrap Pixels Around", false),
    ], identity: { $0.bounded("maxHorizontal",$1) == 0 && $0.bounded("maxVertical",$1) == 0 },
       expansion: { e,p in ceil(max(abs(e.bounded("maxHorizontal",p)),abs(e.bounded("maxVertical",p))))+1 }, body: """
        float4 m = phasma_unpremultiply(map.sample(s,uv));
        float2 a = float2(fx_channel(m,p_horizontal),fx_channel(m,p_vertical));
        float2 q = uv - (2.0*saturate(a)-1.0)*float2(p_maxHorizontal,p_maxVertical)/span;
        result = p_wrap ? src.sample(fx_repeat,q) : src.sample(fx_zero,q);
        """), inputParameterID: "map")

    private static let transformPadding: @Sendable (FragmentEffect, EffectValues, Rect) -> Double = { e,p,bounds in
        let anchor = e.vec2("anchor",in:p), position = e.vec2("position",in:p)
        let scaleX = e.bounded("scaleX",p)/100, scaleY = e.bounded("scaleY",p)/100
        let skew = min(max(e.bounded("skew",p),-89),89) * .pi/180
        let axis = e.bounded("skewAxis",p) * .pi/180
        let rotation = e.bounded("rotation",p) * .pi/180
        func rotate(_ v: Vec2, _ angle: Double) -> Vec2 {
            Vec2(v.x*cos(angle)-v.y*sin(angle),v.x*sin(angle)+v.y*cos(angle))
        }
        let corners = [
            Vec2(bounds.x,bounds.y), Vec2(bounds.x+bounds.width,bounds.y),
            Vec2(bounds.x,bounds.y+bounds.height), Vec2(bounds.x+bounds.width,bounds.y+bounds.height),
        ]
        return paddingOutside(bounds,points: corners.map { corner in
            let v = corner-anchor
            let q = rotate(Vec2(v.x*scaleX,v.y*scaleY),-axis)
            return rotate(Vec2(q.x+tan(skew)*q.y,q.y),axis+rotation)+position
        })
    }

    static let all: [FragmentEffect] = [
        .init("distort.transform", "Transform", category, [
            .point("anchor", "Anchor Point", 160, 120), .point("position", "Position", 160, 120),
            .pct("scaleX", "Scale Width", 100, -1000...1000), .pct("scaleY", "Scale Height", 100, -1000...1000),
            .angle("skew", "Skew"), .angle("skewAxis", "Skew Axis"), .angle("rotation", "Rotation"), .pct("opacity", "Opacity"),
        ], identity: { e,p in
            e.vec2("anchor",in:p) == e.vec2("position",in:p) && e.bounded("scaleX",p) == 100 && e.bounded("scaleY",p) == 100
                && e.bounded("skew",p) == 0 && e.bounded("rotation",p) == 0 && e.bounded("opacity",p) == 100
        }, expansion: { e,p in
            let d = e.vec2("position",in:p)-e.vec2("anchor",in:p)
            return min(8192,ceil(max(abs(d.x),abs(d.y))))
        }, boundsExpansion: transformPadding, body: """
        float2 d = fx_rotate((uv-p_position)*span,-p_rotation);
        float2 q = fx_rotate(d,-p_skewAxis);
        q.x -= tan(clamp(p_skew,-1.553343,1.553343))*q.y;
        float2 scale = float2(p_scaleX,p_scaleY);
        float2 safeScale = select(scale,float2(0.00001),abs(scale)<0.00001);
        q = fx_rotate(q,p_skewAxis)/safeScale;
        result = src.sample(fx_zero,p_anchor+q/span)*p_opacity*float(all(abs(scale)>=0.00001));
        """),
        .init("distort.cornerPin", "Corner Pin", category, [
            .point("upperLeft", "Upper Left"), .point("upperRight", "Upper Right", 320, 0),
            .point("lowerLeft", "Lower Left", 0, 240), .point("lowerRight", "Lower Right", 320, 240),
        ], identity: { effect, values in
            effect.descriptor.parameters.dropLast().allSatisfy { (values[$0.id] ?? $0.defaultValue) == $0.defaultValue }
        }, boundsExpansion: { e,p,bounds in
            paddingOutside(bounds,points:["upperLeft","upperRight","lowerLeft","lowerRight"].map { e.vec2($0,in:p) })
        }, body: """
        // Heckbert, Projective Mappings for Image Warping (1989), unit square to quad.
        float2 a = p_upperLeft, b = p_upperRight, c = p_lowerLeft, d = p_lowerRight;
        float2 k = a-b-c+d, r = b-d, t = c-d;
        float det = r.x*t.y-r.y*t.x;
        float2 g = abs(det) < 1e-7 ? float2(0.0) : float2(k.x*t.y-k.y*t.x,r.x*k.y-r.y*k.x)/det;
        float3x3 m = float3x3(float3(b*(1.0+g.x)-a,g.x),float3(c*(1.0+g.y)-a,g.y),float3(a,1.0));
        float3 x = cross(m[1],m[2]), y = cross(m[2],m[0]), z = cross(m[0],m[1]);
        float3 p = float3(uv,1);
        float3 q = float3(dot(x,p),dot(y,p),dot(z,p));
        float2 local = abs(q.z) > 1e-7 ? q.xy/q.z : float2(-1);
        float2 point = mix(u.bounds.xy,u.bounds.zw,local);
        result = fx_inside(point,u.bounds) ? src.sample(s,point) : float4(0.0);
        """),
        .init("distort.mirror", "Mirror", category, [
            .point("center", "Reflection Center", 160, 120), .angle("angle", "Reflection Angle"),
        ], body: """
        float2 d = (uv-p_center)*span;
        float2 n = float2(cos(p_angle),sin(p_angle));
        d -= 2.0*max(0.0,dot(d,n))*n;
        result = src.sample(fx_zero,p_center+d/span);
        """),
        .init("distort.offset", "Offset", category, [
            .px("x", "Horizontal Offset", 0, -8192...8192), .px("y", "Vertical Offset", 0, -8192...8192),
        ], identity: { $0.bounded("x",$1) == 0 && $0.bounded("y",$1) == 0 }, body: """
        float2 delta = float2(p_x,p_y)/span;
        float2 region = max(u.bounds.zw-u.bounds.xy,0.00001);
        float2 q = u.bounds.xy+fract((uv-u.bounds.xy-delta)/region)*region;
        result = fx_inside(uv,u.bounds) ? src.sample(s,fx_edge(q,u.bounds,dimensions)) : original;
        """),
        .init("distort.bulge", "Bulge", category, [
            .point("center", "Bulge Center", 160, 120), .px("width", "Horizontal Radius", 100, 0.1...4096),
            .px("height", "Vertical Radius", 90, 0.1...4096), .pct("amount", "Bulge Height", 55, -95...300),
        ], identity: { $0.bounded("amount",$1) == 0 }, body: """
        float2 d = (uv-p_center)*span;
        float r = saturate(length(d/float2(p_width,p_height)));
        float weight = (1.0-r*r)*(1.0-r*r);
        result = src.sample(s,p_center+d/(1.0+p_amount*weight)/span);
        """),
        .init("distort.twirl", "Twirl", category, [
            .point("center", "Twirl Center", 160, 120), .px("radius", "Twirl Radius", 130, 0...4096),
            .angle("angle", "Angle", 100),
        ], identity: { $0.bounded("radius",$1) == 0 || $0.bounded("angle",$1) == 0 }, body: """
        float2 d = (uv-p_center)*span;
        float weight = 1.0-saturate(length(d)/max(p_radius,0.00001));
        result = src.sample(s,p_center+fx_rotate(d,-p_angle*weight*weight)/span);
        """),
        .init("distort.waveWarp", "Wave Warp", category, [
            .mode("type", "Wave Type", ["Sine", "Triangle", "Square", "Sawtooth"]),
            .px("height", "Wave Height", 12, 0...512), .px("width", "Wave Width", 52, 1...2048),
            .angle("direction", "Direction"), .angle("phase", "Phase"),
            .fx("speed", "Wave Speed", 1, -30...30), .flag("pin", "Pin Edges", false),
        ], usesTime: true, identity: { $0.bounded("height",$1) == 0 },
            expansion: { $0.bool("pin",in:$1) ? 0 : ceil($0.bounded("height",$1))+1 }, body: """
        float2 dir = float2(cos(p_direction),sin(p_direction));
        float2 normal = float2(-dir.y,dir.x);
        float phase = fract(dot(xy,dir)/p_width+p_phase/(2*fx_pi)-p_speed*u.clock.y);
        float v = sin(2.0*fx_pi*phase);
        if (p_type==1) v = 1.0-4.0*abs(phase-0.5);
        if (p_type==2) v = phase<0.5 ? -1.0 : 1.0;
        if (p_type==3) v = 2.0*phase-1.0;
        float2 edge = min(uv,1.0-uv)*span;
        float pin = p_pin ? saturate(min(edge.x,edge.y)/max(p_height,1.0)) : 1.0;
        result = src.sample(fx_zero,uv-normal*p_height*v*pin/span);
        """),
        .init("distort.ripple", "Ripple", category, [
            .point("center", "Center Of Ripple", 160, 120), .px("radius", "Radius", 140, 0...4096),
            .px("width", "Wave Width", 26, 1...2048), .px("height", "Wave Height", 6, 0...512),
            .angle("phase", "Wave Phase"), .fx("speed", "Wave Speed", 0.5, -30...30),
        ], usesTime: true, identity: { $0.bounded("height",$1) == 0 || $0.bounded("radius",$1) == 0 },
            expansion: { ceil($0.bounded("height",$1))+1 }, body: """
        float2 d = (uv-p_center)*span;
        float r = length(d);
        float envelope = smoothstep(0.0,0.15*p_radius,r)*(1.0-smoothstep(0.7*p_radius,p_radius,r));
        float wave = sin(2.0*fx_pi*(r/p_width-p_speed*u.clock.y)+p_phase);
        result = src.sample(fx_zero,uv-d/max(r,0.00001)*p_height*wave*envelope/span);
        """),
        .init("distort.turbulentDisplace", "Turbulent Displace", category, [
            .px("amount", "Amount", 28, 0...512), .px("size", "Size", 68, 1...2048),
            .point("offset", "Offset Turbulence"), .fx("complexity", "Complexity", 2, 1...6),
            .angle("evolution", "Evolution"), .fx("seed", "Random Seed", 0, 0...65535),
        ], identity: { $0.bounded("amount",$1) == 0 }, expansion: { ceil($0.bounded("amount",$1))+1 }, body: """
        float2 q = (uv-p_offset)*span/p_size+float2(p_evolution*0.31,p_evolution*0.17);
        float2 v = float2(0.0);
        float n = 0, amplitude = 1;
        uint seed = uint(p_seed);
        for (int i=0; i<int(ceil(p_complexity)); ++i) {
            float w = amplitude*saturate(p_complexity-float(i));
            v += (float2(fx_noise(q,seed),fx_noise(q,seed+5723U))*2.0-1.0)*w;
            n += w; amplitude *= 0.5; q = q*2.0+19.03; seed+=31U;
        }
        result = src.sample(fx_zero,uv-v*p_amount/max(n,0.001)/span);
        """),
        .init("distort.opticsCompensation", "Optics Compensation", category, [
            .point("center", "View Center", 160, 120), .fx("fov", "Field Of View", 0, 0...175, .degrees),
            .flag("reverse", "Reverse Lens Distortion", false),
        ], identity: { $0.bounded("fov",$1) == 0 }, body: """
        // Equidistant and rectilinear lens mappings: r = f*theta and r = f*tan(theta).
        float2 d = (uv-p_center)*span;
        float r = length(d)/max(0.5*length(span),0.00001);
        float angle = clamp(abs(p_fov)*0.5,0.00001,1.5);
        float next = p_reverse ? atan(r*tan(angle))/angle : tan(min(r*angle,1.55))/tan(angle);
        result = src.sample(fx_zero,p_center+d*(next/max(r,0.00001))/span);
        """),
        .init("distort.polarCoordinates", "Polar Coordinates", category, [
            .pct("interpolation", "Interpolation", 100), .mode("type", "Type Of Conversion", ["Rect To Polar", "Polar To Rect"]),
        ], identity: { $0.bounded("interpolation",$1) == 0 }, body: """
        float radius = 0.5*min(span.x,span.y);
        float2 d = (uv-0.5)*span;
        float angle = 2*fx_pi*uv.x;
        float2 q = p_type == 0 ? float2(fract(atan2(d.x,-d.y)/(2*fx_pi)),length(d)/radius)
            : 0.5+float2(sin(angle),-cos(angle))*uv.y*radius/span;
        result = src.sample(fx_zero,mix(uv,q,p_interpolation));
        """),
        .init("distort.spherize", "Spherize", category, [
            .point("center", "Center Of Sphere", 160, 120), .px("radius", "Radius", 95, 0...4096),
            .pct("amount", "Amount", 100, -100...100),
        ], identity: { $0.bounded("radius",$1) == 0 || $0.bounded("amount",$1) == 0 }, body: """
        float2 d = (uv-p_center)*span;
        float r = length(d)/max(p_radius,0.00001);
        float next = asin(min(r,1.0))/(0.5*fx_pi);
        float scale = r < 1.0 ? mix(1.0,next/max(r,0.00001),p_amount) : 1.0;
        result = src.sample(s,p_center+d*scale/span);
        """),
        .init("stylize.motionTile", "Motion Tile", "Stylize", [
            .point("center", "Tile Center", 160, 120), .pct("width", "Tile Width", 70, 1...500),
            .pct("height", "Tile Height", 70, 1...500), .flag("mirror", "Mirror Edges", true),
        ], body: """
        float2 q = (uv-p_center)/float2(p_width,p_height)+0.5;
        q = p_mirror ? 1.0-abs(fract(q*0.5)*2.0-1.0) : fract(q);
        result = src.sample(s,q);
        """),
        .init("stylize.kaleidoscope", "Kaleidoscope", "Stylize", [
            .point("center", "Center", 160, 120), .fx("segments", "Segments", 6, 2...48), .angle("rotation", "Rotation"),
        ], body: """
        float2 d = (uv-p_center)*span;
        float sector = 2.0*fx_pi/round(p_segments);
        float a = abs(fract((atan2(d.y,d.x)-p_rotation)/sector+0.5)-0.5)*sector+p_rotation;
        result = src.sample(fx_zero,p_center+length(d)*float2(cos(a),sin(a))/span);
        """),
    ]
}
