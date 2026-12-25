import SwiftUI

struct PairView: View {
    let store: ServerStore
    let cancellable: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var form: PairForm
    @State private var camera = CameraState.asking
    /// What the hidden code field holds. The form keeps the cleaned code.
    @State private var typed = ""
    @State private var selection: TextSelection?
    @FocusState private var codeFocused: Bool
    @AccessibilityFocusState private var errorFocused: Bool

    init(store: ServerStore, prefill: PairPrefill, cancellable: Bool) {
        self.store = store
        self.cancellable = cancellable
        _form = State(
            initialValue: PairForm(store: store, prefill: prefill, deviceName: UIDevice.current.name))
    }

    private var palette: Palette { .current(scheme, lightsOut: false) }

    var body: some View {
        VStack(spacing: 0) {
            header
            pageSwitch
            switch form.page {
            case .scan: scanPage
            case .code: codePage
            }
        }
        .foregroundStyle(palette.ink)
        .background(palette.ground.color.ignoresSafeArea())
        .environment(\.palette, palette)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { form.open() }
        // Whatever else takes the screen away ends up here.
        .onDisappear { form.close() }
        .onChange(of: form.alerts) {
            // VoiceOver reads what it is moved to.
            errorFocused = false
            Task { errorFocused = true }
        }
        .task {
            // Counts the wait down. It only redraws when the second changes.
            while !Task.isCancelled {
                form.refresh()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        .alert(
            "Switch to the new address?",
            // Only the buttons answer. SwiftUI may set this before it runs the button's action.
            isPresented: Binding(get: { store.addressSwitch != nil }, set: { _ in }),
            presenting: store.addressSwitch
        ) { _ in
            Button("Switch") { store.answerSwitch(true) }
            Button("Cancel", role: .cancel) { store.answerSwitch(false) }
        } message: { question in
            Text("“\(question.name)” was at \(question.from). This is \(question.to).")
        }
        // Only the scan page may ask for the camera.
        .task(id: form.page) {
            guard form.page == .scan else { return }
            camera = Camera.state()
            if camera == .asking {
                await Camera.ask()
                camera = Camera.state()
            }
        }
        .onChange(of: scenePhase) {
            // The permission may have been changed in Settings.
            if scenePhase == .active, camera != .asking { camera = Camera.state() }
        }
    }

    private var header: some View {
        HStack {
            Text("Join a server")
                .font(.system(.title, design: .rounded, weight: .bold))
                .fixedSize()
                .frame(minHeight: Metrics.field)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if cancellable {
                CircleButton(icon: .close, title: Text("Close"), weight: 2.6) { form.dismiss() }
            }
        }
        .padding(.horizontal, Metrics.edge)
        .padding(.bottom, Metrics.small)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private var pageSwitch: some View {
        HStack(spacing: Metrics.tight) {
            segment(.scan, icon: .scan, title: Text("Scan"))
            segment(.code, icon: .keyboard, title: Text("Enter"))
        }
        .padding(Metrics.tight)
        .background(palette.chrome.color, in: Capsule())
        .padding(.horizontal, Metrics.edge)
        .padding(.top, Metrics.small)
        .padding(.bottom, Metrics.edge)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private func segment(_ page: PairPage, icon: Icon, title: Text) -> some View {
        let on = form.page == page
        return Button {
            form.show(page)
        } label: {
            HStack(spacing: Metrics.small) {
                IconView(icon, size: 22, weight: 2.1)
                title.font(.system(.body, design: .rounded, weight: .bold))
            }
            .frame(maxWidth: .infinity, minHeight: Metrics.minTap)
            .foregroundStyle((on ? palette.accentInk : palette.ink).color)
            .background(on ? palette.accent.color : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.steady)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Scanning

    private var scanPage: some View {
        GeometryReader { space in
            // Scrolls only when large text on a small screen leaves no room.
            ScrollView {
                VStack(spacing: Metrics.edge) {
                    if camera == .denied {
                        refusedCamera
                        errorRow
                    } else {
                        viewfinder
                        errorRow
                        if form.showsScanAction {
                            PrimaryButton(waiting: waiting, action: { form.scanAgain() }) {
                                buttonContent(Text("Scan again"))
                            }
                            .disabled(waiting)
                        }
                    }
                    if offersDemo {
                        PrimaryButton(secondary: true, action: { store.enterDemo() }) { demoLabel }
                    }
                }
                .padding(.horizontal, Metrics.edge)
                // From the edge of the screen, home indicator or not.
                .padding(.bottom, 40)
                .frame(minHeight: space.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .ignoresSafeArea(.container, edges: .bottom)
    }

    private var viewfinder: some View {
        ZStack {
            Self.night
            if camera == .ready {
                QRScanner(scanning: form.cameraScans && scenePhase == .active) { text in
                    Task { await form.scanned(text) }
                }
            }
            ZStack {
                ScanCorners().stroke(.white, style: StrokeStyle(lineWidth: 6))
                if form.busy {
                    Spinner(size: 64)
                } else {
                    IconView(.qrCode, size: 120, weight: 1.4).opacity(0.55)
                }
            }
            .frame(width: 240, height: 240)
            .foregroundStyle(.white)
            .allowsHitTesting(false)
        }
        // Room for the corners and a margin around them.
        .frame(maxWidth: .infinity, minHeight: 280, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.sheet))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Scan QR code")
    }

    @ViewBuilder
    private var refusedCamera: some View {
        VStack(spacing: Metrics.edge) {
            IconView(.cameraOff, size: 72, weight: 1.6)
            Text("The camera is not available")
                .font(.system(.title2, design: .rounded, weight: .bold))
                .multilineTextAlignment(.center)
        }
        .padding(Metrics.edge)
        .frame(maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(Self.night, in: RoundedRectangle(cornerRadius: Metrics.sheet))
        PrimaryButton {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        } label: {
            IconView(.settings, size: 22, weight: 2.2)
            Text("Open Settings")
        }
        PrimaryButton(secondary: true) {
            form.show(.code)
        } label: {
            IconView(.keyboard, size: 22, weight: 2.1)
            Text("Enter it by hand")
        }
    }

    /// Behind the camera, dark in either color scheme.
    private static let night = Paint(0x1A1C2B).color

    // MARK: Typing

    private var codePage: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: Metrics.edge) {
                    Group {
                        addressField
                        codeBlock
                        errorRow
                        PrimaryButton(waiting: waiting, action: { send() }) {
                            buttonContent(Text("Pair"))
                        }
                        .disabled(!form.canPair)
                    }
                    .padding(.horizontal, Metrics.edge)
                    door
                }
                .frame(minHeight: space.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        // The floor reaches the bottom edge of the screen.
        .ignoresSafeArea(.container, edges: .bottom)
    }

    private var addressField: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.bubble)
        return HStack(spacing: 12) {
            IconView(.link, size: 22, weight: 2.1)
            TextField(
                text: Binding(get: { form.address }, set: { form.edit(address: $0) }),
                prompt: Text(verbatim: "https://example.com")
                    .foregroundStyle(palette.ink.color.opacity(0.75))
            ) {
                Text("Address")
            }
            .font(.system(.body, design: .rounded))
            .keyboardType(.URL)
            .textContentType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.next)
            .onSubmit { codeFocused = true }
        }
        .padding(.horizontal, Metrics.edge)
        .frame(minHeight: 56)
        .background(palette.chrome.color, in: shape)
        .overlay {
            shape.strokeBorder(
                form.shown?.marksAddress == true ? palette.danger.color : .clear,
                lineWidth: Metrics.dashedLine)
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .opacity(form.busy ? 0.6 : 1)
        .disabled(form.busy)
    }

    private var codeBlock: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Pairing code")
                    .font(.system(.body, design: .rounded, weight: .bold))
                    .accessibilityHidden(true)
                Spacer()
                Button {
                    form.paste(UIPasteboard.general.string)
                } label: {
                    HStack(spacing: Metrics.small) {
                        IconView(.paste, size: 20, weight: 2.2)
                        Text("Paste").font(.system(.body, design: .rounded, weight: .bold))
                    }
                    .foregroundStyle(palette.accentText.color)
                    .frame(minWidth: Metrics.minTap, minHeight: Metrics.minTap)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.steady)
            }
            .padding(.top, -10)
            codeCells
        }
        .opacity(form.busy ? 0.6 : 1)
        .disabled(form.busy)
    }

    /// Eight cells drawn over one real field, so typing, deleting and VoiceOver work as for any
    /// other field.
    private var codeCells: some View {
        let characters = Array(form.code)
        return HStack(spacing: 5) {
            ForEach(0..<PairInput.codeLength, id: \.self) { index in
                // The wider gap in the middle.
                if index == 4 { Color.clear.frame(width: 5, height: 1) }
                let shape = RoundedRectangle(cornerRadius: Metrics.codeCell)
                Text(verbatim: index < characters.count ? String(characters[index]) : "")
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(palette.chrome.color, in: shape)
                    .overlay { shape.strokeBorder(cellLine(index), lineWidth: Metrics.dashedLine) }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityHidden(true)
        .overlay {
            // Without a prompt the field would draw its label over the cells.
            TextField("Pairing code", text: $typed, selection: $selection, prompt: Text(verbatim: ""))
                .accessibilityLabel(Text("Pairing code"))
                .focused($codeFocused)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit { send() }
                .foregroundStyle(.clear)
                .tint(.clear)
                .frame(maxHeight: .infinity)
        }
        .contentShape(Rectangle())
        // A tap on the clear text would put the caret where it landed, unseen.
        .simultaneousGesture(
            TapGesture().onEnded {
                codeFocused = true
                Task { selection = TextSelection(insertionPoint: typed.endIndex) }
            })
        .onChange(of: typed) {
            form.type(code: typed)
            showCode()
        }
        .onChange(of: form.code, initial: true) { showCode() }
    }

    private func showCode() {
        guard typed != form.code else { return }
        // The selection points into the old text, which may be longer than the new one.
        selection = nil
        typed = form.code
    }

    private func cellLine(_ index: Int) -> Color {
        if form.isCellRed(index) { return palette.danger.color }
        return index == form.code.count && !form.busy ? palette.accentText.color : .clear
    }

    /// The door at the foot of the page, which gives way when there is no room.
    private var door: some View {
        Color.clear
            .frame(maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                ZStack(alignment: .bottom) {
                    palette.floor.color.frame(height: 110)
                    palette.wall2.color.frame(height: 10).padding(.bottom, 110)
                    DoorArt(sign: .key).frame(width: 103, height: 162).padding(.bottom, 84)
                }
            }
            .clipped()
            .accessibilityHidden(true)
            // Room for the button, also where the door gives way altogether.
            .frame(minHeight: offersDemo ? 88 : 0)
            .overlay(alignment: .bottom) {
                if offersDemo {
                    Button(action: { store.enterDemo() }) {
                        HStack(spacing: Metrics.small) { demoLabel }
                            .font(.system(.body, design: .rounded, weight: .bold))
                            .padding(.horizontal, 20)
                            .frame(minHeight: 48)
                            .foregroundStyle(palette.pinInk.color)
                            .background(palette.pinBg.color, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.steady)
                    .padding(.bottom, 24)
                }
            }
    }

    /// Only where there is no server yet, and not while pairing.
    private var offersDemo: Bool { !cancellable && store.servers.isEmpty && !form.busy }

    @ViewBuilder private var demoLabel: some View {
        IconView(.eye, size: 24, weight: 2.1)
        Text("Look at the demo first")
    }

    // MARK: Shared

    /// The button is busy or counting down, which keeps its text readable.
    private var waiting: Bool { form.busy || form.secondsLeft > 0 }

    @ViewBuilder
    private func buttonContent(_ idle: Text) -> some View {
        if form.busy {
            Spinner()
            Text("Pairing")
        } else if form.secondsLeft > 0 {
            IconView(.activity, size: 22, weight: 2.2)
            Text("Pair in \(form.secondsLeft) s").monospacedDigit()
        } else {
            idle
        }
    }

    @ViewBuilder
    private var errorRow: some View {
        if let failure = form.shown {
            ErrorNotice(Text(failure.message))
                .accessibilityFocused($errorFocused)
        }
    }

    private func send() {
        Task { await form.submit() }
    }
}

/// The four rounded corners that frame the QR code.
private struct ScanCorners: Shape {
    func path(in rect: CGRect) -> Path {
        // Half the line width inside, so the stroke stays within the frame.
        let box = rect.insetBy(dx: 3, dy: 3)
        let arm: CGFloat = 41
        let radius: CGFloat = 21
        var path = Path()
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: box.minX, y: box.minY), 1, 1),
            (CGPoint(x: box.maxX, y: box.minY), -1, 1),
            (CGPoint(x: box.minX, y: box.maxY), 1, -1),
            (CGPoint(x: box.maxX, y: box.maxY), -1, -1),
        ]
        for (corner, x, y) in corners {
            let below = CGPoint(x: corner.x, y: corner.y + y * arm)
            let beside = CGPoint(x: corner.x + x * arm, y: corner.y)
            path.move(to: below)
            path.addArc(tangent1End: corner, tangent2End: beside, radius: radius)
            path.addLine(to: beside)
        }
        return path
    }
}
