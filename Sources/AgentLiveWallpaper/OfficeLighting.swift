import CoreImage
import Metal
import QuartzCore

/// One renderer per pack, shared by both AVPlayerItems during a crossfade.
/// Immutable CIImages and a locked scene snapshot keep composition off the main actor.
final class OfficeLighting: @unchecked Sendable {
    let device: MTLDevice
    let context: CIContext
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private let kernel: CIKernel
    private let glass, on, off: CIImage
    private let directory: URL
    private var skies: [Int: CIImage] = [:]
    private let placement: CharacterPlacement
    private let lock = NSLock()
    private var scene: [Any] = []
    private let epoch = CACurrentMediaTime()

    let room: CIImage?
    init?(directory: URL, layered: Bool = false, placement: CharacterPlacement = .init()) {
        self.placement = placement
        self.directory = directory
        func read(_ path: String) -> CIImage? {
            CIImage(contentsOf: directory.appendingPathComponent(path))
        }
        room = layered ? read("layered/room_clean_2k.jpg") : nil
        guard let shader = CIKernel(source: Self.source) else {
            NSLog("Office lighting kernel failed to compile")
            return nil
        }
        kernel = shader
        let options: [CIContextOption: Any] = [.workingColorSpace: Self.space,
                                              .cacheIntermediates: false]
        guard let gpu = MTLCreateSystemDefaultDevice() else {
            NSLog("Metal unavailable, skipping office lighting")
            return nil
        }
        device = gpu
        context = CIContext(mtlDevice: gpu, options: options)
        let clear = CIImage(color: .clear)
        if layered {
            glass = read("layered/window_glass_mask_layered.png") ?? clear
        } else {
            let classic = "masks/window_glass_mask_classic.png"
            if directory.lastPathComponent == "office_2k_v1",
               FileManager.default.fileExists(atPath: directory.appendingPathComponent(classic).path),
               let original = read(classic) {
                glass = original
            } else {
                glass = read("masks/window_glass_mask.png") ?? clear
            }
        }
        on = read(layered ? "layered/layered_lights_on_add.png" : "lighting/lights_on_add.png") ?? clear
        off = read(layered ? "layered/layered_lights_off_mul.png" : "lighting/lights_off_mul.png") ?? CIImage(color: .white)
        if layered && (room == nil || glass.extent.isInfinite || on.extent.isInfinite || off.extent.isInfinite) { return nil }
        guard !glass.extent.isInfinite || !on.extent.isInfinite else { return nil }
    }

    func setScene(mode: CircadianMode, weights: [Double], weather: WeatherCondition,
                  interior: InteriorLightingMode) {
        let w: [CGFloat]
        switch mode {
        case .auto: w = weights.map { CGFloat($0) }
        case .off: w = [0,0,0,0]
        case .dawn: w = [1,0,0,0]
        case .day: w = [0,1,0,0]
        case .sunset: w = [0,0,1,0]
        case .night: w = [0,0,0,1]
        }
        let indices = w.indices.filter { w[$0] > 0 }
        let a = indices.first ?? 0, b = indices.last ?? 0
        let cloud: CGFloat
        switch weather {
        case .sunny: cloud = 0
        case .cloudy: cloud = 0.36
        case .rainy: cloud = 0.66
        case .thunderstorm: cloud = 1
        case .snowy: cloud = 0.28
        }
        let weatherParams = CIVector(x: cloud, y: weather == .rainy || weather == .thunderstorm ? 1 : 0,
                                     z: weather == .snowy ? 1 : 0, w: weather == .thunderstorm ? 1 : 0)
        let lamp: CGFloat = on.extent.isInfinite ? 0 : (interior == .warmLamps ? 1 : interior == .dimFocus ? 0.54 : 0)
        let settings = CIVector(x: lamp, y: interior == .dimFocus ? 1 : 0,
                                z: interior == .off ? 0 : 1, w: mode == .off ? 0 : 1)
        lock.withLock {
            // Retain only the sky pair currently used by the circadian blend.
            skies = skies.filter { $0.key == a || $0.key == b }
            func sky(_ index: Int) -> CIImage {
                if mode == .off { return CIImage(color: .clear) }
                if let image = skies[index] { return image }
                let name = ["dawn", "day", "sunset", "night"][index]
                let image = CIImage(contentsOf: directory.appendingPathComponent("skies/sky_\(name).jpg"))
                    ?? CIImage(color: .clear)
                skies[index] = image
                return image
            }
            if mode == .off { skies.removeAll() }
            scene = [glass, on, off, sky(a), sky(b), NSNumber(value: Double(w[b])),
                     CIVector(values: w, count: 4), weatherParams, settings]
        }
    }

    func render(_ frame: CIImage, elapsed: Double? = nil) -> CIImage? {
        apply(frame, snapshot: lock.withLock { scene }, elapsed: elapsed, role: 0)
    }

    // CI uses bottom-left coordinates. Keep every pose on exactly the same canvas.
    static func placeCharacter(_ image: CIImage, placement: CharacterPlacement = .init(),
                               roomSize: CGSize = CGSize(width: 2560, height: 1440)) -> CIImage {
        let rect = image.extent
        let fitted = placement.fittedRect(rect.size, in: roomSize)
        let scale = fitted.height / rect.height
        let origin = fitted.origin
        // Resample premultiplied color and alpha together, before lighting.
        return image.transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            .applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0
            ])
            .transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
    }

    func composite(_ character: CIImage?, elapsed: Double? = nil) -> CIImage? {
        guard let room else { return nil }
        let snapshot = lock.withLock { scene }
        let t = elapsed ?? (CACurrentMediaTime() - epoch).truncatingRemainder(dividingBy: 3600)
        guard let background = apply(room, snapshot: snapshot, elapsed: t, role: 1) else { return nil }
        guard let character else { return background }
        let canvas = CIImage(color: .clear).cropped(to: room.extent)
        let sprite = Self.placeCharacter(character, placement: placement, roomSize: room.extent.size)
        let placed = sprite.composited(over: canvas).cropped(to: room.extent)
        guard let lit = apply(placed, snapshot: snapshot, elapsed: t, role: 2) else { return nil }
        // Shadow follows the moving alpha silhouette, including the chair and feet.
        let shadow = placed.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.24)
        ]).applyingGaussianBlur(sigma: 12).transformed(by: CGAffineTransform(translationX: 5, y: -10))
        return lit.composited(over: shadow.composited(over: background)).cropped(to: room.extent)
    }

    private func apply(_ frame: CIImage, snapshot: [Any], elapsed: Double?, role: Int) -> CIImage? {
        guard !snapshot.isEmpty else { return nil }
        let rect = frame.extent
        let seconds = elapsed ?? (CACurrentMediaTime() - epoch).truncatingRemainder(dividingBy: 3600)
        var args: [Any] = [frame]
        args.append(contentsOf: snapshot)
        args.append(CIVector(x: rect.width, y: rect.height))
        args.append(NSNumber(value: seconds))
        args.append(NSNumber(value: role))
        if let map = snapshot.first as? CIImage, rect.size != map.extent.size {
            for index in 1...5 {
                guard let image = args[index] as? CIImage, !image.extent.isInfinite else { continue }
                args[index] = image.transformed(by: CGAffineTransform(scaleX: rect.width/image.extent.width,
                                                                       y: rect.height/image.extent.height))
            }
        }
        return kernel.apply(extent: rect, roiCallback: { index, region in
            index == 0 ? region.insetBy(dx: -4, dy: -4) : region
        }, arguments: args)
    }

    // Display-referred sRGB. Infer local slopes from this frame, never from a fixed
    // silhouette. Gate every positive response, including lightning, above black.
    private static let source = """
    float luma(vec3 c) { return dot(c, vec3(0.2126,0.7152,0.0722)); }
    float pool(vec2 q) { return exp(-dot(q,q)); }
    float seedAt(vec2 cell) {
        vec3 h = fract(cell.xyx*vec3(0.1031,0.1030,0.0973));
        h += dot(h,h.yzx+33.33);
        return fract((h.x+h.y)*h.z);
    }
    float haze(vec2 q) {
        vec2 cell = floor(q);
        vec2 f = fract(q);
        f = f*f*(3.0-2.0*f);
        return mix(mix(seedAt(cell),seedAt(cell+vec2(1.0,0.0)),f.x),
                   mix(seedAt(cell+vec2(0.0,1.0)),seedAt(cell+vec2(1.0)),f.x),f.y);
    }
    float bank(vec2 q, float density) {
        float n = 0.64*haze(q)+0.25*haze(q*2.13)+0.11*haze(q*4.71);
        return smoothstep(0.48,0.77,n+density*0.22);
    }
    float flakes(vec2 q, float t, float radius) {
        float seed = seedAt(floor(q));
        vec2 center = vec2(0.31+0.38*seed+0.16*sin(t*1.4+seed*34.0),0.18+0.64*fract(seed*23.1));
        return pool((fract(q)-center)*radius)*(0.35+0.65*seed);
    }
    kernel vec4 office(sampler video, sampler glass, sampler onMap, sampler offMap,
                       sampler skyA, sampler skyB, float blend, vec4 sky, vec4 weather,
                       vec4 settings, vec2 size, float t, float role) {
        vec2 p = destCoord();
        vec2 uv = p/size;
        vec2 xy = vec2(uv.x,1.0-uv.y);
        vec4 pixel = sample(video,samplerTransform(video,p));
        float alpha = role > 1.5 ? clamp(pixel.a,0.0,1.0) : 1.0;
        if (alpha <= 0.0) return vec4(0.0);
        vec3 c = clamp(pixel.rgb/alpha,0.0,1.0);
        if (role > 1.5) {
            // Suppress chroma spill only on the translucent fringe.
            c.g = min(c.g, max(c.r,c.b) + 0.015 + smoothstep(0.90,1.0,alpha));
        }
        float y = luma(c);
        float mask = sample(glass,samplerTransform(glass,p)).a;
        // Moving dark fabric can cross the pack's static window cutout.
        float subject = 1.0-smoothstep(0.125,0.18,abs(xy.x-0.5));
        if (role > 1.5) mask = 0.0;
        if (role < 0.5) mask *= mix(1.0,smoothstep(0.105,0.22,y),subject);
        float cloud = weather.x;
        float phase = mod(t,9.0);
        float pulse = role > 1.5 ? 0.0 : weather.w*(exp(-abs(phase-2.0)*29.0)+0.66*exp(-abs(phase-2.18)*14.0));
        vec3 result = c;
        if (settings.z > 0.0) {
            vec2 dx = vec2(2.0,0.0);
            float left = luma(sample(video,samplerTransform(video,p-dx)).rgb);
            float right = luma(sample(video,samplerTransform(video,p+dx)).rgb);
            float top = luma(sample(video,samplerTransform(video,p+dx.yx)).rgb);
            float bottom = luma(sample(video,samplerTransform(video,p-dx.yx)).rgb);
            vec2 slope = vec2(left-right,bottom-top);
            float detail = max(0.0,y-0.25*(left+right+top+bottom));
            vec3 n = normalize(vec3(slope*2.6,1.0));
            float fresnel = pow(1.0-n.z,2.0);
            float edge = fresnel*max(0.0,n.x*0.86+n.y*0.5);
            float spec = smoothstep(0.29,0.94,y)+min(1.0,detail*4.0);
            float gate = smoothstep(0.105,0.32,y);
            float lamps = settings.x;
            vec3 onLight = sample(onMap,samplerTransform(onMap,p)).rgb;
            vec3 matte = sample(offMap,samplerTransform(offMap,p)).rgb;
            vec2 l = (xy-vec2(0.432,0.120))*vec2(1.78,1.0);
            vec2 r = (xy-vec2(0.592,0.145))*vec2(1.78,1.0);
            float keyL = pool(vec2((l.x-l.y*0.37)/0.139,(l.y-0.12)/0.26));
            float keyR = pool(vec2((r.x+r.y*0.5)/0.16,(r.y-0.12)/0.27));
            float key = (keyL*max(0.0,dot(n,vec3(-0.5,0.7,0.5)))+
                         keyR*max(0.0,dot(n,vec3(0.6,0.65,0.46))))*smoothstep(-0.04,0.02,l.y);
            float desk = pool((xy-vec2(0.52,0.46))*vec2(4.8,22.0));
            float floorLight = pool((xy-vec2(0.54,0.90))*vec2(3.4,6.0));
            float fixture = max(pool(l*19.0),pool(r*19.0));
            float sun = sky.z*(1.0-0.8*cloud);
            vec3 ambient = vec3(1.0)-sky.w*vec3(0.70,0.61,0.46)
                         -sky.z*vec3(0.13,0.31,0.40)-sky.x*vec3(0.14,0.20,0.16);
            ambient *= vec3(1.0)-cloud*vec3(0.36,0.27,0.18)*(1.0-0.65*sky.w);
            ambient *= 1.0-settings.y*(0.21+0.55*length(xy-0.5));
            vec3 base = c*ambient*mix(vec3(1.0),matte,(1.0-lamps)*(0.35+0.65*fixture));
            vec3 tungsten = vec3(1.0,0.55,0.215);
            float shine = key*(0.87+0.66*spec)+desk*(0.18+0.58*spec)+floorLight*0.55*spec;
            vec3 gain = lamps*(tungsten*(shine+fixture*spec*1.45)+onLight*(0.7+2.0*fixture));
            if (role > 1.5) {
                vec2 local = (p-0.5*size)/vec2(1005.0,1340.0);
                gain += lamps*tungsten*(0.65+0.45*spec)*pool((local-vec2(0.0,0.11))*vec2(1.8,2.2));
            }
            gain += lamps*vec3(0.52,0.22,0.055)*floorLight*spec;
            gain += vec3(1.0,0.42,0.16)*sun*(0.38*uv.x*spec+2.5*edge+0.36*floorLight);
            gain += vec3(0.40,0.77,1.0)*(edge*(0.48*settings.w+3.8*pulse)
                    +pulse*(0.22*spec+0.32*floorLight+0.09));
            // Exponential shoulder with channel headroom. No additive pedestal.
            vec3 energy = gain*(0.25*y+0.75*c)*gate;
            result = base+(1.0-base)*(1.0-exp(-energy/max(vec3(0.22),1.0-base)));
        }
        if (mask > 0.0) {
            vec4 outside = mix(sample(skyA,samplerTransform(skyA,p)),sample(skyB,samplerTransform(skyB,p)),blend);
            vec3 exterior = mix(c,outside.rgb,outside.a*settings.w);
            exterior = mix(exterior,vec3(0.07,0.12,0.21),cloud*0.60);
            // Only the masked background evaluates the moving sky.
            if (cloud == 0.0) {
                float diagonal = xy.x+0.38*xy.y;
                float rays = smoothstep(0.55,1.0,0.65*sin(diagonal*48.0)+0.35*sin(diagonal*115.0));
                exterior += (1.0-exterior)*vec3(1.0,0.87,0.60)*rays*(0.12+0.05*sin(t*0.72))*
                            (sky.x+sky.y+sky.z);
                if (sky.w > 0.0) {
                    vec2 grid = xy*vec2(60.0,34.0);
                    float star = seedAt(floor(grid));
                    vec2 d = fract(grid)-vec2(0.2+0.6*fract(star*8.2),0.2+0.6*fract(star*31.7));
                    exterior += (1.0-exterior)*pool(d*28.0)*step(0.72,star)*sky.w*
                                (0.57+0.32*sin(t*1.6+star*52.0))*(1.0-smoothstep(0.27,0.55,xy.y));
                }
            }
            float farCloud = bank((xy-vec2(t*0.006,0.0))*vec2(7.0,14.0),cloud);
            float nearCloud = bank((xy-vec2(t*0.015,0.0))*vec2(11.0,23.0)+13.0,cloud);
            vec3 tint = mix(vec3(1.0),vec3(1.0,0.68,0.35),sky.x+sky.z);
            tint = mix(tint,vec3(0.21,0.29,0.43),sky.w);
            tint = mix(tint,vec3(0.10,0.15,0.24),cloud*0.85);
            float opacity = (0.34+0.52*cloud)*(1.0-smoothstep(0.37,0.78,xy.y));
            exterior = mix(exterior,tint*0.85,farCloud*opacity);
            exterior = mix(exterior,tint,nearCloud*opacity);
            if (weather.y > 0.0) {
                vec2 rain = vec2(xy.x-xy.y*0.12,xy.y-t*1.24)*vec2(86.0,21.0);
                float seed = seedAt(floor(rain));
                vec2 d = fract(rain)-vec2(0.12+0.76*seed,0.5);
                float streak = pool(d*vec2(23.0,4.6))*seed;
                vec2 pane = xy*vec2(36.0,16.0);
                float speed = 0.12+0.32*seedAt(vec2(floor(pane.x),1.0));
                pane.y -= t*speed;
                float bead = seedAt(floor(pane));
                vec2 drop = fract(pane)-vec2(0.18+0.64*bead,0.24+0.52*fract(bead*19.1));
                drop *= vec2(20.0,17.0);
                exterior *= 1.0-0.28*pool(drop);
                exterior += (1.0-exterior)*(0.58*streak+0.72*pool((drop+vec2(0.34,0.45))*1.6));
            }
            if (weather.z > 0.0) {
                float back = flakes((xy-vec2(t*0.013,t*0.067))*vec2(54.0,30.0),t,16.0);
                float front = flakes((xy-vec2(t*0.03,t*0.14))*vec2(30.0,17.0),t,10.0);
                exterior += (1.0-exterior)*(0.65*back+front);
            }
            exterior += (1.0-exterior)*vec3(0.52,0.76,1.0)*pulse*(0.11+0.65*pool((xy-vec2(0.81,0.16))*3.5));
            result = mix(result,exterior,mask);
        }
        return vec4(result*alpha,alpha);
    }
    """
}
