import AVFoundation
import CoreText
import CoreImage
import UniformTypeIdentifiers

/// Run from the repository root with --lighting-proof [optional decoded frame].
func lightingProof(framePath: String?) throws {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let pack = root.appendingPathComponent("packs/office_2k_v1")
    guard let renderer = OfficeLighting(directory: pack) else { throw ControlError("Metal or lighting assets unavailable") }
    let source: CIImage
    if let framePath {
        guard let image = CIImage(contentsOf: URL(fileURLWithPath: framePath)) else { throw ControlError("Bad frame") }
        source = image
    } else {
        let video = AVURLAsset(url: pack.appendingPathComponent("clips/idle.mp4"))
        let generator = AVAssetImageGenerator(asset: video)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        source = CIImage(cgImage: try generator.copyCGImage(at: CMTime(seconds: 2, preferredTimescale: 600), actualTime: nil))
    }
    print("Core Image backend:", renderer.device.name, source.extent)
    let scenes: [(CircadianMode,WeatherCondition,InteriorLightingMode,String)] = [
        (.day,.sunny,.natural,"13:00   /   SUNNY   /   LAMPS OFF"),
        (.day,.thunderstorm,.warmLamps,"13:00   /   THUNDERSTORM   /   LAMPS ON"),
        (.sunset,.sunny,.natural,"18:00   /   GOLDEN HOUR   /   LAMPS OFF"),
        (.night,.thunderstorm,.warmLamps,"23:00   /   THUNDERSTORM   /   LAMPS ON")
    ]
    guard let canvas = CGContext(data: nil, width: 2560, height: 1440, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: OfficeLighting.space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { throw ControlError("Cannot allocate proof canvas") }
    canvas.interpolationQuality = .high
    for (i, scene) in scenes.enumerated() {
        renderer.setScene(mode: scene.0, weights: [], weather: scene.1, interior: scene.2)
        guard let output = renderer.render(source, elapsed: 2.18) else { throw ControlError("kernel apply failed") }
        guard let image = renderer.context.createCGImage(output, from: source.extent, format: .RGBA8,
                                                         colorSpace: OfficeLighting.space)
        else { throw ControlError("Cannot render " + scene.3) }
        let x = CGFloat(i%2)*1280, y = CGFloat(1-i/2)*720
        canvas.draw(image, in: CGRect(x:x,y:y,width:1280,height:720))
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: scene.3, attributes: [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 18, nil),
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ]))
        canvas.setFillColor(gray: 0.04, alpha: 0.76)
        canvas.fill(CGRect(x:x+20,y:y+20,width:CTLineGetTypographicBounds(line,nil,nil,nil)+32,height:39))
        canvas.textPosition = CGPoint(x:x+36,y:y+33)
        CTLineDraw(line,canvas)
    }
    let data = NSMutableData()
    guard let image = canvas.makeImage(),
          let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw ControlError("Cannot create proof") }
    CGImageDestinationAddImage(dest,image,[kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw ControlError("Cannot encode proof") }
    try (data as Data).write(to: root.appendingPathComponent("docs/preview-weather.jpg"), options: .atomic)
}

/// Headless proof. Never constructs NSApplication, opens a window or touches preferences.
func layeredProof() throws {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let base = root.appendingPathComponent("packs/office_2k_v1")
    let bundled = root.appendingPathComponent("release/AgentLiveWallpaper.app/Contents/Resources/packs/office_2k_v1")
    let pack = FileManager.default.fileExists(atPath: DeskPose.idle.movie(base).path) ? base : bundled
    let output = root.appendingPathComponent("artifacts")
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    guard let renderer = OfficeLighting(directory: pack, layered: true) else {
        throw ControlError("Layered proof needs Metal and a complete office pack")
    }
    let scenes: [(CircadianMode, WeatherCondition, InteriorLightingMode, DeskPose?)] = [
        (.day, .sunny, .natural, .idle),
        (.night, .thunderstorm, .warmLamps, .working),
        (.night, .rainy, .off, .thinking),
        (.day, .cloudy, .natural, .stretch),
        (.sunset, .sunny, .natural, .celebrate),
        (.day, .sunny, .natural, nil)
    ]
    for (sky, weather, lighting, pose) in scenes {
        try autoreleasepool {
            renderer.setScene(mode: sky, weights: [], weather: weather, interior: lighting)
            let frame = try pose?.still(pack, index: pose == .celebrate ? 84 : 48)
            guard let image = renderer.composite(frame, elapsed: 2.18) else { throw ControlError("Composition failed") }
            let file = "layered-\(sky.rawValue)-\(weather.rawValue)-\(lighting.rawValue)-\(pose?.rawValue ?? "hidden").png"
            try renderer.context.writePNGRepresentation(of: image, to: output.appendingPathComponent(file),
                                                        format: .RGBA8, colorSpace: OfficeLighting.space)
            print(file, image.extent)
        }
    }
}
