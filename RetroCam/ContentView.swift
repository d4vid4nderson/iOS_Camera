import Combine
import SwiftUI

private extension Font {
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

private let cameraBody = Color(white: 0.09)

/// The settings that live behind the icon bar.
private enum SettingPanel: String, Identifiable {
    case film, adjust, fx, lens, exposure, grain, border
    var id: String { rawValue }

    var title: String {
        switch self {
        case .film: return "FILM"
        case .adjust: return "ADJUST"
        case .fx: return "FX"
        case .lens: return "LENS"
        case .exposure: return "EXPOSURE"
        case .grain: return "GRAIN"
        case .border: return "FORMAT"
        }
    }

    var symbol: String {
        switch self {
        case .film: return "film"
        case .adjust: return "slider.horizontal.3"
        case .fx: return "wand.and.rays"
        case .lens: return "camera.aperture"
        case .exposure: return "plusminus.circle"
        case .grain: return "aqi.medium"
        case .border: return "photo.artframe"
        }
    }
}

struct ContentView: View {
    @StateObject private var camera = CameraModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var focusPoint: CGPoint?
    @State private var showingPrint = false
    /// Open the roll viewer on the roll in the camera (frame counter) rather than the
    /// newest print (thumbnail).
    @State private var rollsFromCounter = false
    /// The settings panel floating over the bottom of the viewfinder, if any.
    /// It overlays the viewfinder, so opening it never moves the viewfinder or the shutter.
    @State private var openPanel: SettingPanel?
    /// Which setting the ADJUST panel's dial is editing.
    @State private var adjusting: AdjustParam = .contrast
    /// Which shelf the film picker shows: colour films or black & white.
    @State private var colorShelf = false
    /// Saving or renaming a film: shows the name card.
    @State private var naming: FilmNaming?
    @State private var filmName = ""
    @FocusState private var nameFieldFocused: Bool
    /// Long-pressed film card whose actions (rename, reset, delete) the FILM panel shows.
    /// Film whose recipe is being shared (QR / link).
    @State private var filmShare: ShareItems?
    @State private var preparingShare = false
    /// A film someone shared, waiting for "ADD".
    @State private var incomingFilm: FilmStock?
    @State private var incomingRoll: IncomingRoll?
    @State private var incomingUser: IncomingUser?
    @State private var showingWelcome = WelcomeView.isNeeded()
    @State private var showingProfile = false
    @State private var profile = Profile.load()
    @State private var confirmingDelete = false
    @AppStorage(ShutterFinish.storageKey) private var finishRaw = ShutterFinish.copper.rawValue

    private var finish: ShutterFinish { ShutterFinish(rawValue: finishRaw) ?? .copper }
    /// The app's one accent: always the shutter's finish (copper by default).
    private var accent: Color { finish.palette.accent }

    var body: some View {
        ZStack {
            cameraBody.ignoresSafeArea()

            VStack(spacing: 12) {
                // Spare height on tall phones goes above the camera body, not between
                // the icon bar and the shutter: everything sits low, near the thumb,
                // and the shutter stays close to the settings it works with.
                Spacer(minLength: 0)
                topPlate
                    .padding(.horizontal, 16)
                    // Above the viewfinder for taps: the live preview can reach past its frame.
                    .zIndex(1)
                // Full screen width: the 3:4 frame is as big as the phone's width allows.
                viewfinder
                    .overlay { panelLayer }
                iconBar
                    .padding(.horizontal, 12)
                Spacer(minLength: 4).frame(maxHeight: 24)
                controls
                    .padding(.horizontal, 16)
            }
            .padding(.vertical, 8)

            // While the roll viewer covers the camera, it shows (and reads out) messages itself.
            if let message = camera.message, !showingPrint {
                toast(message)
            }

            if let naming {
                nameCard(naming)
                    .transition(.opacity)
            }

            if let film = incomingFilm {
                importCard(film)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea(.keyboard)
        .animation(.snappy(duration: 0.2), value: naming)
        .onChange(of: openPanel) { _, _ in
            confirmingDelete = false
        }
        .preferredColorScheme(.dark)
        .tint(accent)
        .statusBarHidden()
        .onAppear { camera.start() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: camera.start()
            case .background: camera.stop()
            default: break
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: camera.framesShot)
        .fullScreenCover(isPresented: $showingPrint) {
            RollViewer(camera: camera, accent: accent, opensInCamera: rollsFromCounter)
        }
        .sheet(item: $filmShare) { item in
            ShareSheetView(item: item)
        }
        .sheet(isPresented: $showingProfile) {
            ProfileSheet(camera: camera, accent: accent) { profile = $0 }
        }
        .fullScreenCover(item: $incomingRoll) { ref in
            SharedRollView(rollID: ref.id, camera: camera, accent: accent)
        }
        .fullScreenCover(item: $incomingUser) { user in
            UserProfileView(userID: user.id, camera: camera, accent: accent)
        }
        .fullScreenCover(isPresented: $showingWelcome) {
            WelcomeView(accent: accent) {
                showingWelcome = false
                profile = Profile.load()
            }
        }
        .onReceive(Account.shared.$headshotVersion.dropFirst()) { _ in profile = Profile.load() }
        .onReceive(NotificationCenter.default.publisher(for: .showCamera)) { _ in
            // The camera control (Control Center, Lock Screen): back to the viewfinder.
            showingPrint = false
            showingProfile = false
            filmShare = nil
            incomingRoll = nil
            incomingUser = nil
        }
        .onOpenURL { url in
            if let film = FilmCode.film(from: url) {
                withAnimation(.snappy(duration: 0.2)) { incomingFilm = film }
            } else if let id = ShareLinks.rollID(from: url) {
                showingPrint = false
                incomingRoll = IncomingRoll(id: id)
            } else if let id = ShareLinks.userID(from: url) ?? ShareLinks.userHandle(from: url) {
                showingPrint = false
                showingProfile = false
                incomingUser = IncomingUser(id: id)
            } else {
                camera.message = "That link didn't work."
            }
        }
    }

    /// The open settings panel, laid over the viewfinder along whichever edge is "down"
    /// for the person holding the phone: the bottom when upright, the side when it's
    /// turned. The panel is built in a box the shape of the viewfinder *as they see it*
    /// (width and height swapped when sideways) and the box is turned to match, so the
    /// panel reads level and scrubs/scrolls along their horizontal.
    private var panelLayer: some View {
        GeometryReader { geo in
            let sideways = abs(camera.uiRotation) == 90
            let box = sideways ? CGSize(width: geo.size.height, height: geo.size.width) : geo.size
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                if let panel = openPanel {
                    panelView(panel)
                        .padding(8)
                        .transition(.opacity.combined(with: .offset(y: 14)))
                }
            }
            .frame(width: box.width, height: box.height)
            .rotationEffect(.degrees(camera.uiRotation))
            .frame(width: geo.size.width, height: geo.size.height)
            .animation(.snappy(duration: 0.3), value: camera.uiRotation)
        }
    }

    /// The develop setting's icon on the top plate: now, at the end of the roll, or overnight.
    private var developSymbol: String {
        switch camera.developMode {
        case .instant: return "bolt.fill"
        case .rollEnd: return "film"
        case .nextMorning: return "sunrise.fill"
        }
    }

    private func toggle(_ panel: SettingPanel) {
        withAnimation(.snappy(duration: 0.25)) {
            openPanel = openPanel == panel ? nil : panel
        }
    }

    // MARK: Top plate: roll and frame count, film loaded, your profile

    private var topPlate: some View {
        HStack(alignment: .center) {
            // Roll and frame count: opens the roll in the camera.
            Button {
                rollsFromCounter = true
                showingPrint = true
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(camera.roll.title.uppercased())
                        .font(.mono(8, .semibold)).foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(String(format: "%02d", camera.framesShot) + "/\(CameraModel.rollLength)")
                        .font(.mono(15, .bold)).foregroundStyle(accent)
                        .contentTransition(.numericText())
                    // How this roll develops (changed in the roll viewer this opens).
                    HStack(spacing: 3) {
                        Image(systemName: developSymbol).font(.system(size: 7, weight: .bold))
                        Text(camera.developMode.label).font(.mono(8, .semibold))
                    }
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
                .frame(width: 96, height: 48, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(camera.roll.title), frame \(camera.framesShot) of \(CameraModel.rollLength), develops \(camera.developMode.label.lowercased())")
            .accessibilityHint("Open this roll")
            // Hidden: long-press for a camera-orientation readout (for bug reports).
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.8).onEnded { _ in camera.showDiagnostics.toggle() })

            Spacer(minLength: 0)

            // Film loaded: opens the film picker.
            Button { toggle(.film) } label: {
                HStack(spacing: 6) {
                    Text(camera.stock.name).font(.mono(12, .semibold))
                    Text("\(camera.stock.iso)").font(.mono(10)).foregroundStyle(.secondary)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(openPanel == .film ? 180 : 0))
                }
                .padding(.horizontal, 12)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Choose film")

            Spacer(minLength: 0)

            // One tap between black & white and colour: loads the film of the other kind used
            // last. Same width as the counter, so the film stays centred. (Your profile is by
            // the shutter.)
            Button {
                withAnimation(.snappy(duration: 0.2)) { camera.loadFilm(color: !camera.stock.color) }
            } label: {
                HStack(spacing: 0) {
                    ForEach([false, true], id: \.self) { color in
                        let on = camera.stock.color == color
                        Text(color ? "COL" : "B&W")
                            .font(.mono(9, .bold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 22)
                            .background(Capsule().fill(on ? accent : Color.clear))
                            .foregroundStyle(on ? Color.black : Color.secondary)
                    }
                }
                .padding(2)
                .background(Capsule().fill(Color(white: 0.15)))
                .frame(width: 90, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.selection, trigger: camera.stock.color)
            .accessibilityLabel(camera.stock.color ? "Color film" : "Black and white film")
            .accessibilityHint(camera.stock.color ? "Switch to your last black and white film" : "Switch to your last color film")
        }
        .frame(height: 44)
    }

    private var flashSymbol: String {
        switch camera.flash {
        case .off: return "bolt.slash"
        case .auto: return "bolt.badge.automatic"
        case .on: return "bolt.fill"
        }
    }

    // MARK: Icon bar: every setting one tap away, opening above the bar

    private var iconBar: some View {
        HStack(spacing: 2) {
            barItem(.film, value: camera.stock.shortName)
            barItem(.adjust, value: camera.isFilmEdited ? "EDITED" : "EDIT",
                    highlighted: camera.isFilmEdited)
            if camera.lenses.count > 1 {
                barItem(.lens, value: camera.lens.map { "\($0.focalLength)" } ?? "—")
            }
            barItem(.exposure, value: exposureText, highlighted: camera.exposureBias != 0)
            barItem(.grain, value: grainText)
            barItem(.border, value: camera.format != .medium645 ? camera.format.ratioText : camera.border.label,
                    highlighted: camera.border != .none || camera.format != .medium645)
            barItem(.fx, value: camera.stock.effect == .none ? "OFF" : camera.stock.effect.label,
                    highlighted: camera.stock.effect != .none)
            // Tap to cycle, no panel.
            if camera.flashAvailable {
                cycleItem(flashSymbol, value: camera.flash.label, highlighted: camera.flash != .off,
                          label: "Flash") { camera.cycleFlash() }
                    .sensoryFeedback(.selection, trigger: camera.flash)
            }
            cycleItem("calendar", value: camera.stampMode.label, highlighted: camera.stampMode != .off,
                      label: "Date stamp") { camera.cycleStamp() }
                .sensoryFeedback(.selection, trigger: camera.stampMode)
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.12)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(white: 0.2), lineWidth: 0.5))
        .sensoryFeedback(.selection, trigger: openPanel)
    }

    /// A bar control that changes on tap (flash, date stamp) instead of opening a panel.
    private func cycleItem(_ symbol: String, value: String, highlighted: Bool, label: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .frame(height: 18)
                Text(value)
                    .font(.mono(9, .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .rotationEffect(.degrees(camera.uiRotation))
            .animation(.snappy(duration: 0.3), value: camera.uiRotation)
            .foregroundStyle(highlighted ? accent : Color(white: 0.8))
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label), \(value)")
    }

    private func barItem(_ panel: SettingPanel, value: String, highlighted: Bool = false) -> some View {
        let open = openPanel == panel
        return Button { toggle(panel) } label: {
            VStack(spacing: 4) {
                Image(systemName: panel.symbol)
                    .font(.system(size: 16, weight: .medium))
                    .frame(height: 18)
                Text(value)
                    .font(.mono(9, .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
            }
            .rotationEffect(.degrees(camera.uiRotation))
            .animation(.snappy(duration: 0.3), value: camera.uiRotation)
            .foregroundStyle(open || highlighted ? accent : Color(white: 0.8))
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(RoundedRectangle(cornerRadius: 9).fill(open ? accent.opacity(0.18) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(panel.title.capitalized), \(value)")
        .accessibilityAddTraits(open ? .isSelected : [])
    }

    private var exposureText: String {
        camera.exposureBias == 0 ? "±0" : String(format: "%+.1f", camera.exposureBias)
    }

    private var grainText: String {
        camera.grainLevel == 0 ? "OFF" : "\(Int((camera.grainLevel * 100).rounded()))%"
    }

    // MARK: Panels

    private func panelView(_ panel: SettingPanel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(panel.title).font(.mono(10, .semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(panelValue(panel)).font(.mono(10, .bold)).foregroundStyle(accent)
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, 4)

            switch panel {
            case .film:
                filmShelfSwitch
                stockPicker
                filmActions(camera.stock)
            case .adjust: adjustPanel
            case .fx: fxPanel
            case .lens: lensPicker
            case .exposure:
                ScrubDial(value: Double(camera.exposureBias), range: -2...2, step: 1.0 / 3,
                          majorEvery: 3, accent: accent,
                          label: { v in abs(v) < 0.01 ? "0" : String(format: "%+.0f", v.rounded()) },
                          spoken: { v in String(format: "%+.1f stops", v) },
                          onChange: { camera.setExposure(Float($0)) }, name: "Exposure")
            case .grain:
                ScrubDial(value: camera.grainLevel, range: 0...2, step: 0.1,
                          majorEvery: 5, accent: accent,
                          label: { v in v < 0.01 ? "OFF" : "\(Int((v * 100).rounded()))" },
                          spoken: { v in v == 0 ? "Off" : "\(Int(v * 100)) percent" },
                          onChange: { camera.setGrainLevel($0) }, name: "Grain")
            case .border: borderPicker
            }
        }
        .padding(Self.panelPadding)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(white: 0.11).opacity(0.94)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(white: 0.25), lineWidth: 0.5))
    }

    private func panelValue(_ panel: SettingPanel) -> String {
        switch panel {
        case .film: return "ISO \(camera.stock.iso)"
        case .adjust: return camera.stock.name + (camera.isFilmEdited ? " · EDITED" : "")
        case .fx:
            let fx = camera.stock.effect
            return fx == .none ? "OFF" : "\(fx.label) · \(Int((camera.stock.effectAmount * 100).rounded()))"
        case .lens:
            let name = camera.lens.map { $0.isNative ? $0.name : "\($0.name) CROP" } ?? ""
            return camera.apertureActive ? "\(name) · \(camera.aperture.label)" : name
        case .exposure: return exposureText + " EV"
        case .grain: return grainText
        case .border:
            let border = camera.border == .none || camera.border == .slide ? camera.border.label : "\(camera.border.label) \(borderWidthText)"
            return "\(camera.format.label) · \(camera.megapixels(for: camera.format)) MP · \(border)"
        }
    }

    /// A format chip: its name, and under it how many megapixels it comes out at on this
    /// iPhone with the current lens (bigger formats keep more, like bigger film).
    private func formatChip(_ format: FrameFormat, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(format.label).font(.mono(12, .bold))
                Text("\(camera.megapixels(for: format)) MP").font(.mono(9, .semibold)).opacity(0.7)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            // Chosen: black on the accent, so it reads on any finish and over a bright scene.
            .background(Capsule().fill(selected ? accent : Color(white: 0.17)))
            .foregroundStyle(selected ? .black : .white)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func chip(_ text: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.mono(12, .bold))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(selected ? accent : Color(white: 0.17)))
                .foregroundStyle(selected ? .black : .white)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Viewfinder

    private var viewfinder: some View {
        GeometryReader { geo in
            ZStack {
                ViewfinderView(renderer: camera.renderer)

                if let focusPoint {
                    RoundedRectangle(cornerRadius: 2)
                        .stroke(accent, lineWidth: 1.5)
                        .frame(width: 64, height: 64)
                        .position(focusPoint)
                        .transition(.opacity)
                }

                // Shutter blackout.
                Color.black.opacity(camera.shutterBlink ? 1 : 0)

                statusOverlay

                // One tap turns the frame between landscape and portrait (35MM, 4×5, 16:9, XPAN).
                if camera.format.hasOrientation, openPanel == nil {
                    Button {
                        camera.selectOrientation(camera.orientation == .landscape ? .portrait : .landscape)
                    } label: {
                        Image(systemName: camera.orientation == .landscape ? "rectangle.landscape.rotate" : "rectangle.portrait.rotate")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(Color.black.opacity(0.55)))
                            .foregroundStyle(.white)
                            .rotationEffect(.degrees(camera.uiRotation))
                            .animation(.snappy(duration: 0.3), value: camera.uiRotation)
                    }
                    .buttonStyle(.plain)
                    .sensoryFeedback(.selection, trigger: camera.orientation)
                    .accessibilityLabel(camera.orientation == .landscape ? "Landscape frame. Turn to portrait" : "Portrait frame. Turn to landscape")
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(10)
                }

                // FX open: drag on the picture to move the effect's centre.
                if openPanel == .fx, camera.stock.effect.usesCenter {
                    Circle()
                        .stroke(accent, lineWidth: 1.5)
                        .background(Circle().fill(accent.opacity(0.15)))
                        .frame(width: 30, height: 30)
                        .overlay(Circle().fill(accent).frame(width: 4, height: 4))
                        .position(x: camera.stock.effectX * geo.size.width,
                                  y: camera.stock.effectY * geo.size.height)
                        .allowsHitTesting(false)
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { drag in
                                    let x = min(max(drag.location.x / geo.size.width, 0.03), 0.97)
                                    let y = min(max(drag.location.y / geo.size.height, 0.03), 0.97)
                                    camera.adjustFilm { $0.effectX = x; $0.effectY = y }
                                }
                        )
                }

                if let diagnostics = camera.diagnostics {
                    Text(diagnostics)
                        .font(.mono(10))
                        .padding(6)
                        .background(Color.black.opacity(0.7))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { location in
                // With a panel open, a tap on the picture just closes it.
                if openPanel != nil {
                    withAnimation(.snappy(duration: 0.25)) { openPanel = nil }
                    return
                }
                camera.focus(at: CGPoint(x: location.x / geo.size.width, y: location.y / geo.size.height))
                withAnimation(.easeOut(duration: 0.15)) { focusPoint = location }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    withAnimation { if focusPoint == location { focusPoint = nil } }
                }
            }
        }
        .aspectRatio(3 / 4, contentMode: .fit)
        .clipped()
    }

    @ViewBuilder
    private var statusOverlay: some View {
        switch camera.status {
        case .running:
            EmptyView()
        case .starting:
            Text("LOADING FILM…").font(.mono(13)).foregroundStyle(.secondary)
        case .unauthorized:
            VStack(spacing: 12) {
                Text("Film Exposures needs camera access to take photos.")
                    .font(.system(size: 15)).multilineTextAlignment(.center)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(accent)
                .frame(minHeight: 44)
            }
            .padding()
        case .failed(let reason):
            Text(reason).font(.mono(12)).multilineTextAlignment(.center).padding()
        }
    }

    // MARK: Panel contents

    /// Lenses this phone can do well (the bar hides the lens item if there's just one),
    /// and the aperture for the back cameras.
    private var lensPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            lensRow
            if !camera.isFrontCamera { aperturePicker }
        }
    }

    /// The APERTURE dial: whole stops from wide open to f/16 (everything sharp). Dimmed on
    /// lenses that can't measure depth.
    private var aperturePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Aperture.stops, id: \.self) { stop in
                        let option = Aperture(fNumber: stop)
                        chip(option.label, selected: camera.aperture == option) { camera.selectAperture(option) }
                            .accessibilityLabel(option.isOpen ? "Aperture \(option.label)" : "Aperture \(option.label), everything sharp")
                    }
                }
                .padding(.horizontal, Self.scrollInset)
            }
            .edgeFade(Self.scrollInset)
            .padding(.horizontal, -Self.panelPadding)
            .disabled(!camera.apertureAvailable)
            .opacity(camera.apertureAvailable ? 1 : 0.35)
            if camera.apertureActive { bladesPicker }
            Text(apertureNote)
                .font(.mono(9))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .sensoryFeedback(.selection, trigger: camera.aperture)
        .sensoryFeedback(.selection, trigger: camera.blades)
    }

    /// Aperture blades: the shape out-of-focus lights take. Round, or a polygon.
    private var bladesPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Text("BLADES").font(.mono(9, .semibold)).foregroundStyle(.secondary)
                ForEach(Aperture.bladeCounts, id: \.self) { count in
                    chip(count == 0 ? "ROUND" : "\(count)", selected: camera.blades == count) { camera.selectBlades(count) }
                        .accessibilityLabel(count == 0 ? "Round aperture" : "\(count) aperture blades")
                }
            }
            .padding(.horizontal, Self.scrollInset)
        }
        .edgeFade(Self.scrollInset)
        .padding(.horizontal, -Self.panelPadding)
    }

    private var apertureNote: String {
        if !camera.apertureAvailable { return "APERTURE NEEDS A LENS THAT SEES DEPTH. TRY THE MAIN LENS." }
        if camera.aperture.isOpen { return "BLURS WHAT'S AWAY FROM THE FOCUS POINT. TAP TO FOCUS. PHOTOS ARE 12 MP." }
        return "F/16: EVERYTHING SHARP. OPEN UP TO BLUR THE BACKGROUND."
    }

    private var lensRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("BACK", selected: !camera.isFrontCamera) { if camera.isFrontCamera { camera.flipCamera() } }
                    .accessibilityLabel("Back camera")
                chip("FRONT", selected: camera.isFrontCamera) { if !camera.isFrontCamera { camera.flipCamera() } }
                    .accessibilityLabel("Front camera")
                Rectangle().fill(Color(white: 0.25)).frame(width: 1, height: 20)
                ForEach(camera.lenses) { option in
                    chip(option.name, selected: option == camera.lens) { camera.selectLens(option) }
                }
            }
            .padding(.horizontal, Self.scrollInset)
        }
        .edgeFade(Self.scrollInset)
        .padding(.horizontal, -Self.panelPadding)
        .sensoryFeedback(.selection, trigger: camera.lens)
        .sensoryFeedback(.selection, trigger: camera.isFrontCamera)
    }

    private var borderWidthText: String { "\(Int((camera.borderWidth * 100).rounded()))%" }

    /// The frame: its format (35mm, 6×6, XPAN… a crop of the sensor), then the border
    /// style and, for WHITE and BLACK, its width.
    private var borderPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("FORMAT").font(.mono(9, .semibold)).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(FrameFormat.allCases, id: \.self) { format in
                        formatChip(format, selected: format == camera.format) { camera.selectFormat(format) }
                            .accessibilityLabel("\(format.label), \(format.ratioText), \(camera.megapixels(for: format)) megapixels")
                    }
                }
                .padding(.horizontal, Self.scrollInset)
            }
            .edgeFade(Self.scrollInset)
            .padding(.horizontal, -Self.panelPadding)
            .sensoryFeedback(.selection, trigger: camera.format)

            if camera.format.hasOrientation {
                HStack(spacing: 8) {
                    ForEach(FrameOrientation.allCases, id: \.self) { way in
                        chip(way.label, selected: way == camera.orientation) { camera.selectOrientation(way) }
                    }
                    Spacer(minLength: 0)
                }
                .sensoryFeedback(.selection, trigger: camera.orientation)
            }

            Text("BORDER").font(.mono(9, .semibold)).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(BorderStyle.allCases, id: \.self) { style in
                    chip(style.label, selected: style == camera.border) { camera.selectBorder(style) }
                }
                Spacer(minLength: 0)
            }
            .sensoryFeedback(.selection, trigger: camera.border)

            if camera.border == .white || camera.border == .black {
                ScrubDial(value: camera.borderWidth * 100,
                          range: PrintBorder.widthRange.lowerBound * 100...PrintBorder.widthRange.upperBound * 100,
                          step: 1, majorEvery: 2, accent: accent,
                          label: { v in "\(Int(v.rounded()))" },
                          spoken: { v in "Border width \(Int(v.rounded())) percent" },
                          onChange: { camera.setBorderWidth($0 / 100) }, name: "Border width")
                    .transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.2), value: camera.border == .white || camera.border == .black)
    }

    /// B&W | COLOR: which films the picker below shows (your own films sit with their kind).
    private var filmShelfSwitch: some View {
        HStack(spacing: 6) {
            ForEach([false, true], id: \.self) { color in
                let on = colorShelf == color
                Button {
                    // Shows that shelf and loads the film of that kind used last.
                    withAnimation(.snappy(duration: 0.2)) {
                        colorShelf = color
                        camera.loadFilm(color: color)
                    }
                } label: {
                    Text(color ? "COLOR" : "B&W")
                        .font(.mono(10, .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(on ? accent : Color(white: 0.15)))
                        .foregroundStyle(on ? .black : .white)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .sensoryFeedback(.selection, trigger: colorShelf)
        .onAppear { colorShelf = camera.stock.color }
        // Loading a film (or a roll that brings its film back) shows that film's shelf.
        .onChange(of: camera.stock.id) { _, _ in colorShelf = camera.stock.color }
    }

    private var shelfFilms: [FilmStock] { camera.library.all.filter { $0.color == colorShelf } }

    private var stockPicker: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(shelfFilms) { stock in
                        canister(stock)
                            .id(stock.id)
                            .onTapGesture {
                                withAnimation(.snappy) {
                                    camera.selectFilm(id: stock.id)
                                    proxy.scrollTo(stock.id, anchor: .center)
                                }
                            }
                    }
                }
                .padding(.horizontal, Self.scrollInset)
            }
            .edgeFade(Self.scrollInset)
            .onAppear { proxy.scrollTo(camera.stock.id, anchor: .center) }
            .onChange(of: colorShelf) { _, _ in
                // The loaded film if it's on this shelf, else the start of the shelf.
                if let first = shelfFilms.first {
                    proxy.scrollTo(shelfFilms.contains { $0.id == camera.stock.id } ? camera.stock.id : first.id, anchor: .center)
                }
            }
        }
        .padding(.horizontal, -Self.panelPadding)
        .sensoryFeedback(.selection, trigger: camera.stock.id)
        .onChange(of: camera.stock.id) { _, _ in confirmingDelete = false }
    }

    private func canister(_ stock: FilmStock) -> some View {
        let selected = stock.id == camera.stock.id
        let edited = camera.library.isEdited(id: stock.id)
        // Styled like the film's share card: its tone strip over the name, on a dark card.
        return VStack(alignment: .leading, spacing: 8) {
            ToneStrip(film: stock)
                .frame(height: 12)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if stock.isCustom {
                        Image(systemName: "person.crop.square").font(.system(size: 10, weight: .semibold))
                    }
                    Text(stock.name)
                        .font(.system(size: 15, weight: .bold))
                        .tracking(-0.2)
                        .lineLimit(1)
                    if edited {
                        Circle().fill(accent).frame(width: 5, height: 5)
                            .accessibilityLabel("Edited")
                    }
                }
                .foregroundStyle(selected ? accent : Color(white: 0.949))
                Text(stock.blurb)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(white: 0.55))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 11)
        .padding(.top, 10)
        .padding(.bottom, 9)
        .frame(width: 168, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(red: 0.055, green: 0.055, blue: 0.059))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(selected ? accent : Color(white: 0.22), lineWidth: selected ? 1.5 : 0.5)
        )
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// The selected film's actions, under the film strip: share it straight to the share
    /// sheet, and rename / reset / delete where that applies.
    private func filmActions(_ film: FilmStock) -> some View {
        let edited = camera.library.isEdited(id: film.id)
        return HStack(spacing: 6) {
            Button { shareFilm(film) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 10, weight: .bold))
                    Text(preparingShare ? "PREPARING…" : "SHARE")
                }
                .font(.mono(10, .bold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(accent.opacity(0.18)))
                .overlay(Capsule().stroke(accent, lineWidth: 1))
                .foregroundStyle(accent)
            }
            .buttonStyle(.plain)
            .disabled(preparingShare)
            .accessibilityLabel("Share \(film.name)")

            if film.isCustom {
                smallChip("RENAME", selected: false) {
                    filmName = film.name
                    naming = .rename(film.id)
                }
            }
            if edited {
                smallChip("RESET", selected: false) { camera.resetFilm() }
            }
            Spacer(minLength: 0)
            if film.isCustom {
                Button {
                    if confirmingDelete {
                        camera.deleteFilm(id: film.id)
                        confirmingDelete = false
                    } else {
                        withAnimation(.snappy(duration: 0.15)) { confirmingDelete = true }
                    }
                } label: {
                    Text(confirmingDelete ? "TAP TO DELETE" : "DELETE")
                        .font(.mono(10, .bold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.red.opacity(confirmingDelete ? 0.28 : 0.12)))
                        .overlay(Capsule().stroke(Color.red.opacity(confirmingDelete ? 0.9 : 0), lineWidth: 1))
                        .foregroundStyle(Color(red: 1, green: 0.45, blue: 0.4))
                }
                .buttonStyle(.plain)
                .sensoryFeedback(.warning, trigger: confirmingDelete) { _, new in new }
            }
        }
        .padding(.horizontal, 4)
    }

    /// The film's card (LIGHT / DARK / SLIDE, as for profiles and rolls), then the share
    /// sheet with the card and its link.
    private func shareFilm(_ film: FilmStock) {
        preparingShare = true
        Task {
            let card = await Task.detached(priority: .userInitiated) { FilmShare.card(for: film) }.value
            preparingShare = false
            if let card { filmShare = ShareItems(items: [ShareCaption.text(.film, link: card.link)], card: card) } else {
                camera.message = "This film couldn't be packed into a link."
            }
        }
    }

    /// Name a film (save as new / rename): a card in the panels' style above the
    /// keyboard, instead of the system alert.
    private func nameCard(_ mode: FilmNaming) -> some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture { naming = nil }

            VStack(alignment: .leading, spacing: 12) {
                Text(mode.title).font(.mono(10, .semibold)).foregroundStyle(.secondary)

                TextField("", text: $filmName, prompt: Text("FILM NAME").foregroundColor(Color(white: 0.35)))
                    .font(.mono(20, .bold))
                    .foregroundStyle(accent)
                    .tint(accent)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($nameFieldFocused)
                    .onSubmit { commitName(mode) }
                    .onChange(of: filmName) { _, new in
                        let capped = String(new.uppercased().prefix(FilmLibrary.maxNameLength))
                        if capped != new { filmName = capped }
                    }
                    .padding(.vertical, 8)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(accent.opacity(0.6)).frame(height: 1)
                    }

                if !mode.message.isEmpty {
                    Text(mode.message).font(.mono(10)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    smallChip("CANCEL", selected: false) { naming = nil }
                    Spacer()
                    smallChip(mode.action, selected: true) { commitName(mode) }
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color(white: 0.11)))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color(white: 0.25), lineWidth: 0.5))
            .padding(.horizontal, 20)
            .padding(.top, 110)
            .onAppear { nameFieldFocused = true }
        }
    }

    /// Someone shared a film with you: add it to your films?
    private func importCard(_ film: FilmStock) -> some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture { incomingFilm = nil }

            VStack(alignment: .leading, spacing: 12) {
                Text("FILM SHARED WITH YOU").font(.mono(10, .semibold)).foregroundStyle(.secondary)
                Text(film.name).font(.mono(20, .bold)).foregroundStyle(accent)
                Text(filmSummary(film)).font(.mono(10)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    smallChip("NOT NOW", selected: false) { incomingFilm = nil }
                    Spacer()
                    smallChip("ADD TO MY FILMS", selected: true) {
                        camera.addSharedFilm(film)
                        incomingFilm = nil
                        camera.message = "\(film.name) added to your films."
                    }
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color(white: 0.11)))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color(white: 0.25), lineWidth: 0.5))
            .padding(.horizontal, 20)
            .padding(.top, 110)
        }
    }

    private func filmSummary(_ film: FilmStock) -> String {
        var parts = ["FILTER " + (film.colorFilter?.label ?? "CUSTOM"),
                     "CONTRAST \(Int((film.contrast * 100).rounded()))"]
        if film.tone != .neutral, film.toneAmount > 0 { parts.append("TONE " + film.tone.label) }
        if film.effect != .none { parts.append("FX " + film.effect.label) }
        return parts.joined(separator: " · ")
    }

    private func commitName(_ mode: FilmNaming) {
        switch mode {
        case .saveNew: camera.saveFilm(named: filmName)
        case .rename(let id): camera.renameFilm(id: id, to: filmName)
        }
        nameFieldFocused = false
        naming = nil
    }

    // MARK: FX panel: lens and print effects

    private var fxPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            chipRow(LensEffect.allCases, label: \.label, selected: camera.stock.effect) { effect in
                camera.adjustFilm { $0.effect = effect }
            }
            .sensoryFeedback(.selection, trigger: camera.stock.effect)

            if camera.stock.effect != .none {
                ScrubDial(value: Double(camera.stock.effectAmount), range: 0...1, step: 0.05,
                          majorEvery: 4, accent: accent,
                          label: { "\(Int(($0 * 100).rounded()))" },
                          spoken: { "Effect strength \(Int(($0 * 100).rounded())) percent" },
                          onChange: { v in camera.adjustFilm { $0.effectAmount = CGFloat(v) } }, name: "Effect strength")

                if camera.stock.effect.usesCenter {
                    HStack(spacing: 6) {
                        Text("DRAG THE PICTURE TO MOVE IT")
                            .font(.mono(9)).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.7)
                        Spacer(minLength: 4)
                        smallChip("CENTER", selected: false) {
                            camera.adjustFilm { $0.effectX = 0.5; $0.effectY = 0.5 }
                        }
                        smallChip("TILT", selected: camera.tiltSteering) {
                            camera.tiltSteering.toggle()
                        }
                    }
                }
            }
        }
        .animation(.snappy(duration: 0.2), value: camera.stock.effect == .none)
    }

    // MARK: Adjust panel: per-film contrast, curve, tone, lens character

    private var adjustPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            adjustTabs
                .sensoryFeedback(.selection, trigger: adjusting)

            adjustControl(adjusting)
                .id(adjusting)
                .frame(minHeight: 42)

            HStack(spacing: 8) {
                Text(adjustValueText(adjusting))
                    .font(.mono(10, .bold)).foregroundStyle(accent)
                    .contentTransition(.numericText())
                Spacer(minLength: 0)
                if camera.isFilmEdited {
                    smallChip("RESET", selected: false) { camera.resetFilm() }
                }
                if camera.stock.isCustom {
                    Menu {
                        Button("Update \u{201C}\(camera.stock.name)\u{201D}") { camera.updateSavedFilm() }
                            .disabled(!camera.isFilmEdited)
                        Button("Save as new film\u{2026}") { beginSaving() }
                    } label: { chipLabel("SAVE", selected: true) }
                } else {
                    smallChip("SAVE AS MY FILM", selected: true) { beginSaving() }
                }
            }
        }
    }

    /// Which setting the dial edits: text tabs with an accent underline, so they read as
    /// navigation and not as another row of values.
    private var adjustTabs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 18) {
                    ForEach(AdjustParam.cases(for: camera.stock)) { param in
                        let on = param == adjusting
                        Button {
                            withAnimation(.snappy(duration: 0.2)) { adjusting = param }
                        } label: {
                            Text(param.title)
                                .font(.mono(10, .bold))
                                .foregroundStyle(on ? accent : Color(white: 0.55))
                                .padding(.vertical, 6)
                                .overlay(alignment: .bottom) {
                                    Rectangle().fill(on ? accent : .clear).frame(height: 2)
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(param.title.capitalized)
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .id(param)
                    }
                }
                .padding(.horizontal, Self.scrollInset)
            }
            .edgeFade(Self.scrollInset)
            .onAppear {
                if !AdjustParam.cases(for: camera.stock).contains(adjusting) { adjusting = .contrast }
                proxy.scrollTo(adjusting, anchor: .center)
            }
            .onChange(of: camera.stock.color) { _, color in
                // Colour and black & white films have different settings; colour starts on STRENGTH.
                if !AdjustParam.cases(for: camera.stock).contains(adjusting) { adjusting = color ? .strength : .contrast }
            }
            .onChange(of: adjusting) { _, param in
                withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo(param, anchor: .center) }
            }
        }
        .padding(.horizontal, -Self.panelPadding)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color(white: 0.22)).frame(height: 0.5).padding(.horizontal, -Self.panelPadding)
        }
    }

    /// Panel content padding, and how far scrolling rows run into it before fading out.
    static let panelPadding: CGFloat = 10
    static let scrollInset: CGFloat = 14

    private func beginSaving() {
        filmName = camera.stock.isCustom ? camera.stock.name : "MY " + camera.stock.shortName
        naming = .saveNew
    }

    @ViewBuilder
    private func adjustControl(_ param: AdjustParam) -> some View {
        switch param {
        case .filter:
            chipRow(ColorFilter.allCases, label: \.label,
                    selected: camera.stock.colorFilter) { filter in
                camera.adjustFilm { $0.apply(filter) }
            }
        case .tone:
            chipRow(Toning.allCases, label: \.label, selected: camera.stock.tone) { tone in
                camera.adjustFilm {
                    $0.tone = tone
                    if tone != .neutral && $0.toneAmount < 0.05 { $0.toneAmount = 1 }
                }
            }
        default:
            if let path = param.keyPath {
                ScrubDial(value: Double(camera.stock[keyPath: path]),
                          range: param.range, step: param.step, majorEvery: param.majorEvery,
                          accent: accent,
                          label: { param.format($0) },
                          spoken: { "\(param.title.capitalized) \(param.format($0))" },
                          onChange: { v in camera.adjustFilm { $0[keyPath: path] = CGFloat(v) } },
                          name: param.title.capitalized)
            }
        }
    }

    private func adjustValueText(_ param: AdjustParam) -> String {
        switch param {
        case .filter: return "FILTER " + (camera.stock.colorFilter?.label ?? "CUSTOM")
        case .tone: return "TONE " + camera.stock.tone.label
        default:
            guard let path = param.keyPath else { return "" }
            return param.title + " " + param.format(Double(camera.stock[keyPath: path]))
        }
    }

    private func chipRow<T: Identifiable & Equatable>(_ items: [T], label: KeyPath<T, String>, selected: T?,
                                                    action: @escaping (T) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items) { item in
                    smallChip(item[keyPath: label], selected: item == selected) { action(item) }
                }
            }
            .padding(.horizontal, Self.scrollInset)
            .padding(.vertical, 4)
        }
        .edgeFade(Self.scrollInset)
        .padding(.horizontal, -Self.panelPadding)
    }

    private func smallChip(_ text: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { chipLabel(text, selected: selected) }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func chipLabel(_ text: String, selected: Bool) -> some View {
        Text(text)
            .font(.mono(10, .bold))
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Capsule().fill(selected ? accent : Color(white: 0.17)))
            .foregroundStyle(selected ? .black : .white)
    }

    // MARK: Shutter row

    private var controls: some View {
        HStack {
            Button {
                rollsFromCounter = false
                showingPrint = true
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.15))
                    if let print = camera.lastPrint {
                        Image(uiImage: print).resizable().scaledToFill()
                    } else if camera.developing == 0 {
                        // Nothing developed yet (an empty roll, or frames waiting to develop):
                        // still a way into your rolls and the DEVELOP setting.
                        Image(systemName: "photo.stack").font(.system(size: 20)).foregroundStyle(Color(white: 0.5))
                    }
                    if camera.developing > 0 {
                        ProgressView().tint(accent)
                    }
                }
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .rotationEffect(.degrees(camera.uiRotation))
                .animation(.snappy(duration: 0.3), value: camera.uiRotation)
            }
            // Always opens: with ROLL END or NEXT MORNING nothing shows here until the roll
            // develops, and the roll viewer is where DEVELOP is changed.
            .accessibilityLabel("Your rolls")

            Spacer()

            if camera.rollFinished {
                Button { withAnimation { camera.rewindRoll() } } label: {
                    Text("REWIND")
                        .font(.mono(15, .bold))
                        .foregroundStyle(.black)
                        .frame(width: 84, height: 84)
                        .background(Circle().fill(accent))
                }
                .accessibilityLabel("Rewind and finish the roll")
                .onAppear {
                    AccessibilityNotification.Announcement("Roll finished. Rewind to finish it and load a new roll.").post()
                }
            } else {
                Button { camera.shoot() } label: { EmptyView() }
                    .buttonStyle(ShutterButtonStyle(finish: finish))
                    .disabled(camera.status != .running)
                    // Long-press the shutter to change its finish (and the app's accent).
                    .contextMenu {
                        // Inline picker: iOS draws the checkmark on the current finish;
                        // each row shows a swatch of that finish's shutter face.
                        Picker("Shutter finish", selection: $finishRaw) {
                            ForEach(ShutterFinish.allCases) { option in
                                Label {
                                    Text(option.name)
                                } icon: {
                                    Image(uiImage: option.swatch)
                                }
                                .tag(option.rawValue)
                            }
                        }
                        .pickerStyle(.inline)
                    }
                    .sensoryFeedback(.selection, trigger: finishRaw)
                    // The app icon follows the shutter (iOS says so in a small alert).
                    .onChange(of: finishRaw) { _, _ in finish.applyAppIcon() }
                    .accessibilityLabel("Shutter")
                    .accessibilityHint("Long press to change the shutter finish")
            }

            Spacer()

            // Your profile: headshot, people, sharing. (Front/back camera is in the LENS panel.)
            Button { showingProfile = true } label: {
                ProfileAvatar(photo: profile.photo, size: 56)
                    .overlay(Circle().stroke(profile.photo == nil ? Color(white: 0.3) : accent.opacity(0.7), lineWidth: 1.5))
                    .rotationEffect(.degrees(camera.uiRotation))
                    .animation(.snappy(duration: 0.3), value: camera.uiRotation)
                    .frame(width: 56, height: 56)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(profile.name.isEmpty ? "Your profile" : "Your profile, \(profile.name)")
        }
        .padding(.horizontal, 8)
    }

    private func toast(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text)
                .font(.system(size: 14, weight: .medium))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16).padding(.vertical, 11)
                .background(RoundedRectangle(cornerRadius: 18).fill(Color(white: 0.2)))
                .padding(.horizontal, 24)
                .rotationEffect(.degrees(camera.uiRotation))
                .padding(.bottom, 140)
        }
        .transition(.opacity)
        .task(id: text) {
            AccessibilityNotification.Announcement(text).post()
            try? await Task.sleep(for: .seconds(3))
            withAnimation { if camera.message == text { camera.message = nil } }
        }
    }
}

private extension FilmStock {
    /// One word for the icon bar.
    var shortName: String {
        String(name.split(separator: " ").first ?? "")
    }
}

private extension View {
    /// Fade both ends of a horizontal scroller, so a clipped item reads as "more this
    /// way" rather than as a mistake.
    func edgeFade(_ width: CGFloat) -> some View {
        mask(
            HStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: width)
                Rectangle().fill(Color.black)
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: width)
            }
        )
    }
}

/// The film settings the ADJUST panel edits, with each one's dial scale.
private enum AdjustParam: String, CaseIterable, Identifiable {
    case filter, contrast, key, fade, whites, tone, toneAmount, glow, grainSize, vignette, softness, fog
    // Colour films.
    case strength, saturation, warmth, tint, shadowHue, shadowAmount, highlightHue, highlightAmount, aqua, unify, unifyHue
    case redShadows, redHighlights, greenShadows, greenHighlights, blueShadows, blueHighlights, halation

    /// The settings a film has, in panel order: black & white films have a filter and
    /// toning; colour films have white balance, a grade and halation.
    static func cases(for stock: FilmStock) -> [AdjustParam] {
        if stock.color {
            return [.strength, .contrast, .key, .fade, .whites,
                    .saturation, .warmth, .tint,
                    .unify, .unifyHue,
                    .shadowHue, .shadowAmount, .highlightHue, .highlightAmount, .aqua,
                    .redShadows, .redHighlights, .greenShadows, .greenHighlights, .blueShadows, .blueHighlights,
                    .glow, .halation, .grainSize, .vignette, .softness, .fog]
        }
        return [.filter, .contrast, .key, .fade, .whites, .tone, .toneAmount,
                .glow, .grainSize, .vignette, .softness, .fog]
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .filter: return "FILTER"
        case .contrast: return "CONTRAST"
        case .key: return "KEY"
        case .fade: return "FADE"
        case .whites: return "WHITES"
        case .tone: return "TONE"
        case .toneAmount: return "TONE %"
        case .glow: return "GLOW"
        case .grainSize: return "GRAIN SIZE"
        case .vignette: return "VIGNETTE"
        case .softness: return "SOFTNESS"
        case .fog: return "FOG"
        case .strength: return "STRENGTH"
        case .saturation: return "SATURATION"
        case .warmth: return "WARMTH"
        case .tint: return "TINT"
        case .shadowHue: return "SHADOW COLOR"
        case .shadowAmount: return "SHADOW %"
        case .highlightHue: return "LIGHT COLOR"
        case .highlightAmount: return "LIGHT %"
        case .aqua: return "BLUES"
        case .unify: return "UNIFY"
        case .unifyHue: return "UNIFY COLOR"
        case .redShadows: return "RED LOW"
        case .redHighlights: return "RED HIGH"
        case .greenShadows: return "GREEN LOW"
        case .greenHighlights: return "GREEN HIGH"
        case .blueShadows: return "BLUE LOW"
        case .blueHighlights: return "BLUE HIGH"
        case .halation: return "HALATION"
        }
    }

    var keyPath: WritableKeyPath<FilmStock, CGFloat>? {
        switch self {
        case .filter, .tone: return nil
        case .contrast: return \.contrast
        case .key: return \.key
        case .fade: return \.blackLift
        case .whites: return \.whitePoint
        case .toneAmount: return \.toneAmount
        case .glow: return \.bloom
        case .grainSize: return \.grainSize
        case .vignette: return \.vignette
        case .softness: return \.edgeSoftness
        case .fog: return \.fog
        case .strength: return \.strength
        case .saturation: return \.saturation
        case .warmth: return \.warmth
        case .tint: return \.tint
        case .shadowHue: return \.shadowHue
        case .shadowAmount: return \.shadowAmount
        case .highlightHue: return \.highlightHue
        case .highlightAmount: return \.highlightAmount
        case .aqua: return \.aqua
        case .unify: return \.unify
        case .unifyHue: return \.unifyHue
        case .redShadows: return \.redShadows
        case .redHighlights: return \.redHighlights
        case .greenShadows: return \.greenShadows
        case .greenHighlights: return \.greenHighlights
        case .blueShadows: return \.blueShadows
        case .blueHighlights: return \.blueHighlights
        case .halation: return \.halation
        }
    }

    var range: ClosedRange<Double> {
        switch self {
        case .key: return -1...1
        case .fade: return 0...0.25
        case .whites: return 0.75...1
        case .grainSize: return 0.6...3.0
        case .vignette: return 0...1.2
        case .saturation: return 0...1.6
        case .warmth, .tint, .aqua, .redShadows, .redHighlights, .greenShadows, .greenHighlights,
             .blueShadows, .blueHighlights: return -1...1
        default: return 0...1
        }
    }

    /// Bipolar settings (cool…warm, lower…lift) read with a sign; hues in degrees.
    private var isSigned: Bool { range.lowerBound < 0 && self != .key }
    private var isHue: Bool { self == .shadowHue || self == .highlightHue || self == .unifyHue }

    var step: Double {
        switch self {
        case .key: return 0.1
        case .fade, .whites: return 0.01
        case .grainSize: return 0.1
        case .shadowHue, .highlightHue, .unifyHue: return 1.0 / 72   // 5°
        default: return 0.05
        }
    }

    var majorEvery: Int {
        switch self {
        case .key, .fade, .whites: return 5
        case .shadowHue, .highlightHue, .unifyHue: return 6               // every 30°
        default: return 4
        }
    }

    /// How a value reads on the dial and in the panel.
    func format(_ v: Double) -> String {
        switch self {
        case .key:
            let n = Int((v * 10).rounded())
            return n == 0 ? "0" : String(format: "%+d", n)
        case .grainSize: return String(format: "%.1f", v)
        default:
            if isHue { return "\(Int((v * 360).rounded()) % 360)°" }
            let n = Int((v * 100).rounded())
            if isSigned { return n == 0 ? "0" : String(format: "%+d", n) }
            return "\(n)"
        }
    }
}

/// Naming a film in the name card: saving a new one or renaming one of the user's own.
private enum FilmNaming: Equatable {
    case saveNew
    case rename(String)

    var title: String {
        switch self {
        case .saveNew: return "NAME YOUR FILM"
        case .rename: return "RENAME FILM"
        }
    }

    var action: String {
        switch self {
        case .saveNew: return "SAVE"
        case .rename: return "RENAME"
        }
    }

    var message: String {
        switch self {
        case .saveNew: return "Keeps every setting, so you can load it again from the film picker."
        case .rename: return ""
        }
    }
}

/// A ruler you drag under a fixed needle, like the scale on a lens barrel.
/// Clicks to `step`; major ticks every `majorEvery` steps carry a label.
private struct ScrubDial: View {
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let majorEvery: Int
    let accent: Color
    let label: (Double) -> String
    let spoken: (Double) -> String
    let onChange: (Double) -> Void
    /// What VoiceOver calls the dial ("Exposure", "Grain"…).
    var name: String = "Adjust"

    @State private var dragStart: Double?
    /// Points of travel per click.
    private let spacing: CGFloat = 14

    private var steps: Int { Int(((range.upperBound - range.lowerBound) / step).rounded()) }

    private func snapped(_ raw: Double) -> Double {
        let clicks = ((raw - range.lowerBound) / step).rounded()
        return min(max(range.lowerBound + clicks * step, range.lowerBound), range.upperBound)
    }

    var body: some View {
        Canvas { ctx, size in
            let mid = size.width / 2
            for i in 0...steps {
                let v = range.lowerBound + Double(i) * step
                let x = mid + CGFloat((v - value) / step) * spacing
                guard x > -20, x < size.width + 20 else { continue }
                let major = i % majorEvery == 0
                // Ticks fade towards the ends, as if the scale wraps round a barrel.
                let fade = 1 - min(abs(x - mid) / mid, 1) * 0.8
                var tick = Path()
                tick.move(to: CGPoint(x: x, y: 6))
                tick.addLine(to: CGPoint(x: x, y: major ? 22 : 14))
                ctx.stroke(tick, with: .color(.white.opacity((major ? 0.8 : 0.4) * fade)),
                           lineWidth: major ? 1.5 : 1)
                if major {
                    ctx.draw(Text(label(v)).font(.mono(9)).foregroundColor(.white.opacity(0.75 * fade)),
                             at: CGPoint(x: x, y: 34))
                }
            }
            // Fixed index needle.
            var needle = Path()
            needle.move(to: CGPoint(x: mid, y: 0))
            needle.addLine(to: CGPoint(x: mid, y: 26))
            ctx.stroke(needle, with: .color(accent), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
        .frame(height: 42)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    let start = dragStart ?? value
                    if dragStart == nil { dragStart = start }
                    // Dragging right pulls lower values under the needle.
                    let next = snapped(start - Double(drag.translation.width / spacing) * step)
                    if abs(next - value) > step / 2 { onChange(next) }
                }
                .onEnded { _ in dragStart = nil }
        )
        .sensoryFeedback(.selection, trigger: value)
        .accessibilityElement()
        .accessibilityLabel(name)
        .accessibilityValue(spoken(value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onChange(snapped(value + step))
            case .decrement: onChange(snapped(value - step))
            @unknown default: break
            }
        }
    }
}

/// Shutter release sunk into the body, in the chosen anodised finish (copper by default).
/// Lit from above like the rest of the app,
/// so the hole is dark under its top lip and light on its bottom lip, and the lip's
/// shadow falls across the top of the button. Anodised, not glossy: matte flat face,
/// fine grain, a small bevel, faint lathe rings in the bore.
private struct ShutterButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let finish: ShutterFinish

    /// Fixed speckle pattern for the anodised face (same every launch, so it never shimmers).
    private static let grain: [(x: CGFloat, y: CGFloat, r: CGFloat, light: Bool, alpha: Double)] = {
        var seed: UInt64 = 0x5EED
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        return (0..<700).map { _ in
            (CGFloat(next()), CGFloat(next()), CGFloat(0.25 + next() * 0.35), next() < 0.5, 0.05 + next() * 0.08)
        }
    }()

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        return ZStack {
            bore.frame(width: 67, height: 67)

            button(pressed: pressed)
                .frame(width: 60, height: 60)
                .brightness(pressed ? -0.05 : 0)
                .scaleEffect(pressed ? 0.97 : 1)
        }
        .saturation(isEnabled ? 1 : 0.2)
        .opacity(isEnabled ? 1 : 0.6)
        .contentShape(Circle())
        .animation(.easeOut(duration: 0.08), value: pressed)
    }

    /// The hole cut into the body: concave, so darker at the top and lighter at the bottom.
    private var bore: some View {
        Circle()
            .fill(LinearGradient(colors: [Color(white: 0.03), Color(white: 0.09)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(
                Canvas { ctx, size in
                    let centre = CGPoint(x: size.width / 2, y: size.height / 2)
                    var radius: CGFloat = 30.5
                    var i = 0
                    while radius < size.width / 2 - 1 {
                        let ring = Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius,
                                                          width: radius * 2, height: radius * 2))
                        ctx.stroke(ring, with: .color(.white.opacity(i % 3 == 0 ? 0.03 : 0.015)), lineWidth: 0.5)
                        radius += 0.9
                        i += 1
                    }
                }
            )
            // Shadow thrown into the hole by the upper lip.
            .overlay(
                Circle()
                    .stroke(Color.black.opacity(0.85), lineWidth: 3)
                    .blur(radius: 1.5)
                    .offset(y: 1.5)
                    .clipShape(Circle())
            )
            // Only the lower lip faces the light.
            .overlay(
                Circle().strokeBorder(
                    LinearGradient(colors: [.clear, .clear, Color.white.opacity(0.18)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.6)
            )
    }

    /// Flat matte anodised face with fine grain, a small bevel, and the lip's shadow across
    /// its top (deeper while pressed, as it sinks further).
    private func button(pressed: Bool) -> some View {
        Circle()
            .fill(LinearGradient(colors: [finish.palette.faceTop, finish.palette.faceBottom],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(
                Canvas { ctx, size in
                    for g in Self.grain {
                        let p = CGRect(x: g.x * size.width, y: g.y * size.height, width: g.r * 2, height: g.r * 2)
                        ctx.fill(Path(ellipseIn: p),
                                 with: .color((g.light ? Color.white : Color.black).opacity(g.alpha * finish.palette.grain)))
                    }
                }
                .clipShape(Circle())
            )
            .overlay(
                Circle().strokeBorder(
                    LinearGradient(colors: [finish.palette.bevelLight.opacity(0.6), .clear, finish.palette.bevelDark.opacity(0.9)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 1.2)
            )
            .overlay(
                Circle().fill(
                    LinearGradient(colors: [Color.black.opacity(pressed ? 0.6 : 0.45), .clear],
                                   startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.45)))
            )
    }
}

#Preview {
    ContentView()
}

/// A shared roll opened from a link.
struct IncomingRoll: Identifiable {
    let id: String
}
