import Foundation

/// Lọc từ ngữ vi phạm khi livestream (TikTok LIVE…): che *** trên màn hình, không đọc thành tiếng.
///
/// Nhóm từ theo Nguyên tắc cộng đồng TikTok: quấy rối & bắt nạt (lăng mạ, chê ngoại hình), ngôn từ thù ghét
/// (miệt thị chủng tộc, tôn giáo, giới tính, xu hướng tính dục, khuyết tật), nội dung tình dục, đe doạ / cổ vũ
/// tự hại, và chửi thề thô tục. Bạo lực trong cốt truyện game ("giết chúng", "bắn đi") KHÔNG bị lọc — chỉ lọc lời
/// đe doạ nhắm vào người ("tao giết mày") và cổ vũ tự tử.
///
/// Hai lớp: (1) khi bật, prompt dặn model nói giảm (`PromptBuilder.safeRules`); (2) lớp này che phần còn lọt.
/// Port nguyên văn danh sách từ bản Windows 2.0 (wordfilter.py).
public final class WordFilter {
    public static let maskText = "***"

    static let vietnamese: [String: [String]] = [
        "chửi thề": [
            #"địt"#, #"đụ"#, #"đéo"#, #"đ[ée]ch"#, #"lồn"#, #"l[oồ]z"#, #"cặc"#, #"buồi"#, #"đĩ"#, #"điếm"#,
            #"đ[mờ]m+"#, #"đcm"#, #"đkm"#, #"vcl"#, #"vkl"#, #"vl"#, #"clm"#, #"cmn"#, #"cmm"#, #"đmm"#,
            #"mẹ\s+kiếp"#, #"mẹ\s+mày"#, #"bố\s+mày"#, #"con\s+mẹ\s+(?:mày|nó)"#, #"vãi\s+(?:lồn|cả\s+lồn|đái|chưởng)"#,
            #"chó\s+chết"#, #"chó\s+má"#, #"khốn\s+nạn"#, #"khốn\s+kiếp"#, #"súc\s+vật"#, #"đồ\s+chó"#, #"thằng\s+chó"#,
            #"con\s+chó\s+cái"#, #"đồ\s+khốn"#, #"tiên\s+sư"#, #"bố\s+khỉ"#, #"cứt"#, #"đồ\s+rác\s+rưởi"#,
        ],
        "lăng mạ / bắt nạt": [
            #"óc\s+chó"#, #"óc\s+lợn"#, #"não\s+(?:lợn|cá\s+vàng|tôm)"#, #"đồ\s+(?:ngu|đần|ngốc|điên|hèn|vô\s+dụng|phế\s+vật)"#,
            #"thằng\s+(?:ngu|đần|điên|hề|ngốc|khùng)"#, #"con\s+(?:ngu|đần|điên|khùng)"#, #"ngu\s+(?:như\s+bò|như\s+lợn|vãi)"#,
            #"(?:béo|mập)\s+như\s+(?:lợn|heo|trâu)"#, #"xấu\s+như\s+(?:ma|quỷ|chó)"#, #"mặt\s+(?:lợn|chó)"#,
            #"đồ\s+phế\s+thải"#, #"cút\s+đi"#, #"câm\s+mồm"#, #"câm\s+miệng"#, #"im\s+mồm"#,
            // chê bai nhắm vào người (ngoại hình, trí tuệ) — "con quái vật xấu xí" trong game thì không bị che
            #"(?:mày|bạn|cậu|mi|em|anh|chị)\s+(?:thật\s+|rất\s+|quá\s+|đúng\s+là\s+)?"#
                + #"(?:xấu\s+xí|xấu\s+như\s+\w+|béo\s+ú|béo|mập|ngu(?:\s+ngốc)?|đần(?:\s+độn)?|ngốc|vô\s+dụng|thảm\s+hại)"#,
            #"(?:đồ|thằng)\s+(?:heo|lợn)(?:\s+(?:béo|mập|ú))?"#, #"(?:con\s+)?(?:heo|lợn)\s+(?:béo|mập|ú)"#,
            #"(?:chẳng|không)\s+ai\s+(?:thích|ưa|cần|yêu)\s+(?:mày|bạn|cậu|mi|em)(?:\s+(?:cả|đâu))?"#,
        ],
        "thù ghét / miệt thị": [
            #"mọi\s+rợ"#, #"đồ\s+mọi"#, #"bọn\s+mọi"#, #"bê\s*đê"#, #"pê\s*đê"#, #"đồ\s+đồng\s+bóng"#, #"ái\s+nam\s+ái\s+nữ"#,
            #"thằng\s+(?:tàn\s+tật|què|mù|câm)"#, #"đồ\s+(?:tàn\s+tật|què|thiểu\s+năng)"#, #"thiểu\s+năng"#,
            #"da\s+đen\s+bẩn"#, #"bọn\s+(?:tàu|khựa)"#, #"tàu\s+khựa"#, #"khựa"#, #"mọi\s+đen"#,
        ],
        "tình dục": [
            #"chịch"#, #"làm\s+tình"#, #"hiếp\s+dâm"#, #"cưỡng\s+hiếp"#, #"dâm\s+đãng"#, #"thủ\s+dâm"#, #"khoả\s+thân"#,
            #"khỏa\s+thân"#, #"sex"#, #"xoạc"#, #"bú\s+(?:cu|cặc|lồn)"#, #"nứng"#, #"dâm\s+dục"#,
        ],
        "đe doạ / tự hại": [
            #"(?:tao|tôi)\s+(?:sẽ\s+)?giết\s+(?:mày|mi|cậu|bạn)"#, #"giết\s+chết\s+mày"#, #"đi\s+chết\s+đi"#, #"chết\s+mẹ\s+mày"#,
            #"tự\s+tử\s+đi"#, #"tự\s+sát\s+đi"#, #"mày\s+chết\s+đi"#, #"treo\s+cổ\s+đi"#,
        ],
    ]

    static let english: [String: [String]] = [
        "chửi thề": [#"f+u+c+k\w*"#, #"motherf\w*"#, #"sh[i1]t\w*"#, #"bullshit"#, #"b[i1]tch\w*"#, #"bastard\w*"#,
                     #"ass(?:hole|hat|wipe)?s?"#, #"dick(?:head|s)?"#, #"cunt\w*"#, #"pr[i1]ck\w*"#, #"wh[o0]re\w*"#, #"slut\w*"#,
                     #"goddamn\w*"#, #"wtf"#, #"stfu"#],
        "lăng mạ / bắt nạt": [#"retard\w*"#, #"loser"#, #"idiot\w*"#, #"moron\w*"#, #"dumbass\w*"#, #"shut\s+up"#,
                              #"fat\s+pig"#, #"ugly\s+(?:bitch|pig)"#],
        "thù ghét / miệt thị": [#"n[i1]gg\w*"#, #"fag\w*"#, #"tranny\w*"#, #"chink\w*"#, #"sp[i1]c"#, #"kike\w*"#, #"gook\w*"#],
        "tình dục": [#"porn\w*"#, #"pussy\w*"#, #"cock(?:s|sucker\w*)?"#, #"blowjob\w*"#, #"rape\w*"#, #"rapist\w*"#, #"nude\w*"#,
                     #"horny"#],
        "đe doạ / tự hại": [#"kill\s+yourself"#, #"kys"#, #"go\s+die"#, #"i(?:'ll|\s+will)\s+kill\s+you"#],
    ]

    private let regex: NSRegularExpression?

    /// - Parameter custom: từ người dùng tự chặn thêm (cách nhau dấu phẩy, chấm phẩy hoặc xuống dòng).
    public init(custom: String = "") {
        let builtIn = (Array(Self.vietnamese.values) + Array(Self.english.values)).flatMap { $0 }
        let patterns = (builtIn + Self.parseCustom(custom)).map(Self.nfc)
        regex = patterns.isEmpty ? nil : try? NSRegularExpression(
            pattern: #"(?<!\w)(?:"# + patterns.joined(separator: "|") + #")(?!\w)"#, options: [.caseInsensitive])
    }

    static func nfc(_ s: String) -> String { s.precomposedStringWithCanonicalMapping }

    /// Từ tự thêm → biểu thức khớp nguyên cụm (cho phép nhiều khoảng trắng giữa các chữ).
    static func parseCustom(_ text: String) -> [String] {
        text.split(whereSeparator: { ",，;\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { w in
                w.split(whereSeparator: \.isWhitespace)
                    .map { NSRegularExpression.escapedPattern(for: nfc(String($0))) }
                    .joined(separator: #"\s+"#)
            }
    }

    public func hits(_ text: String) -> [String] {
        guard let regex, !text.isEmpty else { return [] }
        let s = Self.nfc(text) as NSString
        return regex.matches(in: s as String, range: NSRange(location: 0, length: s.length)).map { s.substring(with: $0.range) }
    }

    /// Để hiện lên màn hình / khung nổi / máy Windows: thay từ vi phạm bằng ***.
    public func mask(_ text: String) -> String {
        guard let regex, !text.isEmpty else { return text }
        let s = Self.nfc(text)
        return regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: Self.maskText)
    }

    /// Để đọc thành tiếng: bỏ hẳn từ vi phạm (không đọc "sao sao sao"), dọn dấu câu thừa.
    public func forSpeech(_ text: String) -> String {
        guard let regex, !text.isEmpty else { return text }
        var out = Self.nfc(text)
        out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: " ")
        out = Self.sub(#"\s+([,.!?…])"#, "$1", out)
        out = Self.sub(#"[,;:]+(?=\s*(?:[,.!?…]|$))"#, "", out, options: [.anchorsMatchLines])   // dấu phẩy mồ côi
        out = Self.sub(#"(^|[\n.!?…]\s*)[,;:]\s*"#, "$1", out)
        out = Self.sub(#"[ \t]{2,}"#, " ", out)
        return out.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sub(_ pattern: String, _ template: String, _ s: String,
                            options: NSRegularExpression.Options = []) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return s }
        return re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }
}
