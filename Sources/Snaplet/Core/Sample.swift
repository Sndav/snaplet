import AppKit

enum Sample {
    static func receipt() throws -> CGImage {
        let width = 1340
        let height = 660
        let context = try Renderer.bitmap(width: width, height: height)
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        func label(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat = 40,
                   color: NSColor = .ink, weight: NSFont.Weight = .regular) {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: size, weight: weight),
                .foregroundColor: color
            ]
            (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attributes)
        }
        label("订单详情", x: 72, y: 50, size: 54, weight: .bold)
        NSColor(rgb: 0xDEFAEF).setFill()
        NSBezierPath(roundedRect: CGRect(x: 1076, y: 52, width: 192, height: 80),
                     xRadius: 40, yRadius: 40).fill()
        label("已支付", x: 1112, y: 66, color: NSColor(rgb: 0x14765A))
        context.setFillColor(NSColor(rgb: 0xE4E9F0).cgColor)
        for y in [176, 458] {
            context.fill(CGRect(x: 72, y: y, width: 1196, height: 2))
        }
        let muted = NSColor(rgb: 0x667386)
        label("商品名称", x: 72, y: 230, color: muted)
        label("收件邮箱", x: 72, y: 340, color: muted)
        label("实付金额", x: 72, y: 530, color: muted)
        label("桌面支架 × 1", x: 366, y: 230)
        label("snaplet@example.com", x: 366, y: 340)
        label("¥ 129.00", x: 364, y: 510, size: 64, weight: .bold)
        guard let image = context.makeImage() else { throw PictureError.allocation }
        return image
    }
}
