import AppKit

/// Draws the iconset of the bundle, so that no picture has to be kept in the repository.
enum Icon {
  struct NotDrawn: Error {}

  static func write(to folder: String) throws {
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    for points in [16, 32, 128, 256, 512] {
      for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let url = URL(fileURLWithPath: folder)
          .appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
        try png(pixels: points * scale).write(to: url)
      }
    }
  }

  /// An envelope on a blue rounded square.
  private static func png(pixels: Int) throws -> Data {
    guard
      let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw NotDrawn() }
    let side = CGFloat(pixels)
    let square = CGRect(x: 0, y: 0, width: side, height: side).insetBy(
      dx: side * 0.08, dy: side * 0.08)
    context.setFillColor(red: 0.13, green: 0.42, blue: 0.86, alpha: 1)
    context.addPath(
      CGPath(
        roundedRect: square, cornerWidth: side * 0.2, cornerHeight: side * 0.2, transform: nil))
    context.fillPath()
    let letter = CGRect(x: side * 0.22, y: side * 0.31, width: side * 0.56, height: side * 0.38)
    context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 1)
    context.setLineWidth(max(1, side * 0.045))
    context.setLineJoin(.round)
    context.stroke(letter)
    context.move(to: CGPoint(x: letter.minX, y: letter.maxY))
    context.addLine(to: CGPoint(x: letter.midX, y: letter.midY))
    context.addLine(to: CGPoint(x: letter.maxX, y: letter.maxY))
    context.strokePath()
    guard let image = context.makeImage(),
      let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { throw NotDrawn() }
    return data
  }
}
