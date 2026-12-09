import SwiftUI
import UniformTypeIdentifiers

struct NotchShape: Shape {
    var topRadius: CGFloat = 7
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        var p = Path()
        let t = topRadius, b = min(bottomRadius, r.height / 2)
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + t, y: r.minY + t), control: CGPoint(x: r.minX + t, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + t + b, y: r.maxY), control: CGPoint(x: r.minX + t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - t, y: r.maxY - b), control: CGPoint(x: r.maxX - t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - t, y: r.minY))
        p.closeSubpath()
        return p
    }
}

struct NotchRootView: View {
    @ObservedObject var model = NotchModel.shared
    @ObservedObject var prefs = Prefs.shared
    @ObservedObject var music = MusicService.shared
    @ObservedObject var countdown = CountdownService.shared
    @ObservedObject var agenda = AgendaService.shared
    @ObservedObject var privacy = PrivacyService.shared
    @ObservedObject var downloads = DownloadsService.shared
    @ObservedObject var focus = FocusService.shared
    @ObservedObject var engine = AssistantEngine.shared
    @ObservedObject var speech = SpeechService.shared

    var body: some View {
        let size = model.currentSize()
        // Boştayken şekil gerçek çentiğin içine tam sığar: üstteki dışa kıvrılan kulaklar da olmaz.
        let tucked = model.tucked
        let shape = NotchShape(topRadius: tucked ? 0 : 7, bottomRadius: model.expanded ? prefs.cornerRadius : (tucked ? 8 : 10))
        let glassy = model.expanded && prefs.theme != "black"
        let glow: Color = (prefs.theme == "glass" || prefs.theme == "black") ? .black : prefs.themeColor1
        ZStack(alignment: .top) {
            NotchBackground(shape: shape, expanded: model.expanded,
                            blackBand: max(model.notchSize.height, 30) / model.expandedSize.height)
                .overlay(
                    shape.stroke(prefs.accentColor.opacity(model.dropTargeted ? 0.9 : 0), lineWidth: 2)
                )
                .shadow(color: glow.opacity(model.expanded ? (glassy ? 0.38 : 0.45) : 0), radius: 20, y: 10)
                // Kapalıyken kanatların kenarını yumuşatır: parlak menü çubuğuyla siyah arasındaki sınır keskin görünmez.
                .shadow(color: .black.opacity(!model.expanded && prefs.wingFeather && size.width > model.notchSize.width + 1 ? 0.7 : 0), radius: 5, y: 1)
            Group {
                if model.expanded {
                    // İçerik her zaman açık boyutta dizilir; çentik küçülürken yeniden dizilmek yerine kırpılır ve solar.
                    ExpandedView()
                        .frame(width: model.expandedSize.width, height: model.expandedSize.height)
                        .transition(AnyTransition.asymmetric(
                            insertion: AnyTransition(.blurReplace).combined(with: .scale(scale: 0.95, anchor: .top)),
                            removal: AnyTransition.opacity.animation(.easeOut(duration: 0.12))))
                } else {
                    // Kanat içeriği, çentik küçüldükten sonra belirir.
                    CollapsedView()
                        .frame(width: size.width, height: size.height)
                        .transition(AnyTransition.asymmetric(
                            insertion: AnyTransition.opacity.animation(.easeIn(duration: 0.16).delay(0.2)),
                            removal: AnyTransition.opacity.animation(.easeOut(duration: 0.08))))
                }
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipShape(shape)
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .onDrop(of: [UTType.fileURL], isTargeted: $model.dropTargeted) { providers in
            if model.expanded, model.tab == .assistant, prefs.isOn(.assistant) {
                AssistantEngine.shared.attach(providers)
                return true
            }
            guard prefs.isOn(.shelf) else { return false }
            ShelfService.shared.add(providers)
            model.expand(tab: Opt.flag("shelf.autoOpen") ? .shelf : nil)
            return true
        }
        .onChange(of: model.dropTargeted) { _, targeted in
            if targeted, prefs.isOn(.shelf), !(model.expanded && model.tab == .assistant) { model.expand(tab: Opt.flag("shelf.autoOpen") ? .shelf : nil) }
        }
        .overlay {
            if model.expanded, !prefs.reduceMotion, engine.busy || speech.listening {
                ActivityGlow(shape: shape, color: speech.listening ? .red : prefs.accentColor)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay { CelebrationLayer() }
        // Açılırken hafif yaylanır; kapanırken yaylanmaz, yoksa şekil çentiğin içine doğru taşar.
        .animation(model.expanded ? .spring(response: 0.38, dampingFraction: 0.76) : .smooth(duration: 0.32), value: size)
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: model.tab)
        .animation(.easeInOut(duration: 0.3), value: engine.busy)
        .animation(.easeInOut(duration: 0.25), value: model.hud)
        .preferredColorScheme(.dark)
    }
}

/// Çentiğin zemini. Kapalıyken düz siyah (fiziksel çentikle birleşir); açıkken üst şerit
/// siyah kalır ve aşağı doğru seçili temaya karışır.
struct NotchBackground: View {
    var shape: NotchShape
    var expanded: Bool
    /// Üstteki tam siyah şeridin yüksekliğe oranı.
    var blackBand: CGFloat
    @ObservedObject var prefs = Prefs.shared
    /// Kapanış animasyonu bitene kadar temalı zemin yerinde kalır; sonra kaldırılır ki boşta çizim yapmasın.
    @State private var themed = false

    var body: some View {
        let theme = (expanded || themed) ? prefs.theme : "black"
        let c1 = prefs.themeColor1, c2 = prefs.themeColor2
        ZStack {
            if theme == "black" {
                shape.fill(Color.black)
            } else {
                glass(dark: theme == "neon" ? 0.78 : (1 - prefs.glassClarity) * 0.9, clear: theme != "neon" && prefs.glassClarity > 0.85)
                if theme == "aurora" {
                    AuroraLayer(colors: [c1, c2, prefs.accentColor])
                        .opacity(0.55)
                        .blendMode(.plusLighter)
                        .clipShape(shape)
                } else if theme == "gradient" {
                    shape.fill(LinearGradient(colors: [c1.opacity(0.6), c2.opacity(0.5)], startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                // Üst şerit: fiziksel çentikle birleşen siyah
                // `notchBlend` büyüdükçe tam siyah bölge aşağıya uzar; çentik büyüyormuş gibi görünür.
                let blend: Double = prefs.notchBlend
                let solid: Double = min(0.9, Double(blackBand) + 0.34 * blend)
                shape.fill(LinearGradient(stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: solid),
                    .init(color: .black.opacity(0.4 + 0.5 * blend), location: min(0.94, solid + 0.14)),
                    .init(color: .black.opacity(0.1 + 0.6 * blend), location: min(0.97, solid + 0.4)),
                    .init(color: .black.opacity(0.5 * blend), location: 1),
                ], startPoint: .top, endPoint: .bottom))
                border(theme, c1, c2)
                // Kapanırken siyah, temalı zeminin üzerine yumuşakça gelir.
                shape.fill(Color.black).opacity(expanded ? 0 : 1)
            }
        }
        .animation(.easeInOut(duration: 0.24), value: expanded)
        .onChange(of: expanded) { _, isOpen in
            if isOpen {
                themed = true
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { if !self.expanded { themed = false } }
            }
        }
        .onAppear { themed = expanded }
    }

    @ViewBuilder private func glass(dark: Double, clear: Bool) -> some View {
        if #available(macOS 26.0, *) {
            Color.clear.glassEffect(clear ? .clear : .regular.tint(.black.opacity(dark)), in: shape)
        } else {
            shape.fill(.ultraThinMaterial)
            shape.fill(.black.opacity(dark))
        }
    }

    /// Kenar ışığı yalnızca siyah şeridin altında görünür.
    private var fade: LinearGradient {
        LinearGradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: .clear, location: blackBand),
            .init(color: .white, location: min(0.95, blackBand + 0.3)),
            .init(color: .white, location: 1),
        ], startPoint: .top, endPoint: .bottom)
    }

    @ViewBuilder private func border(_ theme: String, _ c1: Color, _ c2: Color) -> some View {
        switch theme {
        case "neon":
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
                let angle = Angle.degrees(ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 8) / 8 * 360)
                let ring = AngularGradient(colors: [c1, c2, prefs.accentColor, c1], center: .center, angle: angle)
                ZStack {
                    shape.stroke(ring, lineWidth: 5).blur(radius: 7).opacity(0.9)
                    shape.stroke(ring, lineWidth: 1.6)
                }
                .mask(fade)
            }
        case "aurora", "gradient":
            let line = LinearGradient(colors: [c1, c2], startPoint: .leading, endPoint: .trailing)
            ZStack {
                shape.stroke(line, lineWidth: 4).blur(radius: 6).opacity(0.7)
                shape.stroke(line, lineWidth: 1.1).opacity(0.9)
            }
            .mask(fade)
        default:
            shape.stroke(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.38)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
                .mask(fade)
        }
    }
}

/// Yavaşça dolaşan, bulanık renk bulutları.
struct AuroraLayer: View {
    var colors: [Color]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            Canvas { g, size in
                g.addFilter(.blur(radius: 44))
                let w: Double = Double(size.width)
                let h: Double = Double(size.height)
                for (i, c) in colors.enumerated() {
                    // Tür denetimi uzamasın diye adımlar ayrı ve türleri açık yazıldı.
                    let p: Double = Double(i)
                    let ax: Double = t * (0.23 + 0.07 * p) + p * 2.1
                    let ay: Double = t * (0.19 + 0.05 * p) + p * 1.3
                    let x: Double = w * (0.5 + 0.42 * sin(ax))
                    let y: Double = h * (0.66 + 0.26 * cos(ay))
                    let r: Double = h * (0.5 + 0.1 * sin(t * 0.3 + p))
                    let rect = CGRect(x: x - r * 1.5, y: y - r, width: r * 3.0, height: r * 2.0)
                    g.fill(Path(ellipseIn: rect), with: .color(c))
                }
            }
        }
    }
}

extension View {
    /// Cam üzerinde duran yarı saydam kart: hafif dolgu ve üstten vuran ışık kenarı.
    func glassCard<S: InsettableShape>(_ shape: S) -> some View {
        self.background(.white.opacity(0.10), in: shape)
            .overlay(shape.strokeBorder(LinearGradient(
                colors: [.white.opacity(0.30), .white.opacity(0.05)],
                startPoint: .top, endPoint: .bottom), lineWidth: 0.8))
    }
}

// MARK: - Kapalı çentik

struct CollapsedView: View {
    @ObservedObject var model = NotchModel.shared
    @ObservedObject var music = MusicService.shared
    @ObservedObject var countdown = CountdownService.shared
    @ObservedObject var agenda = AgendaService.shared
    @ObservedObject var downloads = DownloadsService.shared
    @ObservedObject var focus = FocusService.shared

    var body: some View {
        HStack(spacing: 0) {
            left.frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: model.notchSize.width - 14)
            right.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
        .onTapGesture { model.expand() }
    }

    @ViewBuilder var left: some View {
        if let hud = model.hud {
            HStack(spacing: 6) {
                if let image = hud.image {
                    Image(nsImage: image).resizable().frame(width: 18, height: 18)
                } else {
                    Image(systemName: hud.icon).foregroundStyle(hud.tint)
                }
                if let leftText = hud.leftText {
                    Text(leftText).lineLimit(1)
                } else if hud.value != nil {
                    Text(hud.title).lineLimit(1)
                }
            }
            .font(.system(size: 12, weight: .semibold))
        } else if model.compactTimer {
            Image(systemName: countdown.pomodoro ? (countdown.working ? "brain.head.profile" : "cup.and.saucer.fill") : "timer")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.orange)
        } else if model.compactMeeting, let e = agenda.next {
            HStack(spacing: 5) {
                Image(systemName: e.url != nil ? "video.fill" : "calendar").foregroundStyle(e.color)
                Text(e.title).lineLimit(1).truncationMode(.tail)
            }
            .font(.system(size: 11, weight: .semibold))
        } else if model.compactDownload, let d = downloads.current {
            HStack(spacing: 5) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.blue)
                Text(d.name).lineLimit(1).truncationMode(.middle)
            }
            .font(.system(size: 11, weight: .semibold))
        } else if model.compactMusic {
            ArtworkView(image: music.artwork, size: 20, radius: 5)
        } else if model.compactFocus, let mode = focus.current {
            Image(systemName: mode.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(.indigo)
        }
    }

    var right: some View {
        HStack(spacing: 6) {
            rightMain
            if model.hud == nil, model.compactPrivacy { PrivacyDots() }
        }
    }

    @ViewBuilder var rightMain: some View {
        if let hud = model.hud {
            if let v = hud.value {
                HStack(spacing: 6) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.18))
                            Capsule().fill(hud.tint).frame(width: max(4, geo.size.width * v))
                        }
                    }
                    .frame(width: 54, height: 5)
                    Text(hud.label ?? "\(Int((v * 100).rounded()))")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .contentTransition(.numericText())
                        .frame(width: 30, alignment: .trailing)
                }
            } else {
                Text(hud.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            }
        } else if model.compactTimer {
            Text(formatClock(countdown.remaining))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.orange)
                .contentTransition(.numericText(countsDown: true))
                .animation(.default, value: Int(countdown.remaining))
        } else if model.compactMeeting, let e = agenda.next {
            TimelineView(.periodic(from: .now, by: 20)) { _ in
                Text(e.countdown).font(.system(size: 12, weight: .semibold).monospacedDigit())
            }
        } else if model.compactDownload, let d = downloads.current {
            Text(DownloadsService.size(d.bytes)).font(.system(size: 11, weight: .semibold).monospacedDigit())
        } else if model.compactMusic {
            EqualizerBars().frame(width: 18, height: 14)
        }
    }
}

struct EqualizerBars: View {
    @ObservedObject var visualizer = AudioVisualizer.shared

    var body: some View {
        if visualizer.active {
            // Gerçek ses düzeyleri
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    Capsule().fill(Color.green).frame(width: 2.5, height: 14 * CGFloat(max(0.14, visualizer.levels[i])))
                }
            }
            .animation(.linear(duration: 0.08), value: visualizer.levels)
        } else {
            simulated
        }
    }

    private var simulated: some View {
        TimelineView(.animation(minimumInterval: 0.1)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    let h = 0.3 + 0.7 * abs(sin(t * (2.1 + Double(i) * 0.7) + Double(i)))
                    Capsule().fill(Color.green).frame(width: 2.5, height: 14 * h)
                }
            }
        }
    }
}

// MARK: - Açık çentik

struct ExpandedView: View {
    @ObservedObject var model = NotchModel.shared
    @ObservedObject var prefs = Prefs.shared

    var body: some View {
        VStack(spacing: 0) {
            TopBar().frame(height: max(model.notchSize.height, 30))
            Group {
                switch model.tab {
                case .home: HomeView()
                case .assistant: AssistantView()
                case .tools: ToolsView()
                case .shelf: ShelfView()
                case .apps: LauncherView()
                case .today: TodayView()
                case .mirror: MirrorView()
                }
            }
            .id(model.tab)
            .transition(.blurReplace)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 22)
            .padding(.top, 6)
            .padding(.bottom, 12)
        }
        .foregroundStyle(.white)
    }
}

struct TopBar: View {
    @ObservedObject var model = NotchModel.shared
    @ObservedObject var prefs = Prefs.shared
    @ObservedObject var battery = BatteryService.shared
    @ObservedObject var weather = WeatherService.shared
    @ObservedObject var privacy = PrivacyService.shared
    @ObservedObject var mic = MicState.shared
    @Namespace private var tabSpace

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(model.availableTabs) { tab in
                    Button { model.tab = tab } label: {
                        Image(systemName: tab.icon)
                            .font(.system(size: 12, weight: .semibold))
                            .symbolEffect(.bounce, value: model.tab == tab)
                            .frame(width: 30, height: 22)
                            .background {
                                if model.tab == tab {
                                    Capsule().fill(Color.white.opacity(0.20))
                                        .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.8))
                                        .matchedGeometryEffect(id: "selected-tab", in: tabSpace)
                                }
                            }
                            .foregroundStyle(model.tab == tab ? .white : .white.opacity(0.55))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(tab.title)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Color.clear.frame(width: model.notchSize.width - 10)

            HStack(spacing: 10) {
                if prefs.isOn(.privacy), privacy.micOn || mic.muted {
                    Button { Microphone.toggle() } label: {
                        Image(systemName: mic.muted ? "mic.slash.fill" : "mic.fill").foregroundStyle(mic.muted ? .red : .orange)
                    }
                    .buttonStyle(HoverIconStyle())
                    .help(mic.muted ? L("Mikrofonu aç") : L("Mikrofonu kapat"))
                }
                if prefs.isOn(.focus), let mode = FocusService.shared.current {
                    Image(systemName: mode.symbol).foregroundStyle(.indigo).help(mode.name)
                }
                if prefs.isOn(.weather), let w = weather.current {
                    Label("\(prefs.temp(w.temperature))°", systemImage: w.symbol)
                        .labelStyle(.titleAndIcon)
                        .symbolEffect(.bounce, value: w.code)
                }
                if prefs.isOn(.battery), let level = battery.level {
                    // Pile tıklanınca Ayarlar'ın Güç sayfası açılır.
                    Button { AppDelegate.showSettings(page: .power) } label: {
                        HStack(spacing: 3) {
                            Image(systemName: battery.symbol)
                                .foregroundStyle(battery.onAC ? .green : (level <= 20 ? .red : .white))
                            Text("%\(level)").contentTransition(.numericText())
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(battery.timeRemaining)
                    .animation(.default, value: level)
                }
                Button { AppDelegate.showSettings() } label: {
                    Image(systemName: "gearshape.fill").foregroundStyle(.white.opacity(0.6))
                        .overlay(alignment: .topTrailing) {
                            if Updater.shared.updateAvailable {
                                Circle().fill(.blue).frame(width: 6, height: 6).offset(x: 3, y: -2)
                            }
                        }
                }
                .buttonStyle(HoverIconStyle())
                .help(L("Ayarlar"))
            }
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 22)
    }
}

// MARK: - Ana sekme

struct HomeView: View {
    @ObservedObject var prefs = Prefs.shared

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            if prefs.isOn(.music) {
                MusicCard().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if prefs.isOn(.calendar) || prefs.isOn(.reminders) || prefs.isOn(.weather) || prefs.isOn(.ticker) || prefs.isOn(.clocks) {
                AgendaColumn().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if !prefs.isOn(.music) && !prefs.isOn(.calendar) && !prefs.isOn(.reminders) && !prefs.isOn(.weather) {
                EmptyHint(icon: "square.dashed", text: L("Ana sekmede gösterilecek modül açık değil.\nAyarlardan modülleri açabilirsiniz."))
            }
        }
    }
}

struct EmptyHint: View {
    var icon: String
    var text: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 24)).foregroundStyle(.white.opacity(0.35))
            Text(text).font(.system(size: 12)).multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.5))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SectionTitle: View {
    var text: String
    var body: some View {
        Text(text.uppercased(with: appLocale))
            .font(.system(size: 9.5, weight: .bold))
            .kerning(0.6)
            .foregroundStyle(.white.opacity(0.4))
    }
}

struct ArtworkView: View {
    var image: NSImage?
    var size: CGFloat
    var radius: CGFloat
    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    LinearGradient(colors: [.purple.opacity(0.7), .blue.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").font(.system(size: size * 0.4)).foregroundStyle(.white.opacity(0.8))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct PillButtonStyle: ButtonStyle {
    var tint: Color = .white.opacity(0.14)
    func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, tint: tint)
    }

    private struct PillBody: View {
        let configuration: Configuration
        let tint: Color
        @State private var hover = false

        var body: some View {
            configuration.label
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(tint.opacity(configuration.isPressed ? 0.6 : 1), in: Capsule())
                .overlay(Capsule().fill(.white.opacity(hover ? 0.08 : 0)))
                .overlay(Capsule().strokeBorder(LinearGradient(
                    colors: [.white.opacity(hover ? 0.5 : 0.32), .white.opacity(0.06)],
                    startPoint: .top, endPoint: .bottom), lineWidth: 0.8))
                .contentShape(Capsule())
                .scaleEffect(configuration.isPressed ? 0.94 : (hover ? 1.05 : 1))
                .animation(.spring(response: 0.25, dampingFraction: 0.6), value: hover)
                .animation(.spring(response: 0.2, dampingFraction: 0.7), value: configuration.isPressed)
                .onHover { hover = $0 }
        }
    }
}

/// Simge düğmeleri: üzerine gelince büyür, basınca küçülür.
struct HoverIconStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration)
    }

    private struct HoverBody: View {
        let configuration: Configuration
        @State private var hover = false

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed ? 0.85 : (hover ? 1.18 : 1))
                .brightness(hover ? 0.15 : 0)
                .animation(.spring(response: 0.25, dampingFraction: 0.55), value: hover)
                .animation(.spring(response: 0.2, dampingFraction: 0.7), value: configuration.isPressed)
                .onHover { hover = $0 }
        }
    }
}
