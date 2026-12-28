import Foundation
import AVFoundation
import ImageIO
import CoreGraphics

struct Item: Decodable {
    let path: String
    let kind: String
}
struct Failure: Error { let message: String; init(_ m: String) { message = m } }

func alphaRange(_ image: CGImage) throws -> (Int, Int) {
    let scale = min(1.0, 512.0 / Double(max(image.width, image.height)))
    let w = max(1, Int(Double(image.width) * scale))
    let h = max(1, Int(Double(image.height) * scale))
    var data = [UInt8](repeating: 0, count: w*h*4)
    return try data.withUnsafeMutableBytes { raw in
        guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w*4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { throw Failure("Cannot inspect image pixels") }
        ctx.setBlendMode(.copy)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let p = raw.bindMemory(to: UInt8.self)
        var lo = 255, hi = 0
        for i in stride(from: 3, to: p.count, by: 4) {
            lo = min(lo, Int(p[i])); hi = max(hi, Int(p[i]))
        }
        return (lo, hi)
    }
}

func inspect(_ item: Item) throws -> [String: Any] {
    let url = URL(fileURLWithPath: item.path)
    if item.kind == "image" || item.kind == "mask" {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(src) > 0,
              CGImageSourceGetStatus(src) == .statusComplete,
              let image = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete
        else { throw Failure("Image cannot be decoded") }
        if item.kind == "mask" {
            let alpha = try alphaRange(image)
            guard alpha.1 > 0 else { throw Failure("Window mask has no visible alpha") }
        }
        return ["width": image.width, "height": image.height]
    }

    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    guard asset.isReadable else { throw Failure("Media cannot be read") }
    let duration = asset.duration.seconds
    guard duration.isFinite, duration > 0 else { throw Failure("Media has no valid duration") }

    if item.kind == "audio" {
        guard let track = asset.tracks(withMediaType: .audio).first else { throw Failure("No audio track") }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
        guard reader.canAdd(output) else { throw Failure("Cannot decode audio") }
        reader.add(output)
        guard reader.startReading() else { throw Failure(reader.error?.localizedDescription ?? "Cannot start audio reader") }
        var count = 0
        while let sample = output.copyNextSampleBuffer() { count += CMSampleBufferGetNumSamples(sample) }
        guard reader.status == .completed, count > 0 else {
            throw Failure(reader.error?.localizedDescription ?? "Audio decoding failed")
        }
        return ["duration": duration]
    }

    guard let track = asset.tracks(withMediaType: .video).first,
          let raw = track.formatDescriptions.first else { throw Failure("No video track") }
    let desc = raw as! CMFormatDescription
    let subtype = CMFormatDescriptionGetMediaSubType(desc)
    let codec: String
    switch subtype {
    case kCMVideoCodecType_HEVC: codec = "hevc"
    case kCMVideoCodecType_H264: codec = "h264"
    default: throw Failure("Video must use H.264 or HEVC")
    }
    let dimensions = CMVideoFormatDescriptionGetDimensions(desc)
    let width = Int(dimensions.width), height = Int(dimensions.height)
    guard width > 0, height > 0 else { throw Failure("Invalid video dimensions") }
    let transparent = item.kind == "alpha"
    if transparent {
        guard codec == "hevc", track.hasMediaCharacteristic(.containsAlphaChannel) else {
            throw Failure("Transparent video must be HEVC with an alpha channel")
        }
    }

    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ])
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { throw Failure("Cannot decode video") }
    reader.add(output)
    guard reader.startReading() else { throw Failure(reader.error?.localizedDescription ?? "Cannot start video reader") }
    var count = 0
    var lastEnd = 0.0
    while let sample = output.copyNextSampleBuffer() {
        try autoreleasepool {
            if CMSampleBufferGetNumSamples(sample) == 0 { return }
            guard let pixel = CMSampleBufferGetImageBuffer(sample) else { throw Failure("Video frame cannot be decoded") }
            guard CVPixelBufferGetWidth(pixel) == width, CVPixelBufferGetHeight(pixel) == height else {
                throw Failure("Video frame dimensions changed")
            }
            if transparent {
                guard CVPixelBufferGetPixelFormatType(pixel) == kCVPixelFormatType_32BGRA else {
                    throw Failure("Cannot read decoded alpha")
                }
                CVPixelBufferLockBaseAddress(pixel, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
                guard let base = CVPixelBufferGetBaseAddress(pixel)?.assumingMemoryBound(to: UInt8.self) else {
                    throw Failure("Cannot read video pixels")
                }
                let strideBytes = CVPixelBufferGetBytesPerRow(pixel)
                var clear = false, visible = false
                // Check every pixel only if the sampled grid misses transparency or subject.
                for y in stride(from: 0, to: height, by: 2) {
                    for x in stride(from: 0, to: width, by: 2) {
                        let a = base[y*strideBytes+x*4+3]
                        if a < 250 { clear = true }
                        if a > 5 { visible = true }
                    }
                    if clear && visible { break }
                }
                if !clear || !visible {
                    for y in 0..<height {
                        for x in 0..<width {
                            let a = base[y*strideBytes+x*4+3]
                            if a < 250 { clear = true }
                            if a > 5 { visible = true }
                        }
                        if clear && visible { break }
                    }
                }
                guard clear && visible else {
                    throw Failure("Frame \(count) is fully opaque or fully transparent")
                }
            }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            let dur = CMSampleBufferGetDuration(sample).seconds
            if pts.isFinite { lastEnd = max(lastEnd, pts + (dur.isFinite && dur > 0 ? dur : 0)) }
            count += 1
        }
    }
    guard reader.status == .completed, count > 0 else {
        throw Failure(reader.error?.localizedDescription ?? "Video decoding failed")
    }
    let fps = Double(track.nominalFrameRate)
    let tolerance = max(0.1, fps > 0 ? 2.0 / fps : 0.1)
    guard lastEnd >= duration - tolerance else { throw Failure("Video ends before its declared duration") }
    return ["width": width, "height": height, "codec": codec, "frames": count,
            "duration": duration, "fps": fps, "alpha": transparent]
}

do {
    let args = CommandLine.arguments
    guard args.count == 2 else { throw Failure("Usage: validate-media <manifest.json>") }
    let items = try JSONDecoder().decode([Item].self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
    var results: [[String: Any]] = []
    for item in items {
        let result: [String: Any] = autoreleasepool {
            do {
                var value = try inspect(item)
                value["path"] = item.path
                value["ok"] = true
                return value
            } catch let e as Failure {
                return ["path": item.path, "ok": false, "error": e.message]
            } catch {
                return ["path": item.path, "ok": false, "error": error.localizedDescription]
            }
        }
        results.append(result)
        if result["ok"] as? Bool == false { break }
    }
    let data = try JSONSerialization.data(withJSONObject: results)
    FileHandle.standardOutput.write(data)
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
