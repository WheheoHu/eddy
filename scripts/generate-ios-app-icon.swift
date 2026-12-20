// Run with "swift scripts/generate-ios-app-icon.swift" after changing the approved master.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let apple = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("apple")
let master = apple.appendingPathComponent("Artwork/AppIcon.png")
let asset = apple.appendingPathComponent("EddyMobile/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
let source = CGImageSourceCreateWithURL(master as CFURL, nil)!
let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!

// The tile occupies the central 1024 pixels of the 1254px master. Keep its
// native resolution and extend the navy background under iOS's corner mask.
let side = 1024
precondition(image.width == 1254 && image.height == 1254, "Check the new master's tile bounds")
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let navy = CGColor(colorSpace: space, components: [5 / 255, 29 / 255, 57 / 255, 1])!
let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
context.setFillColor(navy)
context.fill(CGRect(x: 0, y: 0, width: side, height: side))
let origin = (side - image.width) / 2
context.draw(image, in: CGRect(x: origin, y: origin, width: image.width, height: image.height))

// Feather only the paper texture beyond the mark so the old rounded
// outline cannot show through near the edges of the system mask.
let edge = CGGradient(colorsSpace: space, colors: [navy.copy(alpha: 0)!, navy] as CFArray, locations: nil)!
let center = CGPoint(x: side / 2, y: side / 2)
context.drawRadialGradient(edge, startCenter: center, startRadius: 416,
                           endCenter: center, endRadius: 496, options: .drawsAfterEndLocation)

let png = NSMutableData()
let output = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(output, context.makeImage()!, nil)
guard CGImageDestinationFinalize(output) else { fatalError("Could not encode iOS app icon") }
try (png as Data).write(to: asset, options: .atomic)
