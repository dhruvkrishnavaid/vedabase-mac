// Redraws VedaBase's "V" as vector curves. Usage: swift icon.swift out.png
import AppKit

let size = 1024
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Draw in the original icon's 256-point layout, y pointing down.
ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: CGFloat(size) / 256, y: -CGFloat(size) / 256)

let v = CGMutablePath()
func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
func c(_ a: CGPoint, _ b: CGPoint, _ to: CGPoint) { v.addCurve(to: to, control1: a, control2: b) }
v.move(to: p(24, 137))
c(p(8, 138), p(3, 124), p(6, 108))       // left curl, outer edge
c(p(14, 75), p(70, 40), p(131, 43))      // top sweep
c(p(136, 44), p(134, 49), p(128, 52))
c(p(112, 58), p(106, 74), p(103, 96))    // left stroke, inner edge
c(p(99, 128), p(91, 165), p(92, 197))
c(p(125, 160), p(185, 90), p(220, 40))   // right stroke, inner edge
c(p(228, 27), p(222, 20), p(212, 29))
c(p(208, 32), p(204, 28), p(209, 23))
c(p(224, 7), p(251, 9), p(250, 27))      // right curl
c(p(249, 50), p(160, 160), p(103, 232))
c(p(94, 243), p(76, 245), p(75, 231))    // foot
c(p(72, 190), p(84, 115), p(98, 67))
c(p(102, 52), p(88, 52), p(70, 59))      // top sweep, underside
c(p(40, 72), p(16, 103), p(19, 119))
c(p(20, 128), p(33, 122), p(32, 130))
c(p(32, 134), p(29, 137), p(24, 137))
v.closeSubpath()

ctx.setLineJoin(.round)
ctx.addPath(v)
ctx.setStrokeColor(CGColor(red: 0.80, green: 0.10, blue: 0.05, alpha: 1))
ctx.setLineWidth(9)
ctx.strokePath()

ctx.saveGState()
ctx.addPath(v)
ctx.clip()
let gold = CGGradient(colorsSpace: nil, colors: [
    CGColor(red: 1.00, green: 0.97, blue: 0.45, alpha: 1),
    CGColor(red: 1.00, green: 0.72, blue: 0.08, alpha: 1)] as CFArray, locations: nil)!
ctx.drawLinearGradient(gold, start: p(128, 30), end: p(128, 245), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
ctx.restoreGState()

let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
