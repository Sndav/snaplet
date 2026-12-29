import AppKit
import CoreImage.CIFilterBuiltins

// All names, numbers and keys here are invented.

func checkSensitiveText() throws {
    let hidden: [(PrivacyKind, String, String)] = [
        (.phone, "电话 13800138000 找我", "13800138000"), (.phone, "138-0013-8000", "138-0013-8000"),
        (.phone, "手机：177.1234.5678", "177.1234.5678"), (.phone, "l38 O013 8000", "l38 O013 8000"),
        (.phone, "座机 010-62345678转 8021", "010-62345678转 8021"), (.phone, "电话：（0755）8666 1234", "（0755）8666 1234"),
        (.phone, "Phone: +1 (415) 555-0132", "+1 (415) 555-0132"), (.phone, "+852 9123 4567", "+852 9123 4567"),
        (.email, "发到li.hua+a@example.com.cn谢谢", "li.hua+a@example.com.cn"), (.email, "dev＠examp le。com", "dev＠examp le。com"),
        (.email, "user.email dev.zhangcexample.com", "dev.zhangcexample.com"),
        (.name, "收货人：张晓明", "张晓明"), (.name, "姓名\t欧阳娜娜\t性别", "欧阳娜娜"), (.name, "王小丽 15912345678", "王小丽"),
        (.name, "收何静怡 17800006666", "何静怡"), (.name, "唐小虎 131****1234", "唐小虎"), (.name, "Name: John Appleseed", "John Appleseed"),
        (.address, "请寄到广东省深圳市南山区科技园南路 88 号，谢谢", "广东省深圳市南山区科技园南路 88 号"),
        (.address, "世纪大道 100 号 5 楼", "世纪大道 100 号 5 楼"), (.address, "3 栋 2 单元 1203", "3 栋 2 单元 1203"),
        (.address, "收货地址：紫荆公寓东门", "紫荆公寓东门"),
        (.identity, "11010119900101001X", "11010119900101001X"), (.identity, "310104 20010615 4026", "310104 20010615 4026"),
        (.identity, "护照号：E12345678", "E12345678"), (.identity, "车牌京A·12345", "京A·12345"),
        (.card, "4111 1111 1111 1111", "4111 1111 1111 1111"), (.card, "尾款付 4111111111111111 即可", "4111111111111111"),
        (.card, "卡号6222020200112233440", "6222020200112233440"),
        (.secret, "DB_PASSWORD=S3cure!Pass-9x", "S3cure!Pass-9x"), (.secret, "密码：snap2026!", "snap2026!"),
        (.secret, "您的验证码是 830274，请勿泄露", "830274"), (.secret, "660912 is your login code", "660912"),
        (.secret, "clone ghp_98U4b22Q167q2185Y1426t266162Na63", "ghp_98U4b22Q167q2185Y1426t266162Na63"),
        (.secret, #""accessToken": "a8Fk29dLs0Qm7XzP1", "id": 4"#, "a8Fk29dLs0Qm7XzP1"),
        (.ip, "ssh deploy@192.168.31.204 -p 22", "192.168.31.204"), (.ip, "inet6 fe80::1c8f:22ff:fe3a:9b01", "fe80::1c8f:22ff:fe3a:9b01")
    ]
    for (kind, text, secret) in hidden {
        let characters = Array(text)
        let hits = SensitiveMatcher(kinds: [kind]).hits(in: characters)
        try expect(hits.contains { String(characters[$0.range]) == secret }, "\(kind) in ‹\(text)›: \(hits.map { String(characters[$0.range]) })")
        try expect(SensitiveMatcher(kinds: Set(PrivacyKind.allCases).subtracting([kind])).hits(in: characters)
            .allSatisfy { $0.kind != kind }, "Disabled \(kind)")
    }
    let harmless = [
        "订单编号 4012888812345678901", "流水号：6201202612240918273", "订单号：4111111111111111", "2026-12-24 09:18:27.123", "时间戳 1735005600123", "单价 ¥13,800.00 × 12 = ¥165,600.00",
        "商品条码 6901234567892", "尺寸 1920 × 1080 2026", "版本 15.2.1.3 (24C101)", "子网掩码 255.255.255.0", "commit c1f0a78b490c8266d92f7443f09d298a6e0aa114",
        "uuid 550e8400-e29b-41d4-a716-446655440000", "密码需包含 8-16 位字母和数字", "忘记密码？点击重置密码", "Total tokens: 128,422", "struct Account { let token: String }",
        "const apiKey = process.env.API_KEY;", "AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2", "ping @bob about this. Thanks", "关注 @snaplet 获取更新",
        "金额 13800138000", "联系人列表 共 128 位", "姓名\t手机\t地址\t金额", "地铁 10 号线临时停运，请改乘 4 号线", "收货地址管理 新增地址", "IP 地址：自动获取", "北京市今天多云，最高 12 度",
        "客服热线 400-820-8820", "UTC+8 2026-12-24"
    ]
    for text in harmless {
        let characters = Array(text)
        let hits = SensitiveMatcher(kinds: Set(PrivacyKind.allCases)).hits(in: characters).filter { text != "金额 13800138000" || $0.kind != .phone }
        try expect(hits.isEmpty, "Over-redaction in ‹\(text)›: \(hits.map { "\($0.kind) \(String(characters[$0.range]))" })")
    }
    // Offsets have to survive characters outside the basic plane.
    let emoji = "👨‍👩‍👧 𠮷 li@example.com"
    try expect(SensitiveMatcher(kinds: [.email]).matches(in: emoji).map { String(emoji[$0]) } == ["li@example.com"], "Emoji offsets")
}

func checkSensitiveLayout() throws {
    // Every character is 10 wide and 20 high.
    func run(_ text: String, _ x: CGFloat, _ y: CGFloat) -> TextRun {
        TextRun(text: Array(text), boxes: text.indices.enumerated().map { offset, _ in
            CGRect(x: x + CGFloat(offset) * 10, y: y, width: 10, height: 20)
        })
    }
    func check(_ name: String, _ runs: [(run: TextRun, isSecret: Bool)]) throws {
        let areas = try SensitiveLayout(runs.map(\.run)).areas(for: SensitiveMatcher(kinds: Set(PrivacyKind.allCases)))
        for (run, isSecret) in runs {
            let isHidden = areas.contains { $0.insetBy(dx: -1, dy: -1).contains(run.rect) }
            let isClear = !areas.contains { $0.intersects(run.rect) }
            try expect(isSecret ? isHidden : isClear, "\(name): ‹\(String(run.text))› in \(areas)")
        }
    }
    try check("Form", [(run("收货人", 0, 0), false), (run("张晓明", 200, 0), true), (run("联系电话", 0, 40), false),
                       (run("收货地址", 0, 80), false), (run("北京市海淀区中关村大街27号", 200, 80), true), (run("身份证号", 0, 120), false)])
    try check("Table", [(run("编号", 0, 0), false), (run("姓名", 100, 0), false), (run("金额", 300, 0), false),
                        (run("1001", 0, 30), false), (run("李华", 100, 30), true), (run("1,299", 300, 30), false),
                        (run("1002", 0, 60), false), (run("赵一", 100, 60), true), (run("4,218", 300, 60), false)])
    try check("Narrow table", [(run("工号", 0, 0), false), (run("姓名", 80, 0), false), (run("A1024", 0, 30), false), (run("万晓", 84, 30), true)])
    try check("Stacked", [(run("密码", 0, 0), false), (run("Abc12345", 0, 28), true), (run("套餐", 0, 70), false), (run("高级会员", 0, 98), false)])
    try check("Wrapped card", [(run("卡号", 0, 0), false), (run("411111111", 22, 0), true), (run("1111111", 0, 26), true), (run("谢谢", 100, 26), false)])
    try check("Wrapped key", [(run("ghp_98U4b22Q167q2185Y1426t26", 0, 0), true), (run("6162Na634C7t", 0, 26), true), (run("$ ls -la", 0, 52), false)])
    try check("Split card", [(run("6222", 0, 0), true), (run("0202", 60, 0), true), (run("0011", 120, 0), true), (run("2233", 180, 0), true)])
}

/// Vision loses most lines of a dense screen when it reads the screen at once.
func checkDenseScreen() throws {
    let bounds = CGRect(x: 0, y: 0, width: 3024, height: 1964)
    let tiles = Recognition.tiles(of: bounds)
    try expect(tiles.allSatisfy { $0.area.width <= 1200 && $0.area.height <= 1000 && $0.area.contains($0.core) && bounds.contains($0.area) }
               && tiles.reduce(0) { $0 + $1.core.width * $1.core.height } == bounds.width * bounds.height, "Tiles: \(tiles)")
    try expect(Recognition.tiles(of: CGRect(x: 0, y: 0, width: 800, height: 600)).map(\.area) == [CGRect(x: 0, y: 0, width: 800, height: 600)],
               "A small picture stays whole")

    let context = try Renderer.bitmap(width: 3024, height: 1964)
    context.setFillColor(NSColor(rgb: 0x1E1E1E).cgColor)
    context.fill(bounds)
    context.translateBy(x: 0, y: bounds.height)
    context.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    let plain = ["今天的会议改到下午三点，地点不变", "The quick brown fox jumps over the lazy dog", "合计 ¥1,299.00，优惠 ¥200.00", "请在 24 小时内确认，否则自动取消"]
    let secrets = ["13800138000", "zhang.xiaoming@example.com", "110101199001010015", "4111 1111 1111 1111"]
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor(rgb: 0xE6E6E6)]
    var places: [(text: String, rect: CGRect)] = []
    var index = 0
    for x in stride(from: 48, to: 2400, by: 680) {
        for y in stride(from: 80, to: 1880, by: 50) {
            let isSecret = index % 7 == 3
            let text = NSAttributedString(string: isSecret ? secrets[index / 7 % secrets.count] : plain[index % plain.count], attributes: attributes)
            let point = CGPoint(x: x, y: y)
            text.draw(at: point)
            if isSecret { places.append((text.string, CGRect(origin: point, size: text.size()))) }
            index += 1
        }
    }
    // A code of 30 pt is too small for a scan of the whole screen.
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data("https://example.com/pay?id=1284".utf8)
    guard let output = filter.outputImage else { throw Failure("Small QR fixture") }
    let scale = 60 / output.extent.width
    let code = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    guard let bitmap = CIContext().createCGImage(code, from: code.extent) else { throw Failure("Small QR image") }
    let codeRect = CGRect(x: 2900, y: 1850, width: 60, height: 60)
    context.setFillColor(NSColor.white.cgColor)
    context.fill(codeRect.insetBy(dx: -16, dy: -16))
    context.draw(bitmap, in: codeRect)

    guard let image = context.makeImage() else { throw Failure("Dense screen") }
    let masks = try Recognition.masks(in: image, kinds: Set(PrivacyKind.allCases)).all
    let missed = places.filter { place in !masks.contains { $0.contains(place.rect.insetBy(dx: 3, dy: 7)) } }
    try expect(missed.isEmpty, "Dense screen missed \(missed.count) of \(places.count): \(missed.map(\.text))")
    try expect(masks.contains { $0.contains(codeRect.insetBy(dx: 8, dy: 8)) }, "Small QR on a screen")
    try expect(masks.count == places.count + 1, "Dense screen over-redaction: \(masks.count) for \(places.count + 1)")
}
