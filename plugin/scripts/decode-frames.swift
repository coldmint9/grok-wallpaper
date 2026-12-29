import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Usage: swift decode-frames.swift <video> <output-dir>
// Writes frame_0000.png ... as RGB PNG using AVFoundation. No FFmpeg required.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let args = CommandLine.arguments
guard args.count == 3 else { fail("Usage: decode-frames.swift <video> <output-dir>") }
let input = URL(fileURLWithPath: args[1])
let output = URL(fileURLWithPath: args[2], isDirectory: true)
try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

let asset = AVURLAsset(url: input)
guard let track = asset.tracks(withMediaType: .video).first else { fail("No video track: " + input.path) }

let reader: AVAssetReader
do { reader = try AVAssetReader(asset: asset) } catch { fail("Cannot open video: \(error)") }
let settings: [String: Any] = [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
]
let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
trackOutput.alwaysCopiesSampleData = false
guard reader.canAdd(trackOutput) else { fail("Cannot read video track") }
reader.add(trackOutput)
guard reader.startReading() else { fail("Cannot start reading: \(reader.error?.localizedDescription ?? "unknown")") }

var index = 0
while let sample = trackOutput.copyNextSampleBuffer() {
    guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    let width = CVPixelBufferGetWidth(buffer)
    let height = CVPixelBufferGetHeight(buffer)
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    guard let base = CVPixelBufferGetBaseAddress(buffer) else {
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        fail("Empty frame")
    }
    var rgb = [UInt8](repeating: 0, count: width * height * 3)
    for y in 0..<height {
        let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
        for x in 0..<width {
            let src = x * 4
            let dst = (y * width + x) * 3
            rgb[dst] = row[src + 2]
            rgb[dst + 1] = row[src + 1]
            rgb[dst + 2] = row[src]
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
    let data = Data(rgb)
    guard let provider = CGDataProvider(data: data as CFData),
          let image = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 24,
            bytesPerRow: width * 3,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
          ) else { fail("Cannot build image") }
    let url = output.appendingPathComponent(String(format: "frame_%04d.png", index))
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fail("Cannot write " + url.path)
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fail("PNG write failed: " + url.path) }
    index += 1
}
if reader.status == .failed { fail("Decode failed: \(reader.error?.localizedDescription ?? "unknown")") }
if index == 0 { fail("No frames decoded") }
print(index)
