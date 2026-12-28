import AVFoundation
import VideoToolbox
import ImageIO

// Usage: swift -O scripts/encode-alpha.swift <source-directory> --output-dir <directory> [options]
let fm = FileManager.default
let desk = ["desk_idle_loop", "desk_typing_focused", "desk_thinking_crossed", "desk_stretch", "desk_done_cheer"]
let roam = ["idle", "thinking", "working", "speaking", "celebrating", "crouch", "walk_cycle"]
struct Failure: Error { let reason: String; init(_ message: String) { reason = message } }
let format = kCVPixelFormatType_32BGRA

let usage = """
Usage:
  swift -O scripts/encode-alpha.swift <source-directory> --output-dir <directory> [options]

Source layouts:
  <state>/frame_0000.png ...                         single state
  <source>/<state>/frame_0000.png ...                multiple states
  <source>/png_sequences/<state>/frame_0000.png ...  legacy layout
  <source>/png_sequences_2k/<state>/...              legacy --2k desk layout

Options:
  --output-dir <directory>  Required for encoding and --verify-only.
  --state <name>            Process only this state; may be repeated.
  --desk-only               Process only desk_* states.
  --2k                      Read desk states from legacy png_sequences_2k.
  --overwrite               Replace existing output movies.
  --allow-default-output    Explicitly allow writing to the built-in default pack.
  --audit-png               Check source PNGs without writing.
  --verify-only             Verify existing movies in --output-dir.
  --help                    Show this help.

Output preserves the source PNG dimensions and encodes every frame at 24 fps.
"""

func stderrLine(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}
func isDirectory(_ url: URL) -> Bool {
    var d: ObjCBool = false
    return fm.fileExists(atPath: url.path, isDirectory: &d) && d.boolValue
}
func fileURL(_ value: String) -> URL {
    URL(fileURLWithPath: (value as NSString).expandingTildeInPath).standardizedFileURL
}
func canonical(_ url: URL) -> URL {
    var current = url.standardizedFileURL
    var suffix: [String] = []
    while !fm.fileExists(atPath: current.path) && current.path != "/" {
        suffix.insert(current.lastPathComponent, at: 0)
        current.deleteLastPathComponent()
    }
    var result = current.resolvingSymlinksInPath()
    for part in suffix { result.appendPathComponent(part) }
    return result.standardizedFileURL
}
func frameIndex(_ name: String) -> Int? {
    guard name.hasPrefix("frame_"), name.hasSuffix(".png") else { return nil }
    let digits = name.dropFirst(6).dropLast(4)
    guard !digits.isEmpty, digits.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
    return Int(digits)
}
func frames(_ dir: URL) throws -> [URL] {
    let names = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("frame_") && $0.hasSuffix(".png") }
    var indexed: [(Int, String)] = []
    for name in names {
        guard let i = frameIndex(name) else { throw Failure("Invalid frame name: \(dir.appendingPathComponent(name).path)") }
        indexed.append((i, name))
    }
    indexed.sort { $0.0 < $1.0 }
    for i in indexed.indices.dropFirst() {
        guard indexed[i].0 != indexed[i-1].0 else { throw Failure("Duplicate frame index in \(dir.path): \(indexed[i].1)") }
    }
    return indexed.map { dir.appendingPathComponent($0.1) }
}
func subdirectories(_ dir: URL) throws -> [URL] {
    try fm.contentsOfDirectory(atPath: dir.path).sorted().compactMap { name in
        let child = dir.appendingPathComponent(name)
        return !name.hasPrefix(".") && isDirectory(child) ? child : nil
    }
}

func draw(_ url: URL, into buffer: CVPixelBuffer, width: Int, height: Int) throws {
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(src, 0, nil),
          image.width == width, image.height == height,
          let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                              bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
    else { throw Failure("Invalid PNG or buffer: \(url.path)") }
    ctx.setBlendMode(.copy)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
}

func encode(_ dir: URL, to url: URL, width: Int, height: Int, count: Int, overwrite: Bool) throws {
    let sequence = try frames(dir)
    let temp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mov")
    defer { try? fm.removeItem(at: temp) }
    let writer = try AVAssetWriter(outputURL: temp, fileType: .mov)
    let compression: [String: Any] = [
        AVVideoAverageBitRateKey: width * height >= 1248 * 1664 ? 12_000_000 : 8_000_000, AVVideoExpectedSourceFrameRateKey: 24,
        AVVideoAllowFrameReorderingKey: false,
        kVTCompressionPropertyKey_TargetQualityForAlpha as String: 1.0,
        kVTCompressionPropertyKey_AlphaChannelMode as String: kVTAlphaChannelMode_PremultipliedAlpha
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.hevcWithAlpha, AVVideoWidthKey: width,
        AVVideoHeightKey: height, AVVideoCompressionPropertiesKey: compression
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: format, kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height, kCVPixelBufferIOSurfacePropertiesKey as String: [:]
    ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? Failure("startWriting") }
    writer.startSession(atSourceTime: .zero)
    for i in 0..<count {
        let deadline = Date().addingTimeInterval(30)
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing, Date() < deadline else { throw writer.error ?? Failure("writer stalled") }
            Thread.sleep(forTimeInterval: 0.002)
        }
        try autoreleasepool {
            var pixel: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool,
                  CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == 0, let pixel else { throw Failure("pool") }
            try draw(sequence[i], into: pixel, width: width, height: height)
            guard adaptor.append(pixel, withPresentationTime: CMTime(value: Int64(i), timescale: 24))
            else { throw writer.error ?? Failure("append \(i)") }
        }
    }
    writer.endSession(atSourceTime: CMTime(value: Int64(count), timescale: 24))
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    guard writer.status == .completed else { throw writer.error ?? Failure("finish") }
    try verify(temp, count: count, width: width, height: height, dir: dir)
    if overwrite {
        guard rename(temp.path, url.path) == 0 else { throw Failure("rename failed") }
    } else {
        guard link(temp.path, url.path) == 0 else { throw Failure("Cannot create output without overwriting: \(url.path)") }
    }
}

func verify(_ url: URL, count: Int, width: Int, height: Int, dir: URL) throws {
    let sequence = try frames(dir)
    let asset = AVURLAsset(url: url)
    guard let track = asset.tracks(withMediaType: .video).first,
          let description = track.formatDescriptions.first,
          CMFormatDescriptionGetMediaSubType(description as! CMFormatDescription) == kCMVideoCodecType_HEVC,
          track.hasMediaCharacteristic(.containsAlphaChannel),
          track.naturalSize == CGSize(width: width, height: height),
          abs(asset.duration.seconds - Double(count)/24) < 0.001 else { throw Failure("Invalid metadata: \(url)") }
    let mode = CMFormatDescriptionGetExtension(description as! CMFormatDescription,
                                              extensionKey: kCMFormatDescriptionExtension_AlphaChannelMode)
    guard mode as? String == kCMFormatDescriptionAlphaChannelMode_PremultipliedAlpha as String
    else { throw Failure("Unexpected alpha mode \(String(describing: mode))") }
    let reader = try AVAssetReader(asset: asset)
    let samples = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: format])
    reader.add(samples)
    guard reader.startReading() else { throw reader.error ?? Failure("reader") }
    var frames = 0
    var minClear = Int.max, minSolid = Int.max, maxSolid = 0
    while let sample = samples.copyNextSampleBuffer() {
        try autoreleasepool {
            if CMSampleBufferGetNumSamples(sample) == 0 { return }
            guard let pixel = CMSampleBufferGetImageBuffer(sample),
                  CVPixelBufferGetPixelFormatType(pixel) == format,
                  CVPixelBufferGetWidth(pixel) == width, CVPixelBufferGetHeight(pixel) == height
            else { throw Failure("Invalid decoded frame \(frames)") }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard abs(pts - Double(frames)/24) < 0.001
            else { throw Failure("Unexpected timestamp at \(frames): \(pts)") }
            CVPixelBufferLockBaseAddress(pixel, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
            let base = CVPixelBufferGetBaseAddress(pixel)!.assumingMemoryBound(to: UInt8.self)
            let strideBytes = CVPixelBufferGetBytesPerRow(pixel)
            var clear = 0, solid = 0
            for y in stride(from: 0, to: CVPixelBufferGetHeight(pixel), by: 2) {
                for x in stride(from: 0, to: CVPixelBufferGetWidth(pixel), by: 2) {
                    let alpha = base[y*strideBytes+x*4+3]
                    if alpha <= 2 { clear += 1 }
                    if alpha >= 250 { solid += 1 }
                }
            }
            guard clear > 0, solid > 0 else { throw Failure("Invalid alpha at frame \(frames)") }
            minClear = min(minClear, clear); minSolid = min(minSolid, solid); maxSolid = max(maxSolid, solid)
            frames += 1
        }
    }
    guard reader.status == .completed, frames == count else { throw Failure("Unexpected count \(frames)") }
    print(dir.lastPathComponent, "all decoded frames sampled alpha: min transparent=\(minClear), opaque range=\(minSolid)...\(maxSolid)")
    print(dir.lastPathComponent, "hvc1 premultiplied alpha", frames, "frames", asset.duration.seconds, "s")
    let item = AVPlayerItem(asset: asset)
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: format])
    item.add(output)
    let player = AVPlayer(playerItem: item)
    defer { player.replaceCurrentItem(with: nil) }
    var primed = false
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        if item.status == .failed { throw item.error ?? Failure("AVPlayer failed") }
        if !primed, player.status == .readyToPlay {
            primed = true
            player.preroll(atRate: 1) { _ in }
        }
        guard let pixel = output.copyPixelBuffer(forItemTime: .zero, itemTimeForDisplay: nil) else { continue }
        guard CVPixelBufferGetPixelFormatType(pixel) == format else { throw Failure("Expected BGRA") }
        let w = CVPixelBufferGetWidth(pixel), h = CVPixelBufferGetHeight(pixel)
        guard w == width, h == height else { throw Failure("Unexpected AVPlayer dimensions") }
        var ref: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, format, nil, &ref)
        guard let ref else { throw Failure("reference buffer") }
        try draw(sequence[0], into: ref, width: w, height: h)
        for b in [ref,pixel] { CVPixelBufferLockBaseAddress(b, .readOnly) }
        defer { for b in [ref,pixel] { CVPixelBufferUnlockBaseAddress(b, .readOnly) } }
        var clear = 0, solid = 0, edges = 0, error = 0, excess = 0, green = 0
        for y in 0..<h {
            func row(_ b: CVPixelBuffer) -> UnsafeMutablePointer<UInt8> {
                CVPixelBufferGetBaseAddress(b)!.advanced(by: y*CVPixelBufferGetBytesPerRow(b)).assumingMemoryBound(to: UInt8.self)
            }
            let p = row(pixel), r = row(ref)
            for x in stride(from: 0, to: w*4, by: 4) {
                let alpha = Int(p[x+3])
                if alpha == 0 { clear += 1 }
                if alpha == 255 { solid += 1 }
                if (8...247).contains(r[x+3]) {
                    edges += 1
                    for c in x...x+2 { error += abs(Int(p[c])-Int(r[c])) }
                    let rb = max(Int(p[x]), Int(p[x+2]))
                    if max(rb,Int(p[x+1])) > alpha+16 { excess += 1 }
                    if Int(p[x+1]) > rb+24 { green += 1 }
                }
            }
        }
        guard clear > 0, solid > 0, edges > 0 else { throw Failure("Missing transparency or subject") }
        let mae = Double(error)/Double(edges*3)
        print("AVPlayer BGRA frame 0 alpha min=0 max=255 transparent=\(clear) opaque=\(solid) edgePixels=\(edges) RGB_MAE=\(mae) RGB>A+16=\(excess) greenExcess=\(green)")
        guard mae < 20, excess*10 < edges, green*10 < edges else { throw Failure("Check edge premultiplication") }
        return
    }
    throw Failure("AVPlayer BGRA timed out for \(url)")
}
func audit(_ dir: URL, width: Int, height: Int, count: Int) throws {
    let sequence = try frames(dir)
    var pixel: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, format, nil, &pixel)
    guard let pixel else { throw Failure("audit buffer") }
    var clear = 0, solid = 0, invalid = 0, green = 0
    for i in 0..<count {
        try autoreleasepool {
            try draw(sequence[i], into: pixel, width: width, height: height)
            CVPixelBufferLockBaseAddress(pixel, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
            var transparent = 0, opaque = 0
            for y in 0..<height {
                let p = CVPixelBufferGetBaseAddress(pixel)!.advanced(by: y*CVPixelBufferGetBytesPerRow(pixel)).assumingMemoryBound(to: UInt8.self)
                for x in stride(from: 0, to: width*4, by: 4) {
                    let a = p[x+3], rb = max(p[x],p[x+2])
                    if a == 0 { transparent += 1 }
                    if a == 255 { opaque += 1 }
                    if max(rb,p[x+1]) > a { invalid += 1 }
                    if a < 255 && Int(p[x+1]) > Int(rb)+24 { green += 1 }
                }
            }
            guard transparent > 0, opaque > 0 else { throw Failure("Empty or opaque frame \(i)") }
            clear += transparent
            solid += opaque
        }
    }
    print(dir.lastPathComponent, count, "PNG frames alpha=0...255 transparent=\(clear) opaque=\(solid) RGB>A=\(invalid) partialGreenExcess=\(green)")
    guard invalid == 0 else { throw Failure("Invalid premultiplication") }
}

do {
    let argv = Array(CommandLine.arguments.dropFirst())
    if argv.contains("--help") || argv.contains("-h") {
        print(usage)
        exit(0)
    }
    var positional: [String] = []
    var outputArg: String?
    var selected: [String] = []
    var flags = Set<String>()
    let allowed = Set(["--desk-only", "--2k", "--overwrite", "--allow-default-output", "--audit-png", "--verify-only"])
    var i = 0
    while i < argv.count {
        let arg = argv[i]
        if arg == "--output-dir" || arg.hasPrefix("--output-dir=") || arg == "--state" {
            let value: String
            if arg.hasPrefix("--output-dir=") {
                value = String(arg.dropFirst("--output-dir=".count))
            } else {
                i += 1
                guard i < argv.count else { throw Failure("Missing value for " + arg) }
                value = argv[i]
            }
            guard !value.isEmpty, !value.hasPrefix("--") else { throw Failure("Missing value for " + arg) }
            if arg == "--state" { selected.append(value) }
            else {
                guard outputArg == nil else { throw Failure("--output-dir may only be specified once") }
                outputArg = value
            }
        } else if allowed.contains(arg) {
            flags.insert(arg)
        } else if arg.hasPrefix("-") {
            throw Failure("Unknown option: " + arg)
        } else {
            positional.append(arg)
        }
        i += 1
    }
    let auditing = flags.contains("--audit-png")
    let verifying = flags.contains("--verify-only")
    guard !(auditing && verifying) else { throw Failure("Choose either --audit-png or --verify-only") }
    guard positional.count == 1 else { throw Failure("Specify exactly one source directory.") }
    guard auditing || outputArg != nil else {
        throw Failure("--output-dir <directory> is required. No files were written. There is no default output directory.")
    }
    let source = fileURL(positional[0])
    guard isDirectory(source) else { throw Failure("Source directory does not exist: " + source.path) }
    let dest = outputArg.map { canonical(fileURL($0)) }
    let overwrite = flags.contains("--overwrite")

    if let dest, !auditing && !verifying {
        let protected = dest.pathComponents.contains("office_2k_v1") ||
            dest.pathComponents.contains("desktop_pet_v1") ||
            dest.path.contains(".app/Contents/")
        if protected && !flags.contains("--allow-default-output") {
            throw Failure("Refusing to write to a built-in pack or app bundle: \(dest.path). Choose a custom output directory, or explicitly pass --allow-default-output.")
        }
        if protected { stderrLine("Warning: writing to a built-in pack or app bundle: " + dest.path) }
    }

    struct Job {
        let name: String
        let dir: URL
        let width: Int
        let height: Int
        let count: Int
    }
    var discovered: [String: URL] = [:]
    func collect(_ root: URL, filter: (String) -> Bool = { _ in true }) throws {
        for dir in try subdirectories(root) {
            let name = dir.lastPathComponent
            if filter(name), !(try frames(dir)).isEmpty { discovered[name] = dir }
        }
    }
    let legacy = source.appendingPathComponent("png_sequences")
    let legacy2K = source.appendingPathComponent("png_sequences_2k")
    if !(try frames(source)).isEmpty {
        discovered[source.lastPathComponent] = source
    } else if flags.contains("--2k") {
        guard isDirectory(legacy2K) else { throw Failure("Missing directory: " + legacy2K.path) }
        if isDirectory(legacy) { try collect(legacy, filter: { !$0.hasPrefix("desk_") }) }
        try collect(legacy2K)
    } else if isDirectory(legacy) {
        try collect(legacy)
    } else {
        try collect(source)
    }
    for name in selected {
        guard discovered[name] != nil else { throw Failure("No frame_*.png files found for state: " + name) }
    }
    var names = discovered.keys.sorted { a, b in
        let order = desk + roam
        let ai = order.firstIndex(of: a) ?? order.count
        let bi = order.firstIndex(of: b) ?? order.count
        return ai == bi ? a < b : ai < bi
    }
    if !selected.isEmpty { names = names.filter { selected.contains($0) } }
    if flags.contains("--desk-only") { names = names.filter { $0.hasPrefix("desk_") } }
    guard !names.isEmpty else { throw Failure("No frame_*.png sequences found in " + source.path) }

    // Validate every input and destination before writing any output.
    var jobs: [Job] = []
    for name in names {
        let dir = discovered[name]!
        let sequence = try frames(dir)
        var width = 0, height = 0
        for (index, frame) in sequence.enumerated() {
            guard let src = CGImageSourceCreateWithURL(frame as CFURL, nil),
                  let type = CGImageSourceGetType(src), (type as String) == "public.png",
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int,
                  let h = props[kCGImagePropertyPixelHeight] as? Int
            else { throw Failure("Cannot read PNG: " + frame.path) }
            if index == 0 { width = w; height = h }
            guard w == width, h == height else {
                throw Failure("Inconsistent dimensions: \(frame.path) is \(w)x\(h), expected \(width)x\(height)")
            }
            guard props[kCGImagePropertyHasAlpha] as? Bool == true else {
                throw Failure("PNG has no alpha channel: " + frame.path)
            }
        }
        guard width > 0, height > 0, width % 2 == 0, height % 2 == 0 else {
            throw Failure("HEVC requires even dimensions; \(name) is \(width)x\(height). Resize or pad the source PNGs.")
        }
        if let dest, !auditing {
            let url = dest.appendingPathComponent(name + ".mov")
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            if let attrs {
                guard attrs[.type] as? FileAttributeType == .typeRegular else {
                    throw Failure("Output is not a regular file: " + url.path)
                }
                if !verifying && !overwrite {
                    throw Failure("Output already exists: \(url.path). Choose another directory or pass --overwrite.")
                }
            }
        }
        jobs.append(Job(name: name, dir: dir, width: width, height: height, count: sequence.count))
    }
    if let dest, !auditing && !verifying {
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
    }
    for job in jobs {
        try autoreleasepool {
            print(job.name, "source", job.width, "x", job.height, job.count, "frames")
            fflush(stdout)
            if auditing {
                try audit(job.dir, width: job.width, height: job.height, count: job.count)
            } else if let dest {
                let url = dest.appendingPathComponent(job.name + ".mov")
                if verifying {
                    try verify(url, count: job.count, width: job.width, height: job.height, dir: job.dir)
                } else {
                    try encode(job.dir, to: url, width: job.width, height: job.height, count: job.count, overwrite: overwrite)
                    print("Encoded", url.path)
                    fflush(stdout)
                }
            }
        }
    }
} catch let error as Failure {
    stderrLine("Error: " + error.reason)
    stderrLine(usage)
    exit(1)
} catch { stderrLine("Error: \(error)"); exit(1) }
