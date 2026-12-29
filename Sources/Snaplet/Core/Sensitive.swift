import Foundation

enum PrivacyKind: String, CaseIterable {
    case phone, email, name, address, identity, card, secret, ip, qr, watermark

    var title: String {
        switch self {
        case .phone: return L10n.Privacy.phone
        case .email: return L10n.Privacy.email
        case .name: return L10n.Privacy.name
        case .address: return L10n.Privacy.address
        case .identity: return L10n.Privacy.identity
        case .card: return L10n.Privacy.card
        case .secret: return L10n.Privacy.secret
        case .ip: return L10n.Privacy.ip
        case .qr: return L10n.Privacy.qr
        case .watermark: return L10n.Privacy.watermark
        }
    }

    var symbol: String {
        switch self {
        case .phone: return "phone"
        case .email: return "envelope"
        case .name: return "person"
        case .address: return "mappin.and.ellipse"
        case .identity: return "person.text.rectangle"
        case .card: return "creditcard"
        case .secret: return "key"
        case .ip: return "network"
        case .qr: return "qrcode"
        case .watermark: return "drop.halffull"
        }
    }
}

// MARK: - Rules

/// Finds sensitive content in one row of recognized text. Offsets count
/// characters. A tab marks a wide gap, such as the one between a form label and
/// its value; a line feed separates content that does not belong together.
struct SensitiveMatcher {
    struct Hit {
        let kind: PrivacyKind
        let range: Range<Int>
    }

    private struct Rule: Sendable {
        let kind: PrivacyKind
        /// Digits often come back as similar letters. Such rules read a copy
        /// of the text in which these letters are digits again.
        var numeric = false
        let regex: NSRegularExpression
        /// Receives the hidden part and everything the expression matched.
        var accept: @Sendable (_ value: String, _ whole: String) -> Bool = { _, _ in true }

        init(_ kind: PrivacyKind, numeric: Bool = false, _ pattern: String,
             accept: @escaping @Sendable (String, String) -> Bool = { _, _ in true }) {
            self.kind = kind
            self.numeric = numeric
            // The patterns are constants, and the tests run every one of them.
            regex = try! NSRegularExpression(pattern: pattern)
            self.accept = accept
        }
    }

    let kinds: Set<PrivacyKind>

    init(kinds: Set<PrivacyKind>) {
        self.kinds = kinds
    }

    func matches(in text: String) -> [Range<String.Index>] {
        // A single ID may also resemble a card number.
        var merged: [Range<Int>] = []
        for range in hits(in: Array(text)).map(\.range).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, last.overlaps(range) {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged.map {
            text.index(text.startIndex, offsetBy: $0.lowerBound)..<text.index(text.startIndex, offsetBy: $0.upperBound)
        }
    }

    func hits(in text: [Character]) -> [Hit] {
        guard text.count > 1, !kinds.isEmpty else { return [] }
        let plain = Self.folded(text)
        let numeric = Self.digits(in: plain)
        let source = String(plain), digits = String(numeric)
        let full = NSRange(location: 0, length: plain.count)
        var found: [Hit] = []
        var phones: [Range<Int>] = []
        for rule in Self.rules where kinds.contains(rule.kind) || (rule.kind == .phone && kinds.contains(.name)) {
            let subject = rule.numeric ? digits : source
            for match in rule.regex.matches(in: subject, range: full) {
                let value = match.numberOfRanges > 1 && match.range(at: 1).location != NSNotFound
                    ? match.range(at: 1) : match.range
                let string = subject as NSString
                guard value.length > 0,
                      rule.accept(string.substring(with: value), string.substring(with: match.range)) else { continue }
                var range = value.location..<NSMaxRange(value)
                if rule.kind == .secret {
                    // Punctuation of the sentence and quotes are not part of a key.
                    while range.count > 1, "，；：。）、".contains(text[range.upperBound - 1]) { range = range.dropLast() }
                    if range.count > 2, "\"'".contains(plain[range.lowerBound]) { range = range.dropFirst() }
                    if let quote = plain[range].dropFirst(3).firstIndex(where: { "\"'`".contains($0) }) {
                        range = range.lowerBound..<quote
                    }
                }
                if rule.kind == .phone { phones.append(range) }
                if kinds.contains(rule.kind) { found.append(Hit(kind: rule.kind, range: range)) }
            }
        }
        if kinds.contains(.name) {
            // A shop shows "张三 138****8000": the number is safe, the name is not.
            phones += Self.maskedPhone.matches(in: digits, range: full).map { $0.range.location..<NSMaxRange($0.range) }
            found += phones.flatMap { Self.names(beside: $0, in: plain) }.map { Hit(kind: .name, range: $0) }
        }
        if kinds.contains(.address) {
            found += Self.addresses(in: plain).map { Hit(kind: .address, range: $0) }
        }
        return found
    }

    // MARK: Text

    /// Every result is a single UTF-16 unit, so expression offsets stay equal
    /// to character offsets.
    static func folded(_ text: [Character]) -> [Character] {
        var result = text.map { character -> Character in
            guard character.utf16.count == 1, let unit = character.utf16.first else { return "\u{FFFD}" }
            switch unit {
            case 0xFF01...0xFF5E: return Character(UnicodeScalar(UInt8(unit - 0xFEE0)))
            case 0x2460...0x2468: return Character(UnicodeScalar(UInt8(unit - 0x2460 + 0x31)))
            case 0x24EA: return "0"
            case 0x3000, 0x00A0, 0x2002...0x200A: return " "
            case 0x2010...0x2015, 0x2212: return "-"
            case 0x2022, 0x2219, 0x22C5, 0x30FB: return "·"
            case 0x201C, 0x201D: return "\""
            case 0x2018, 0x2019: return "'"
            default: return character
            }
        }
        for index in result.indices.dropFirst().dropLast() {
            let before = result[index - 1], after = result[index + 1]
            if result[index] == "。", before.isASCII, before.isLetter || before.isNumber,
               after.isASCII, after.isLetter || after.isNumber {
                result[index] = "."
            } else if result[index] == "一", before.isASCII, before.isNumber, after.isASCII, after.isNumber {
                result[index] = "-"
            }
        }
        return result
    }

    private static func digits(in text: [Character]) -> [Character] {
        let similar: [Character: Character] = ["O": "0", "o": "0", "Q": "0", "D": "0", "l": "1", "I": "1", "|": "1",
                                               "i": "1", "Z": "2", "z": "2", "S": "5", "s": "5", "B": "8"]
        var result = text
        var start = 0
        while start < text.count {
            var end = start
            while end < text.count, text[end].isASCII, text[end].isLetter || text[end].isNumber || text[end] == "|" {
                end += 1
            }
            let token = start..<end
            let count = token.reduce(0) { $0 + (text[$1].isNumber ? 1 : 0) }
            if count >= 2, count < token.count, count * 10 >= token.count * 6 {
                for index in token { result[index] = similar[text[index]] ?? text[index] }
            }
            start = max(end, start + 1)
        }
        return result
    }

    // MARK: Expressions

    private static let rules: [Rule] = phoneRules + emailRules + identityRules + cardRules + nameRules
        + secretRules + addressRules

    private static let maskedPhone = try! NSRegularExpression(pattern: #"(?<!\d)1[3-9]\d ?[*·xX]{2,8} ?\d{2,4}(?!\d)"#)

    private static let phoneRules: [Rule] = [
        // Chinese mobile numbers. Separators may sit anywhere, but a phone
        // number is never a list of short numbers.
        Rule(.phone, numeric: true, #"(?<!\d)(?:(?:\+|00)?86[ -]{0,2})?1[3-9]\d(?:[ .·-]{0,2}\d){8}(?!\d)"#) { value, _ in
            let groups = number(value).count > 11 ? groups(value.replacing(/^(\+|00)?86[ -]{0,2}/, with: "")) : groups(value)
            return groups.count <= 3 && groups.allSatisfy { $0.count >= 3 } && (groups.last?.count ?? 0) >= 4
        },
        // Landlines with their area code and an optional extension.
        Rule(.phone, numeric: true,
             #"(?<![\d.])\(?0(?:10|2\d|[3-9]\d{2})\)?[ -]{0,3}[2-9]\d{2,3}[ -]?\d{4}(?:[ -]?(?:转|ext\.?|x)[ -]?\d{1,6}|-\d{1,5})?(?!\d)"#),
        Rule(.phone, numeric: true, #"(?<![A-Za-z\d])\+\d{1,3}[ -]?(?:\(\d{1,4}\)[ -]?)?\d{1,4}(?:[ .-]?\d{2,4}){1,4}(?!\d)"#) { value, _ in
            (8...15).contains(number(value).count)
        },
        Rule(.phone, numeric: true, #"(?<![\d-])(?:\(\d{3}\) ?|\d{3}-)\d{3}-\d{4}(?![\d-])"#) { value, _ in
            !["400", "800"].contains(number(value).prefix(3))
        },
        Rule(.phone, numeric: true,
             #"(?i)(?:电话|手机号?码?|座机|联系方式|微信号?|QQ号?|\bTel|Phone|Mobile)[ \t]*[:\t][ \t]*(\+?\d(?:[ ().-]{0,2}\d){6,14})(?!\d)"#) { value, _ in
            !["400", "800"].contains(number(value).prefix(3))
        }
    ]

    private static let domains = "(?:com|net|org|edu|gov|co|ac)(?:\\.[a-z]{2})?|cn|io|me|dev|app|hk|tw|jp|uk|de"

    private static let emailRules: [Rule] = [
        Rule(.email, #"[A-Za-z0-9._%+-]*[A-Za-z0-9_+-]@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}"#),
        // OCR may put a space into it. "@name" in a sentence is no address.
        Rule(.email, "[A-Za-z0-9][A-Za-z0-9._%+-]* ?@ ?[A-Za-z0-9.-]+(?: [A-Za-z0-9-]{1,12})? ?\\. ?(?:" + domains + ")(?![A-Za-z0-9])"),
        // With its label, an address counts even when the sign was misread.
        Rule(.email, "(?i)(?:邮箱|e-?mail)(?:地址)?[\"']?[ ]*[:=\t ][ \t]*[\"']?([A-Z0-9._%+-]{5,}(?: [A-Z0-9-]{1,12})?\\.(?:" + domains + "))(?![A-Za-z0-9/])")
    ]

    private static let identityRules: [Rule] = [
        Rule(.identity, numeric: true, #"(?<!\d)[1-9](?:[ -]?\d){16}[ -]?[\dXx](?!\d)"#) { value, _ in
            isIdentity(number(value))
        },
        // With its label, a misread number counts too.
        Rule(.identity, numeric: true, #"(?:身份证|身份证件|公民身份)(?:号码|号)?(?:是|为)?[ \t]*:?[ \t]*(\d(?:[ -]?\d){13,17}[ -]?[\dXx]?)(?!\d)"#),
        Rule(.identity, #"(?i)(?:护照|通行证|居留证|驾驶证|军官证|证件|passport)(?:号码?|编号| ?no\.?| number)?(?:是|为)?[ \t]*[:\t ][ \t]*([A-Za-z]{0,3}\d[A-Za-z\d]{5,17})(?![A-Za-z\d])"#),
        Rule(.identity, #"[京津沪渝冀豫云辽黑湘皖鲁新苏浙赣鄂桂甘晋蒙陕吉闽贵粤青藏川宁琼][ ]?[A-HJ-NP-Z][ ·.-]{0,2}(?=[A-Z]{0,5}\d)[A-HJ-NP-Z\d]{4,5}[A-HJ-NP-Z\d挂学警港澳](?![A-Za-z\d])"#)
    ]

    private static let cardRules: [Rule] = [
        // One in ten order numbers passes the check by chance, so a label decides.
        Rule(.card, numeric: true, #"(?<!(?:单号|订单|订单编号|流水号?|交易号|条码)[ :\t]{0,3})(?<![\d.,])[2-69]\d{3}(?:[ -]{0,2}\d){9,15}(?!,?\d)"#) { value, _ in
            isCard(value)
        },
        Rule(.card, numeric: true,
             #"(?i)(?<!会员)(?:银行卡|信用卡|储蓄卡|借记卡|付款卡|收款账[号户]|银行账[号户]|对公账[号户]|开户账号|(?<!\p{Han})卡号|card)[ ]?(?:号码?|number|no\.?)?(?:是|为)?[ \t]*:?[ \t]*(\d(?:[ -]{0,2}\d){11,22})(?!\d)"#),
        Rule(.card, numeric: true, #"(?i)(?:CVV2?|CVC2?|安全码)[ \t]*:?[ \t]*(\d{3,4})(?!\d)"#)
    ]

    private static let nameRules: [Rule] = [
        Rule(.name, "(?<!\\p{Han})(?:" + nameLabels + ")[ ]*:[ \\t]*(\\p{Han}{2,4}|\\p{Han}{2,6}·\\p{Han}{2,8})(?!\\p{Han})") { value, _ in
            !isPrompt(value)
        },
        Rule(.name, "(?<!\\p{Han})(?:" + nameLabels + ")[ \\t]+(\\p{Han}{2,4}|\\p{Han}{2,6}·\\p{Han}{2,8})(?!\\p{Han})") { value, _ in
            isName(value)
        },
        Rule(.name, #"(?:我叫|名叫|名字[是叫])[ ]?(\p{Han}{2,4})(?!\p{Han})"#) { value, _ in isName(value) },
        Rule(.name, #"(?:^|[\t\n]|(?:[Ff]ull|[Cc]ontact|[Uu]ser|[Cc]ustomer|[Ll]egal) ?)(?:[Nn]ame|NAME|Recipient|Cardholder|Contact|Passenger|Attn)[ ]?[:\t][ \t]*([A-Z][A-Za-z'.-]*(?: [A-Z][A-Za-z'.-]*){1,3})"#)
    ]

    private static let addressRules: [Rule] = [
        Rule(.address, #"(?<![\p{Han}A-Za-z])(?<![A-Za-z] )(?:收货|收件|寄件|发货|联系|详细|家庭|通讯|公司|办公|户籍|居住|现居|现|邮寄)?(?:人)?(?:地址|住址|所在地|住所)[ ]*[:\t][ \t]*([^\t\n]{4,})"#) { value, whole in
            isAddress(value, isCertain: whole.dropLast(value.count).contains(":"))
        },
        Rule(.address, #"(?<![A-Za-z.])(?<![A-Za-z.] )(?:(?:[Ss]hipping|[Bb]illing|[Hh]ome|[Ss]treet|[Mm]ailing|[Dd]elivery) )?[Aa]ddress[ ]?[:\t][ \t]*([^\t\n]{6,})"#) { value, whole in
            isAddress(value, isCertain: whole.dropLast(value.count).contains(":"))
        }
    ]

    private static let secretRules: [Rule] = [
        // Keys with a well-known shape.
        Rule(.secret, #"(?<![A-Za-z0-9])(?:[sS][kK]-[A-Za-z0-9_-]{12,}|(?:sk|pk|rk)_(?:live|test)_[A-Za-z0-9]{10,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|glpat-[A-Za-z0-9_-]{12,}|xox[abeoprs]-[A-Za-z0-9-]{10,}|(?:AKIA|ASIA)[A-Z0-9]{12,}|LTAI[A-Za-z0-9]{12,}|AKID[A-Za-z0-9]{12,}|AIza[A-Za-z0-9_-]{20,}|ya29\.[A-Za-z0-9_-]{16,}|npm_[A-Za-z0-9]{20,}|hf_[A-Za-z0-9]{16,}|SG\.[A-Za-z0-9_.-]{20,}|eyJ[A-Za-z0-9_-]{8,}[A-Za-z0-9_.\]\[-]*)"#),
        Rule(.secret, #"(?i)\b(?:Bearer|Basic)[ ]+([!-~]{12,}(?: ?[!-~]{8,})*)"#),
        // https://user:password@host
        Rule(.secret, #"[A-Za-z][A-Za-z0-9+.-]*://([^\s/:@]+:[^\s/@]+)@"#),
        // KEY=value, "key": "value", Password: value
        Rule(.secret, #"(?i)(?:pass ?word|passwd|pwd|passphrase|secret|token|credential|(?:ap[il1|]|access|private|secret|auth|encryption|signing|master|license|account|client)[_ -]?key)(?:[_ -]?(?:id|key|hash|value))?["'`]?[ ]*(?::=|=>|[:=\t])[ \t]*([^\t\n]{4,})"#) { value, whole in
            isSecret(value, in: whole)
        },
        Rule(.secret, #"(?:密码|口令|密钥|秘钥|令牌|授权码|激活码|兑换码|提取码|访问码|验证码|动态码|校验码|序列号|PIN 码|PIN码|PIN)(?:是|为)?[ \t]*[:=]?[ \t]*["']?(?![,;:.()%\[\]])([!-~]{3,}(?: [!-~]*[\d!#$%&*@^_-][!-~]*)?)"#) { value, _ in
            value.contains(where: \.isNumber) && value.wholeMatch(of: /\d{1,2} ?[-~] ?\d{1,2}/) == nil || value.count >= 6 && !value.contains(" ")
        },
        Rule(.secret, #"(?<!\d)(\d{4,8})[ (]*(?:是|为)(?:您|你|本次|此次)?的?\p{Han}{0,8}(?:验证码|动态码|校验码)"#),
        Rule(.secret, #"(?i)(?:verification|security|login|passcode|one-time|authentication|confirmation)(?: code| password)?(?: is|:) ?(\d{4,8})(?!\d)"#),
        Rule(.secret, #"(?i)(?<!\d)(\d{4,8}) is your [\w ]{0,30}code"#),
        // Long random strings. Hashes, UUIDs and paths lack one of the classes,
        // and the names in source code consist of words.
        Rule(.secret, #"(?<![A-Za-z0-9+/_.=-])[A-Za-z0-9+/_-]{32,}={0,2}"#) { value, _ in
            value.count(where: \.isNumber) >= 3 && value.count(where: \.isUppercase) >= 3
                && value.count(where: \.isLowercase) >= 3 && value.count(where: { $0 == "/" }) * 12 <= value.count
                && !value.contains(/[a-z]{6}/)
        },
        Rule(.ip, numeric: true, #"(?<![\d.vV])(?:\d{1,3}\.){3}\d{1,3}(?![\d]|\.\d)"#) { value, _ in
            let parts = value.split(separator: ".").compactMap { Int($0) }
            return parts.count == 4 && parts.allSatisfy { $0 < 256 } && (1...223).contains(parts[0]) && parts[0] != 127
                && parts.contains { $0 >= 20 }
        },
        // IPv6 and hardware addresses. A clock never has this many groups.
        Rule(.ip, #"(?<![A-Za-z0-9:.])(?:[0-9A-Fa-f]{1,4}:){5,7}[0-9A-Fa-f]{1,4}(?![A-Za-z0-9:])|(?<![A-Za-z0-9:.])(?:[0-9A-Fa-f]{1,4}:){1,6}(?:: ?[0-9A-Fa-f]{1,4}){1,6}(?![A-Za-z0-9:])"#)
    ]

    // MARK: Checks

    private static func number(_ text: String) -> String {
        text.filter { $0.isASCII && ($0.isNumber || $0 == "X" || $0 == "x") }
    }

    private static func groups(_ text: String) -> [Substring] {
        text.split { !($0.isASCII && $0.isNumber) }
    }

    private static func isIdentity(_ number: String) -> Bool {
        let digits = Array(number)
        guard digits.count == 18, let region = Int(String(digits[0..<2])), let year = Int(String(digits[6..<10])),
              let month = Int(String(digits[10..<12])), let day = Int(String(digits[12..<14])) else { return false }
        // The check digit is left out on purpose: one misread digit must not
        // uncover the other seventeen.
        return (11...91).contains(region) && (1880...2100).contains(year) && (1...12).contains(month) && (1...31).contains(day)
    }

    /// Order numbers and time stamps have the same lengths as card numbers. A
    /// card number passes the Luhn check or is written in groups of four.
    private static func isCard(_ value: String) -> Bool {
        let digits = value.filter(\.isNumber).compactMap(\.wholeNumberValue)
        guard (14...19).contains(digits.count), let first = digits.first else { return false }
        let start = digits[0] * 10 + digits[1]
        switch digits.count {
        case 14: guard [30, 36, 38, 39].contains(start) else { return false }
        case 15: guard [34, 37].contains(start) else { return false }
        default: guard [3, 4, 5, 6].contains(first) || (22...27).contains(start) || start == 95 else { return false }
        }
        let groups = groups(value)
        if groups.count > 1 {
            return groups.dropLast().allSatisfy { $0.count == 4 } && groups.count >= 4
                || (first == 3 && groups.map(\.count) == [4, 6, 5]) || (groups.count <= 3 && passesLuhn(digits))
        }
        return passesLuhn(digits)
    }

    private static func passesLuhn(_ digits: [Int]) -> Bool {
        digits.reversed().enumerated().reduce(0) { sum, item in
            let value = item.offset % 2 == 1 ? item.element * 2 : item.element
            return sum + (value > 9 ? value - 9 : value)
        } % 10 == 0
    }

    private static func isSecret(_ value: String, in whole: String) -> Bool {
        let text = value.trimmingCharacters(in: CharacterSet(charactersIn: " \"'`,;"))
        let key = whole.dropLast(value.count)
        guard text.count >= 4, text.first?.isASCII == true else { return false }
        // Source code: a type, a call, a variable or a placeholder.
        if text.contains(/^[$<{(\[&]|^(?:process|os|env|self|this|config|req|request|settings)\.|[A-Za-z_]\(|^(?:your|xxx|\*\*\*|•)/.ignoresCase()) {
            return false
        }
        let word = text.prefix { !$0.isWhitespace && !",;?)".contains($0) }
        let types: Set<String> = ["string", "optional", "bool", "boolean", "int", "integer", "number", "none", "null",
                                  "undefined", "true", "false", "required", "data", "text", "str", "any", "varchar", "nil"]
        guard !types.contains(word.lowercased()), !word.hasSuffix("]") || word.count > 12 else { return false }
        let isQuoted = value.first == "\"" || value.first == "'"
        let isPassword = key.contains(/pass|pwd/.ignoresCase())
        // "Tokens: 4096" is a quantity.
        if !isPassword, word.allSatisfy({ $0.isNumber || ",.".contains($0) }) { return false }
        if isQuoted || word.contains(where: \.isNumber) || key.contains(/[A-Z]{3}["']?=$/) { return true }
        // A form shows only the password after its label.
        return isPassword && word.count == text.count && key.contains(/[:\t]\s*$/)
    }

    // MARK: Names

    private static let nameLabels = "收[货件]人|寄件人|发[货件]人|紧急联系人|联系人|联系人姓名|真实姓名|姓 ?名|户名|开户名|开户人|持卡人|收款人|付款人|申请人|经办人|法人|法定代表人|负责人|患者|就诊人|乘客|乘车人|乘机人|旅客|入住人|被?投?保险?人|学生姓名|家长姓名|客户姓名|员工姓名|收[货件]人姓名"

    private static let surnames = Set("赵钱孙李周吴郑王冯陈褚卫蒋沈韩杨朱秦尤许何吕施张孔曹严华金魏陶姜戚谢邹喻柏窦章苏潘葛范彭鲁韦马苗方俞任袁柳鲍史唐费廉岑薛雷贺倪汤滕殷罗毕郝邬安常乐于傅皮卞齐康伍余元卜顾孟黄穆萧尹姚邵汪祁毛狄米贝臧戴宋庞熊纪舒屈项祝董梁杜阮蓝闵季麻贾路娄江童颜郭梅盛林刁钟徐邱骆高夏蔡田樊胡凌霍虞万柯管卢莫房裘缪丁宣邓郁洪包左石崔吉龚程邢裴陆荣翁甄曲封储靳焦牧侯宁仇甘武符刘景詹龙叶司黎薄白蒲邰鄂赖卓蔺屠蒙池乔阴胥闻党翟谭贡姬申扶冉桑桂牛燕冀尚农温庄晏瞿阎习向古易廖庾终步耿满匡寇广禄东欧沃利蔚越隆师巩聂晁勾敖冷辛阚简饶曾沙丰关查荆游竺权盖岳帅涂肖佟商佘苟代闫邸覃仝展滑阳区")
    private static let surnamePairs: Set<String> = ["欧阳", "司马", "上官", "诸葛", "东方", "皇甫", "尉迟", "公孙", "慕容", "令狐",
                                                    "夏侯", "司徒", "端木", "南宫", "长孙", "宇文", "独孤", "轩辕"]
    /// Words that start like a name and often stand next to a number.
    private static let notNames: Set<String> = [
        "金额", "高级", "方式", "方法", "安全", "常用", "常见", "全部", "成功", "时间", "号码", "单号", "关于", "关注", "关闭",
        "广告", "广州", "广东", "东莞", "安徽", "江苏", "江西", "宁波", "宁夏", "吉林", "武汉", "温州", "郑州", "苏州", "杭州",
        "石家庄", "马上", "向上", "向下", "管理", "管理员", "简介", "简体", "白色", "黄色", "温馨提示", "温度", "满减", "权限", "查看",
        "查询", "查找", "展示", "展开", "代码", "代理", "商品", "商家", "商城", "游戏", "沙发", "终端", "步骤", "古代", "农业", "尚未",
        "申请", "申请人", "封面", "曲线", "程序", "包裹", "包含", "包装", "左侧", "石油", "路由", "路径", "项目", "章节", "康复", "元素",
        "余额", "顾客", "毛重", "齐全", "任务", "任意", "方向", "费用", "史上", "唐朝", "华为", "金融", "张数", "何时", "严重", "秦朝",
        "利率", "利润", "周一", "周二", "周三", "周四", "周五", "周六", "周日", "周期", "周末", "万元", "房间", "房号", "房价", "荣誉",
        "司机", "乐享", "和", "师傅", "阳台", "区域", "区号", "关键字", "于今日", "欧元", "丰巢", "关机", "简历", "代收", "党员",
        "管家", "房东", "房产", "安装", "安保", "高管", "程师", "施工", "包车", "包邮", "包月", "常年", "白班", "夏季", "路人"
    ]

    private static func isPrompt(_ value: String) -> Bool {
        value.contains(/^(?:请|未|无|不|暂|必|待|点击|选择|输入|全部|所有|列表|信息|管理|是|的)/)
    }

    static func isName(_ value: String) -> Bool {
        guard (2...4).contains(value.count) || value.contains("·"), let first = value.first,
              !notNames.contains(value), !notNames.contains(String(value.prefix(2))) else { return false }
        return value.contains("·") || surnamePairs.contains(String(value.prefix(2)))
            || surnames.contains(first) && value.count <= 4
    }

    /// The name that stands directly before or after a phone number.
    private static func names(beside phone: Range<Int>, in text: [Character]) -> [Range<Int>] {
        func isGap(_ character: Character) -> Bool { " \t:,/|-".contains(character) }
        func isHan(_ character: Character) -> Bool { character.unicodeScalars.first.map { $0.properties.isIdeographic } ?? false }
        var found: [Range<Int>] = []
        var end = phone.lowerBound
        while end > 0, isGap(text[end - 1]) { end -= 1 }
        var start = end
        while start > 0, isHan(text[start - 1]) || text[start - 1] == "·" { start -= 1 }
        // A label may touch the name, as in "联系王小丽".
        if let length = [end - start, 4, 3, 2].first(where: { $0 <= end - start && isName(String(text[(end - $0)..<end])) }),
           end - start <= 8 {
            found.append((end - length)..<end)
        }
        start = phone.upperBound
        while start < text.count, isGap(text[start]) { start += 1 }
        end = start
        while end < text.count, isHan(text[end]) || text[end] == "·" { end += 1 }
        if start > phone.upperBound, isName(String(text[start..<end])) { found.append(start..<end) }
        return found
    }

    // MARK: Addresses

    private static let addressCores: [NSRegularExpression] = [
        // 广东省深圳市南山区科技园南路 / 海淀区中关村大街 27 号
        #"(?:\p{Han}{2,8}?(?:省|自治区|自治州|市|区|县|旗) ?){2,4}\p{Han}{1,14}?(?:街道|大道|路|街|巷|弄|村|镇|乡|胡同|大厦|广场|小区|花园|公寓|园|苑|里)"#,
        #"\p{Han}{2,8}(?:省|市|区|县|镇|乡|街道)[\p{Han}A-Za-z0-9 ·-]{1,24}?\d{1,5} ?(?:号|弄|栋|幢|座|单元|室)(?!线|文|令|码)"#,
        #"\p{Han}{2,10}(?:大道|路|街|巷|弄|胡同) ?\d{1,5} ?(?:号|弄)(?!线|文|令|码)"#,
        // 3 栋 2 单元 1203
        #"(?<!\d)[A-Z]?\d{1,4} ?(?:栋|幢|号楼|座)[ -]?(?:\d{1,3} ?单元)?[ -]?\d{2,5}(?: ?(?:室|号|房))?(?!\d)"#,
        #"(?<!\d)\d{1,3} ?单元[ -]?\d{2,5}(?: ?(?:室|号|房))?(?!\d)"#
    ].map { try! NSRegularExpression(pattern: $0) }

    private static let addressDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue)

    private static func addresses(in text: [Character]) -> [Range<Int>] {
        let source = String(text)
        let full = NSRange(location: 0, length: text.count)
        var found: [Range<Int>] = []
        for regex in addressCores {
            for match in regex.matches(in: source, range: full) {
                var start = match.range.location
                let head = (source as NSString).substring(with: match.range)
                // The place name starts after "请寄到" or "我住在".
                if let lead = head.firstMatch(of: /^.{0,8}?(?:地址|位于|寄到|送到|寄往|前往|[在到住至是为去])/),
                   head[lead.range.upperBound...].count >= 4 {
                    start += head.distance(from: head.startIndex, to: lead.range.upperBound)
                }
                var end = NSMaxRange(match.range)
                while end < text.count, end - start < 60, isAddressCharacter(text[end]) { end += 1 }
                while end > start, text[end - 1] == " " { end -= 1 }
                found.append(start..<end)
            }
        }
        // Addresses in other countries.
        for match in addressDetector?.matches(in: source, range: full) ?? [] {
            let value = (source as NSString).substring(with: match.range)
            if value.contains(where: { $0.isASCII && $0.isLetter }), value.contains(where: \.isNumber),
               !value.contains("\t"), !value.contains("\n") {
                found.append(match.range.location..<NSMaxRange(match.range))
            }
        }
        return found
    }

    private static func isAddressCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || " -#()·".contains(character)
    }

    /// `isCertain` tells that a colon ties the value to its label. In a column
    /// the text below "地址" may also be the next label.
    static func isAddress(_ value: String, isCertain: Bool = false) -> Bool {
        guard !value.contains(/:\/\/|@|^0x|^\d{1,3}\.\d|www\./), !isPrompt(value) else { return false }
        let han = value.unicodeScalars.count { $0.properties.isIdeographic }
        let parts = value.count { "省市区县镇乡村路街道巷弄号栋幢楼室苑园".contains($0) }
        return han >= 4 && (isCertain || parts > 1 || parts > 0 && value.contains(where: \.isNumber)) || (value.contains(where: \.isNumber) && value.count(where: \.isLetter) >= 4 && value.contains(" "))
    }

    /// What a form label or a table header says about the content below it.
    static func label(_ text: String) -> PrivacyKind? {
        let label = text.filter { !" :*·".contains($0) }
        let full = NSRange(location: 0, length: label.utf16.count)
        return labels.first { $0.regex.firstMatch(in: label, range: full) != nil }?.kind
    }

    private static let labels: [(kind: PrivacyKind, regex: NSRegularExpression)] = {
        let patterns: [(PrivacyKind, String)] = [
            (.address, "(?:收货|收件|联系|详细|家庭|通讯|居住)?地址|住址|(?:[Ss]hipping|[Hh]ome)?[Aa]ddress"),
            (.secret, "(?:初始|登录)?密码|口令|密钥|[Pp]assword|[Ss]ecret|[Tt]oken|A(?:PI|pi)[Kk]ey"),
            (.name, nameLabels.replacingOccurrences(of: " ?", with: "") + "|[Nn]ame|[Ff]ull[Nn]ame|[Rr]ecipient")
        ]
        return patterns.map { ($0.0, try! NSRegularExpression(pattern: "^(?:\($0.1))$")) }
    }()

    /// Whether text below such a label is its value.
    static func isValue(_ text: String, of kind: PrivacyKind) -> Bool {
        switch kind {
        case .name:
            return isName(text) || text.wholeMatch(of: /[A-Z][a-z'.-]+(?: [A-Z][A-Za-z'.-]*){1,3}/) != nil
        case .address:
            return isAddress(text)
        case .secret:
            return text.count >= 4 && text.allSatisfy(\.isASCII) && !text.contains(" ") && text.contains(where: \.isNumber)
        default:
            return false
        }
    }
}

// MARK: - Layout

/// A piece of recognized text with the place of every character.
struct TextRun {
    var text: [Character]
    var boxes: [CGRect]
    var rect: CGRect

    init(text: [Character], boxes: [CGRect]) {
        self.text = text
        self.boxes = boxes
        rect = boxes.reduce(.null) { $0.union($1) }
    }

    subscript(range: Range<Int>) -> TextRun {
        TextRun(text: Array(text[range]), boxes: Array(boxes[range]))
    }

    func area(_ range: Range<Int>) -> CGRect {
        boxes[range].reduce(.null) { $0.union($1) }
    }
}

/// Puts recognized text back into rows, because OCR separates labels from their
/// values, splits wide numbers and never connects a wrapped number.
struct SensitiveLayout {
    /// Relative to the text height. A space takes about a third of it.
    private static let columnGap: CGFloat = 1.2

    private let rows: [TextRun]
    /// Parts of a row without a wide gap: words, cells and paragraphs' lines.
    private let cells: [[TextRun]]

    init(_ runs: [TextRun]) {
        var groups: [(middle: CGFloat, height: CGFloat, runs: [TextRun])] = []
        for run in runs.filter({ !$0.rect.isNull && !$0.rect.isEmpty }).sorted(by: { $0.rect.midY < $1.rect.midY }) {
            let height = run.rect.height
            var index = groups.count - 1
            while index >= 0, run.rect.midY - groups[index].middle < height {
                let small = min(height, groups[index].height), large = max(height, groups[index].height)
                if abs(run.rect.midY - groups[index].middle) < small * 0.45, large < small * 1.8 { break }
                index -= 1
            }
            if index >= 0, run.rect.midY - groups[index].middle < height {
                groups[index].runs.append(run)
            } else {
                groups.append((run.rect.midY, height, [run]))
            }
        }
        rows = groups.map { group in
            var text: [Character] = [], boxes: [CGRect] = []
            var previous: CGRect?
            for run in group.runs.sorted(by: { $0.rect.minX < $1.rect.minX }) {
                if let previous {
                    let gap = (run.rect.minX - previous.maxX) / max(previous.height, run.rect.height)
                    if gap > 0.35 || gap < -1 {
                        text.append(gap < -1 || gap > 25 ? "\n" : gap > Self.columnGap ? "\t" : " ")
                        boxes.append(.null)
                    }
                }
                text += run.text
                boxes += run.boxes
                previous = run.rect
            }
            // OCR also reads narrow columns as one line with a plain space.
            for index in text.indices.dropFirst().dropLast() where text[index] == " " && !boxes[index].isNull {
                let gap = boxes[index + 1].minX - boxes[index - 1].maxX
                if gap > max(boxes[index - 1].height, boxes[index + 1].height) * Self.columnGap { text[index] = "\t" }
            }
            return TextRun(text: text, boxes: boxes)
        }
        cells = rows.map { row in
            var parts: [TextRun] = []
            var start = 0
            for index in 0...row.text.count where index == row.text.count || "\t\n".contains(row.text[index]) {
                if index > start { parts.append(row[start..<index]) }
                start = index + 1
            }
            return parts
        }
    }

    func areas(for matcher: SensitiveMatcher) throws -> [CGRect] {
        var areas: [CGRect] = []
        for row in rows {
            try Task.checkCancellation()
            areas += matcher.hits(in: row.text).map { row.area($0.range) }
        }
        for (index, row) in cells.enumerated() {
            try Task.checkCancellation()
            for cell in row {
                areas += wrapped(cell, at: index, matcher: matcher)
                areas += below(cell, at: index, matcher: matcher)
            }
        }
        return areas.filter { !$0.isNull && !$0.isEmpty }
    }

    private func next(below cell: TextRun, after index: Int, within distance: CGFloat,
                      where fits: (TextRun) -> Bool) -> (index: Int, cell: TextRun)? {
        for row in cells.indices.dropFirst(index + 1) {
            guard let top = cells[row].first?.rect.minY, top - cell.rect.maxY < distance else { return nil }
            if let match = cells[row].first(where: { $0.rect.minY > cell.rect.midY && fits($0) }) { return (row, match) }
        }
        return nil
    }

    /// Numbers, addresses and keys that continue on the next line.
    private func wrapped(_ cell: TextRun, at index: Int, matcher: SensitiveMatcher) -> [CGRect] {
        guard let last = cell.text.last, last != " " else { return [] }
        let height = cell.rect.height
        func line(after cell: TextRun, _ index: Int) -> (index: Int, cell: TextRun)? {
            next(below: cell, after: index, within: height) {
                abs($0.rect.minX - cell.rect.minX) < height * 1.2 && $0.rect.height < height * 1.6 && height < $0.rect.height * 1.6
            }
        }
        guard var following = line(after: cell, index), let first = following.cell.text.first else { return [] }
        let own = matcher.hits(in: cell.text)
        var areas: [CGRect] = []

        // An unfinished number or address. Complete ones were found already.
        let isToken = { (character: Character) in character.isASCII && (character.isLetter || character.isNumber || "@._-".contains(character)) }
        let joint = cell.text.count
        if isToken(last), isToken(first), !own.contains(where: { $0.range.upperBound == joint }) {
            let joined = TextRun(text: cell.text + following.cell.text, boxes: cell.boxes + following.cell.boxes)
            // The next line may start with something complete of its own.
            let others = matcher.hits(in: following.cell.text)
            for hit in matcher.hits(in: joined.text) where hit.kind != .name && hit.kind != .address
                && hit.range.lowerBound < joint && hit.range.upperBound > joint
                && (hit.kind != .secret || !following.cell.text.contains(" "))
                && !others.contains(where: { $0.range.lowerBound == 0 && $0.range.upperBound + joint >= hit.range.upperBound }) {
                areas.append(joined.area(hit.range.lowerBound..<joint))
                areas.append(joined.area(joint..<hit.range.upperBound))
            }
        }
        // The rest of a key fills whole lines without a space.
        if own.contains(where: { $0.kind == .secret && $0.range.upperBound == joint }) {
            while following.cell.rect.maxX <= cell.rect.maxX + height,
                  String(SensitiveMatcher.folded(following.cell.text)).wholeMatch(of: /[A-Za-z0-9+\/_.\-]{6,}={0,2}/) != nil,
                  following.cell.text.contains(where: \.isNumber) {
                areas.append(following.cell.rect)
                guard let more = line(after: following.cell, following.index) else { break }
                following = more
            }
        }
        if own.contains(where: { $0.kind == .address && $0.range.upperBound == joint }), following.cell.text.count <= 40,
           String(following.cell.text).contains(/\d ?(?:号|室|楼|层|栋|幢|座|单元|房)|(?:路|街|巷|小区|大厦|花园|公寓)/) {
            areas.append(following.cell.rect)
        }
        return areas
    }

    /// The column below a table header, or the value below a form label.
    private func below(_ cell: TextRun, at index: Int, matcher: SensitiveMatcher) -> [CGRect] {
        guard cell.text.count <= 16,
              let kind = SensitiveMatcher.label(String(SensitiveMatcher.folded(cell.text))), matcher.kinds.contains(kind) else {
            return []
        }
        let height = cell.rect.height
        var areas: [CGRect] = []
        var current = (index: index, cell: cell)
        var distance = height * 4
        while let match = next(below: current.cell, after: current.index, within: distance, where: {
            let start = abs($0.rect.minX - cell.rect.minX), middle = abs($0.rect.midX - cell.rect.midX)
            return min(start, middle) < height * 1.2
        }) {
            guard SensitiveMatcher.isValue(String(SensitiveMatcher.folded(match.cell.text)), of: kind) else { break }
            areas.append(match.cell.rect)
            distance = max(height, (match.cell.rect.minY - current.cell.rect.maxY) * 1.5)
            current = match
        }
        return areas
    }
}
