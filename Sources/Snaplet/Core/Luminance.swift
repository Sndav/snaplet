import CoreGraphics

/// The brightness of every pixel, from 0 to 255, with the origin at the top left.
struct Luminance {
    let width: Int
    let height: Int
    let pixels: [UInt8]

    /// `side` limits the longer side; larger pictures are reduced.
    init(_ image: CGImage, side: Int = .max) throws {
        let scale = min(1, CGFloat(side) / CGFloat(max(image.width, image.height)))
        let width = max(1, Int(CGFloat(image.width) * scale)), height = max(1, Int(CGFloat(image.height) * scale))
        var pixels = [UInt8](repeating: 0, count: width * height)
        try pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw PictureError.allocation }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    func value(at point: CGPoint) -> UInt8? {
        let x = Int(point.x.rounded(.down)), y = Int(point.y.rounded(.down))
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        return pixels[y * width + x]
    }

    /// The direction of the text rows, up to 6° from the horizontal, in radians.
    /// Rows are sharpest when the picture is projected along them.
    func skew() -> CGFloat {
        var edges: [(x: Float, y: Float)] = []
        for y in 0..<height {
            for x in 1..<width where abs(Int(pixels[y * width + x]) - Int(pixels[y * width + x - 1])) > 40 {
                edges.append((Float(x), Float(y)))
            }
        }
        guard edges.count > 100 else { return 0 }
        let step = max(1, edges.count / 40_000)
        let sample = stride(from: 0, to: edges.count, by: step).map { edges[$0] }
        let reach = width / 8 + 2
        func score(_ degrees: Float) -> Int {
            let slope = tanf(degrees * .pi / 180)
            var rows = [Int](repeating: 0, count: height + 2 * reach)
            for edge in sample {
                rows[max(0, min(rows.count - 1, Int(edge.y - edge.x * slope) + reach))] += 1
            }
            return rows.reduce(0) { $0 + $1 * $1 }
        }
        let angles = stride(from: Float(-6), through: 6, by: 0.25).map { ($0, score($0)) }
        // A flat picture wins a tie.
        guard let best = angles.max(by: { $0.1 < $1.1 }), best.1 > score(0) * 21 / 20 else { return 0 }
        return CGFloat(best.0) * .pi / 180
    }
}
