import SwiftUI

// Giao diện: nền đen với vệt sáng vàng hổ phách, thẻ kính lỏng, điểm nhấn gradient bạc kim loại, chữ mảnh.

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}

enum Theme {
    static let bgTop = Color(hex: 0x0B0B0D)
    static let bgBottom = Color(hex: 0x050506)
    static let rail = Color.white.opacity(0.04)
    static let card = Color.white.opacity(0.045)
    static let cardDeep = Color.white.opacity(0.03)
    /// Bạc sáng (điểm nhấn chính: biểu tượng đang chọn, số liệu).
    static let cyan = Color(hex: 0xF2F3F5)
    /// Thép xám.
    static let violet = Color(hex: 0x8C919B)
    /// Vàng hổ phách (điểm nhấn phụ, như vệt sáng ở nền).
    static let pink = Color(hex: 0xF0A24A)
    static let gold = Color(hex: 0xF0A24A)
    static let text2 = Color.white.opacity(0.55)

    /// Gradient kim loại: trắng → bạc → thép → bạc sáng.
    static let metalStops: [Color] = [Color(hex: 0xFFFFFF), Color(hex: 0xC9CDD4), Color(hex: 0x7D828C),
                                      Color(hex: 0xE4E6EA), Color(hex: 0xA6ABB4)]
    static let accent = LinearGradient(colors: metalStops, startPoint: .leading, endPoint: .trailing)
    static let accentDiag = LinearGradient(colors: metalStops, startPoint: .topLeading, endPoint: .bottomTrailing)
    static let hero = LinearGradient(colors: [Color.white.opacity(0.10), Color.white.opacity(0.03)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing)
    static let background = LinearGradient(colors: [bgTop, bgBottom], startPoint: .top, endPoint: .bottom)

    /// Tiêu đề lớn: mảnh, khít chữ.
    static func heading(_ size: CGFloat) -> Font { .system(size: size, weight: .light) }
}

/// Nền: đen, vài vệt sáng vàng hổ phách và bạc loang mờ, chữ "LiveDub" viền mờ khổng lồ ở đáy.
struct AppBackground: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                Theme.background
                // Vệt sáng vàng cong (hai elip mảnh xoay chéo, làm mờ mạnh).
                Ellipse().stroke(Theme.gold.opacity(0.55), lineWidth: 26)
                    .frame(width: w * 0.62, height: h * 0.34)
                    .rotationEffect(.degrees(-18))
                    .offset(x: -w * 0.12, y: -h * 0.22)
                    .blur(radius: 38)
                Ellipse().stroke(Color(hex: 0xFFC27A).opacity(0.35), lineWidth: 10)
                    .frame(width: w * 0.48, height: h * 0.22)
                    .rotationEffect(.degrees(-24))
                    .offset(x: -w * 0.04, y: -h * 0.26)
                    .blur(radius: 14)
                // Khối thép xám sáng mờ.
                Ellipse().fill(Color(hex: 0x6F7480).opacity(0.35))
                    .frame(width: w * 0.55, height: h * 0.45)
                    .offset(x: w * 0.22, y: -h * 0.05)
                    .blur(radius: 90)
                Circle().fill(Theme.gold.opacity(0.16))
                    .frame(width: w * 0.5)
                    .offset(x: -w * 0.3, y: h * 0.35)
                    .blur(radius: 120)
                // Chữ viền mờ khổng lồ.
                Text("LiveDub")
                    .font(.system(size: h * 0.36, weight: .light))
                    .foregroundStyle(LinearGradient(colors: [Color.white.opacity(0.07), Color.white.opacity(0.0)],
                                                    startPoint: .top, endPoint: .bottom))
                    .lineLimit(1).minimumScaleFactor(0.3)
                    .frame(width: w)
                    .offset(y: h * 0.36)
                // Lưới chấm rất mờ.
                Canvas { ctx, size in
                    let step: CGFloat = 28
                    var y: CGFloat = 0
                    while y < size.height {
                        var x: CGFloat = 0
                        while x < size.width {
                            ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.2, height: 1.2)), with: .color(.white.opacity(0.05)))
                            x += step
                        }
                        y += step
                    }
                }
            }
            .frame(width: w, height: h)
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Kính lỏng: làm mờ nền phía sau, phủ trắng rất nhẹ, viền sáng gradient (sáng ở góc trên), bóng phát sáng nhẹ.
struct GlassStyle: ViewModifier {
    var radius: CGFloat = 22
    var glow: Color = .white
    var glowAmount: Double = 0.06
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(LinearGradient(colors: [Color.white.opacity(0.09), Color.white.opacity(0.015)],
                                              startPoint: .top, endPoint: .bottom))
                }
            )
            .overlay(
                shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.42), Color.white.opacity(0.06),
                                                           Color.white.opacity(0.18)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            )
            .shadow(color: glow.opacity(glowAmount), radius: 22)
            .shadow(color: .black.opacity(0.45), radius: 18, y: 10)
    }
}

/// Thẻ kính bo tròn.
struct CardStyle: ViewModifier {
    var padding: CGFloat = 16
    var fill: Color = Theme.card
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .modifier(GlassStyle())
    }
}

extension View {
    func card(padding: CGFloat = 16, fill: Color = Theme.card) -> some View { modifier(CardStyle(padding: padding, fill: fill)) }
    func glass(radius: CGFloat = 22, glow: Color = .white, amount: Double = 0.06) -> some View {
        modifier(GlassStyle(radius: radius, glow: glow, glowAmount: amount))
    }
}

/// Tiêu đề nhỏ in hoa, giãn chữ.
struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(.system(size: 11, weight: .medium)).kerning(3)
            .foregroundStyle(.white.opacity(0.7))
    }
}

/// Viên thông tin nhỏ (kính).
struct Chip: View {
    let icon: String
    let text: String
    var tint: Color = Theme.cyan
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).foregroundStyle(.white.opacity(0.9))
        }
        .font(.system(size: 12, weight: .regular))
        .padding(.horizontal, 11).padding(.vertical, 6)
        .background(Capsule().fill(Color.white.opacity(0.07)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14)))
    }
}

/// Nút viên thuốc: nổi bật = trắng đặc chữ đen (như "Join Waitlist"), thường = kính.
struct PillButtonStyle: ButtonStyle {
    var prominent = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: prominent ? .semibold : .regular))
            .foregroundStyle(prominent ? Color.black : .white)
            .padding(.horizontal, 15).padding(.vertical, 7)
            .background(Capsule().fill(prominent ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.white.opacity(0.07))))
            .overlay(Capsule().strokeBorder(Color.white.opacity(prominent ? 0 : 0.18)))
            .shadow(color: .white.opacity(prominent ? 0.25 : 0), radius: 10)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

// MARK: - Logo (vẽ theo AppIcon: bong bóng lời nói + sóng âm)

/// Toạ độ trong khung 1024 của AppIcon; vùng logo ~ x 200…824, y 206…830.
private enum LogoGeo {
    static let box = CGRect(x: 200, y: 206, width: 624, height: 624)
    static func map(_ p: CGPoint, _ r: CGRect) -> CGPoint {
        CGPoint(x: r.minX + (p.x - box.minX) / box.width * r.width, y: r.minY + (p.y - box.minY) / box.height * r.height)
    }
    static func scale(_ r: CGRect) -> CGFloat { r.width / box.width }
    static let bars: [(x: CGFloat, h: CGFloat)] = [(362, 70), (437, 170), (512, 250), (587, 170), (662, 70)]
    static let midY: CGFloat = (250 + 660) / 2
}

struct LogoBubble: Shape {
    func path(in r: CGRect) -> Path {
        let L: CGFloat = 238, R: CGFloat = 786, T: CGFloat = 250, B: CGFloat = 660, rad: CGFloat = 120
        func m(_ x: CGFloat, _ y: CGFloat) -> CGPoint { LogoGeo.map(CGPoint(x: x, y: y), r) }
        let k = rad * LogoGeo.scale(r)
        var p = Path()
        p.move(to: m(L + rad, T))
        p.addLine(to: m(R - rad, T))
        p.addArc(tangent1End: m(R, T), tangent2End: m(R, T + rad), radius: k)
        p.addLine(to: m(R, B - rad))
        p.addArc(tangent1End: m(R, B), tangent2End: m(R - rad, B), radius: k)
        p.addLine(to: m(476, B))
        p.addLine(to: m(330, 786))
        p.addLine(to: m(372, B))
        p.addArc(tangent1End: m(L, B), tangent2End: m(L, B - rad), radius: k)
        p.addLine(to: m(L, T + rad))
        p.addArc(tangent1End: m(L, T), tangent2End: m(L + rad, T), radius: k)
        p.closeSubpath()
        return p
    }
}

/// Một vạch sóng âm thứ `index`, cao theo `level` (0…1, 1 = như logo).
struct LogoBar: Shape {
    let index: Int
    var level: CGFloat
    var animatableData: CGFloat { get { level } set { level = newValue } }
    func path(in r: CGRect) -> Path {
        let b = LogoGeo.bars[index]
        let h = max(6, b.h * level)
        var p = Path()
        p.move(to: LogoGeo.map(CGPoint(x: b.x, y: LogoGeo.midY - h / 2), r))
        p.addLine(to: LogoGeo.map(CGPoint(x: b.x, y: LogoGeo.midY + h / 2), r))
        return p
    }
}

/// Logo tĩnh, tô gradient.
struct LogoMark: View {
    var size: CGFloat
    var body: some View {
        ZStack {
            LogoBubble().stroke(Theme.accentDiag, style: StrokeStyle(lineWidth: size * 56 / 624, lineCap: .round, lineJoin: .round))
            ForEach(0..<5, id: \.self) { i in
                LogoBar(index: i, level: 1)
                    .stroke(Theme.accentDiag, style: StrokeStyle(lineWidth: size * 44 / 624, lineCap: .round))
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Intro khi mở app

struct IntroView: View {
    var onFinish: () -> Void
    @State private var drawn: CGFloat = 0
    @State private var levels: [CGFloat] = Array(repeating: 0.05, count: 5)
    @State private var showText = false
    @State private var glow = false
    @State private var leaving = false

    private let size: CGFloat = 220

    var body: some View {
        ZStack {
            AppBackground()
            RadialGradient(colors: [Theme.gold.opacity(glow ? 0.22 : 0.05), .clear], center: .center,
                           startRadius: 10, endRadius: glow ? 460 : 200)
            VStack(spacing: 26) {
                ZStack {
                    // Vẽ xong thì dùng đường liền (đường cắt trim để lại nốt cộm ở chỗ nối đầu–cuối).
                    (drawn < 1 ? AnyShape(LogoBubble().trim(from: 0, to: drawn)) : AnyShape(LogoBubble()))
                        .stroke(Theme.accentDiag, style: StrokeStyle(lineWidth: size * 56 / 624, lineCap: .round, lineJoin: .round))
                    ForEach(0..<5, id: \.self) { i in
                        LogoBar(index: i, level: levels[i])
                            .stroke(Theme.accentDiag, style: StrokeStyle(lineWidth: size * 44 / 624, lineCap: .round))
                    }
                }
                .frame(width: size, height: size)
                .shadow(color: .white.opacity(glow ? 0.35 : 0), radius: glow ? 26 : 0)
                .shadow(color: Theme.gold.opacity(glow ? 0.35 : 0), radius: 50)

                VStack(spacing: 8) {
                    Text("TA-LiveDub")
                        .font(.system(size: 58, weight: .light)).kerning(-1)
                        .foregroundStyle(Theme.accent)
                        .shadow(color: .white.opacity(0.35), radius: 14)
                    Text("LỒNG TIẾNG VIỆT CHO VIDEO YOUTUBE")
                        .font(.system(size: 12, weight: .regular)).kerning(5)
                        .foregroundStyle(.white.opacity(0.6))
                }
                .opacity(showText ? 1 : 0)
                .offset(y: showText ? 0 : 14)
            }
            .scaleEffect(leaving ? 1.08 : 1)
        }
        .opacity(leaving ? 0 : 1)
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { finish() }
        .task { await play() }
    }

    private func play() async {
        withAnimation(.easeOut(duration: 0.9)) { drawn = 1 }
        withAnimation(.easeInOut(duration: 1.6)) { glow = true }
        try? await Task.sleep(nanoseconds: 450_000_000)
        // Các vạch sóng âm bật lên lần lượt rồi nhún như đang nói.
        for i in 0..<5 {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.5)) { levels[i] = 1 }
            try? await Task.sleep(nanoseconds: 70_000_000)
        }
        withAnimation(.easeOut(duration: 0.5)) { showText = true }
        let pattern: [[CGFloat]] = [[0.6, 1, 0.5, 0.9, 0.7], [1, 0.55, 1, 0.6, 1], [0.7, 0.9, 0.65, 1, 0.5], [1, 1, 1, 1, 1]]
        for lv in pattern {
            try? await Task.sleep(nanoseconds: 260_000_000)
            withAnimation(.easeInOut(duration: 0.24)) { levels = lv }
        }
        try? await Task.sleep(nanoseconds: 450_000_000)
        finish()
    }

    private func finish() {
        guard !leaving else { return }
        withAnimation(.easeIn(duration: 0.45)) { leaving = true }
        Task {
            try? await Task.sleep(nanoseconds: 460_000_000)
            onFinish()
        }
    }
}
