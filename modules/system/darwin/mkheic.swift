import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Build appearance-linked dynamic HEIC wallpapers (Light = index 0, Dark = index 1).
// Usage: mkheic <light.png> <dark.png> <out.heic> [...]
let args = Array(CommandLine.arguments.dropFirst())
guard !args.isEmpty, args.count.isMultiple(of: 3) else {
    fputs("usage: mkheic <light.png> <dark.png> <out.heic> [...]\n", stderr)
    exit(1)
}

func loadImage(_ url: URL) -> CGImage {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        fputs("error: failed to load \(url.path)\n", stderr)
        exit(1)
    }
    return img
}

func makeAppearanceMetadata() -> CGImageMetadata {
    let plistDict: [String: Int] = ["l": 0, "d": 1]
    guard let plistData = try? PropertyListSerialization.data(
        fromPropertyList: plistDict,
        format: .binary,
        options: 0
    ) else {
        fputs("error: failed to serialize appearance plist\n", stderr)
        exit(1)
    }
    let aprValue = plistData.base64EncodedString()

    let meta = CGImageMetadataCreateMutable()
    let ns = "http://ns.apple.com/namespace/1.0/" as CFString
    let prefix = "apple_desktop" as CFString
    guard CGImageMetadataRegisterNamespaceForPrefix(meta, ns, prefix, nil),
          let tag = CGImageMetadataTagCreate(ns, prefix, "apr" as CFString, .string, aprValue as CFString),
          CGImageMetadataSetTagWithPath(meta, nil, "apple_desktop:apr" as CFString, tag) else {
        fputs("error: failed to set apple_desktop:apr XMP metadata\n", stderr)
        exit(1)
    }
    return meta
}

let meta = makeAppearanceMetadata()
let opts: [CFString: Any] = [
    kCGImageDestinationLossyCompressionQuality: 1.0,
]

for i in stride(from: 0, to: args.count, by: 3) {
    let lightURL = URL(fileURLWithPath: args[i])
    let darkURL = URL(fileURLWithPath: args[i + 1])
    let outURL = URL(fileURLWithPath: args[i + 2])

    let light = loadImage(lightURL)
    let dark = loadImage(darkURL)

    guard let dest = CGImageDestinationCreateWithURL(
        outURL as CFURL,
        UTType.heic.identifier as CFString,
        2,
        nil
    ) else {
        fputs("error: failed to create HEIC destination \(outURL.path)\n", stderr)
        exit(1)
    }

    CGImageDestinationAddImageAndMetadata(dest, light, meta, opts as CFDictionary)
    CGImageDestinationAddImage(dest, dark, opts as CFDictionary)

    guard CGImageDestinationFinalize(dest) else {
        fputs("error: failed to finalize \(outURL.path)\n", stderr)
        exit(1)
    }
}
