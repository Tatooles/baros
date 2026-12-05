#!/usr/bin/env swift
// Turn a screen recording into a looping GIF with AVFoundation and ImageIO, which ship with
// macOS. This Mac has no ffmpeg, so prepare-video.sh calls this instead.
// Usage: video-to-gif.swift <in.mp4> <out.gif> [fps=5] [width=360]
import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 3 else {
    FileHandle.standardError.write("usage: video-to-gif.swift <in.mp4> <out.gif> [fps=5] [width=360]\n".data(using: .utf8)!)
    exit(2)
}
let fps = args.count > 3 ? Double(args[3]) ?? 5 : 5
let width = args.count > 4 ? Double(args[4]) ?? 360 : 360

let asset = AVURLAsset(url: URL(fileURLWithPath: args[1]))
let duration = try await asset.load(.duration).seconds
let generator = AVAssetImageGenerator(asset: asset)
generator.appliesPreferredTrackTransform = true
generator.maximumSize = CGSize(width: width, height: width * 4)
generator.requestedTimeToleranceBefore = .zero
generator.requestedTimeToleranceAfter = .zero

let count = max(1, Int(duration * fps))
guard let destination = CGImageDestinationCreateWithURL(
    URL(fileURLWithPath: args[2]) as CFURL, UTType.gif.identifier as CFString, count, nil
) else { fatalError("can't write \(args[2])") }
CGImageDestinationSetProperties(destination, [
    kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
] as CFDictionary)
let frameProperties = [
    kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps],
] as CFDictionary

for index in 0..<count {
    let time = CMTime(seconds: Double(index) / fps, preferredTimescale: 600)
    let (image, _) = try await generator.image(at: time)
    CGImageDestinationAddImage(destination, image, frameProperties)
}
guard CGImageDestinationFinalize(destination) else { fatalError("GIF encode failed") }
print("\(count) frames at \(fps) fps, \(Int(width)) px wide")
