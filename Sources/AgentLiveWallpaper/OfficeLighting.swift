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
    private let skies: [CIImage]
    private let lock = NSLock()
    private var scene: [Any] = []
    private let epoch = CACurrentMediaTime()

    init?(directory: URL) {
        func read(_ path: String) -> CIImage? {
            CIImage(contentsOf: directory.appendingPathComponent(path))
        }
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
        glass = read("masks/window_glass_mask.png") ?? clear
        skies = ["dawn","day","sunset","night"].map { read("skies/sky_\($0).jpg") ?? clear }
        on = read("lighting/lights_on_add.png") ?? clear
        off = read("lighting/lights_off_mul.png") ?? CIImage(color: .white)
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
            scene = [glass, on, off, skies[a], skies[b], NSNumber(value: Double(w[b])),
                     CIVector(values: w, count: 4), weatherParams, settings]
        }
    }

    func render(_ frame: CIImage, elapsed: Double? = nil) -> CIImage? {
        let snapshot = lock.withLock { scene }
        guard !snapshot.isEmpty else { return nil }
        let rect = frame.extent
        let seconds = elapsed ?? (CACurrentMediaTime() - epoch).truncatingRemainder(dividingBy: 3600)
        var args: [Any] = [frame]
        args.append(contentsOf: snapshot)
        args.append(CIVector(x: rect.width, y: rect.height))
        args.append(NSNumber(value: seconds))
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
    kernel vec4 office(sampler video, sampler glass, sampler onMap, sampler offMap,
                       sampler skyA, sampler skyB, float blend, vec4 sky, vec4 weather,
                       vec4 settings, vec2 size, float t) {
        vec2 p = destCoord();
        vec2 uv = p/size;
        vec2 xy = vec2(uv.x,1.0-uv.y);
        vec3 c = sample(video,samplerTransform(video,p)).rgb;
        float y = luma(c);
        float mask = sample(glass,samplerTransform(glass,p)).a;
        // Moving dark fabric can cross the pack's static window cutout.
        float subject = 1.0-smoothstep(0.125,0.18,abs(xy.x-0.5));
        mask *= mix(1.0,smoothstep(0.105,0.22,y),subject);
        float cloud = weather.x;
        float phase = mod(t,9.0);
        float pulse = weather.w*(exp(-abs(phase-2.0)*29.0)+0.66*exp(-abs(phase-2.18)*14.0));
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
            vec2 grid = vec2(xy.x-xy.y*0.12,xy.y-t*(1.24*weather.y+0.16*weather.z))*vec2(58.0,18.0);
            vec2 cell = floor(grid);
            float seed = fract(sin(dot(cell,vec2(12.9898,78.233)))*4375.5453);
            float offset = fract(seed*31.7);
            vec2 d = fract(grid)-vec2(0.1+0.8*seed,0.22+0.56*offset);
            float rain = pool(d*vec2(31.0,5.7))*weather.y;
            float snow = pool(d*vec2(13.0,13.0))*weather.z;
            exterior += (1.0-exterior)*seed*(rain*0.56+snow*0.94);
            exterior += (1.0-exterior)*vec3(0.52,0.76,1.0)*pulse*(0.11+0.65*pool((xy-vec2(0.81,0.16))*3.5));
            result = mix(result,exterior,mask);
        }
        return vec4(result,1.0);
    }
    """
}
