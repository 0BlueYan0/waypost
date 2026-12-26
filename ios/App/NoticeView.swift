import Foundation
import WaypostKit

#if canImport(SwiftUI)
import SwiftUI

/// Where Bark is in the App Store, and the address that opens it.
private enum Bark {
    static let store = URL(string: "https://apps.apple.com/app/id1403753865")!
    static let app = URL(string: "bark://")!
}

/// The list of players to follow is open, in this visit of the page.
private struct Picking: Identifiable {
    let visit: Int
    var id: Int { visit }
}

/// The notifications of one server.
struct NoticeScreen: View {
    let model: TimelineModel
    let notice: NoticeModel
    let openMenu: () -> Void
    let back: () -> Void

    @State private var picking: Picking?
    @State private var confirmingOff = false

    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL

    /// Out of reach the last settings are shown, and nothing can be changed.
    private var offline: Bool { model.link == .offline }

    var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { space in
                ScrollView {
                    VStack(spacing: Metrics.edge) { content }
                        .padding(.horizontal, Metrics.edge)
                        .padding(.top, Metrics.small)
                        .padding(.bottom, 40)
                        .frame(minHeight: space.size.height, alignment: .top)
                        .disabled(offline)
                        .opacity(offline ? 0.55 : 1)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.ground.color.ignoresSafeArea())
        .accessibilityHidden(confirmingOff)
        .overlay {
            if confirmingOff { confirmation }
        }
        .task { await notice.load() }
        .task {
            // Counts the wait down. It only redraws when the second changes.
            while !Task.isCancelled {
                notice.refresh()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        .onDisappear { notice.leave() }
        .sheet(item: $picking) { opened in
            FollowPicker(
                online: model.online, events: model.events, chosen: notice.settings.followed,
                me: model.server.player, save: { notice.follow($0, since: opened.visit) }
            )
            .schemePalette()
        }
    }

    private var header: some View {
        HStack(spacing: Metrics.small) {
            Button {
                if notice.back() { back() }
            } label: {
                IconView(.back, size: 28, weight: 2.6)
                    .frame(width: Metrics.minTap, height: Metrics.field)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.steady)
            .foregroundStyle(palette.accentText)
            .accessibilityLabel("Back")
            // The arrow itself lines up with the content, not its touch area.
            .padding(.leading, -10)
            Text("Notifications")
                .font(.system(.title, design: .rounded, weight: .bold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            // Out of reach there is no other server to set up from here.
            if !offline {
                ServerButton(name: model.server.name, action: openMenu)
            }
        }
        .padding(.horizontal, Metrics.edge)
        .padding(.bottom, Metrics.small)
    }

    @ViewBuilder private var content: some View {
        switch notice.page {
        case .setup:
            step(0, "Install Bark", Text(verbatim: "App Store"), icon: .download) {
                notice.tookStep(0)
                openURL(Bark.store)
            }
            step(1, "Copy the address in Bark", Text("Open Bark"), icon: .arrow) {
                notice.tookStep(1)
                openURL(Bark.app) { opened in
                    if !opened { openURL(Bark.store) }
                }
            }
            card {
                VStack(spacing: Metrics.small) {
                    wrapping {
                        number(2)
                        Text("Paste the address").font(Self.title)
                    } trailing: {
                        paste
                    }
                    field
                }
                .padding(.horizontal, Metrics.edge)
                .padding(.vertical, 14)
            }
            problemRow
            testButton
        case .edit:
            addressCard
            problemRow
            testButton
        case .bad:
            ErrorNotice(Text("The address of Bark no longer works"))
            addressCard
            problemRow
            testButton
            toggles.opacity(0.55)
        case .sent:
            sentContent
        case .on:
            problemRow
            toggles
            rows
        }
    }

    // MARK: Pieces of the flow

    private static let title = Font.system(.body, design: .rounded, weight: .bold)

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .frame(maxWidth: .infinity)
            .background(palette.chrome.color, in: RoundedRectangle(cornerRadius: Metrics.bubble))
    }

    /// On one line while it fits, and the button below otherwise.
    private func wrapping(
        @ViewBuilder leading: () -> some View, @ViewBuilder trailing: () -> some View
    ) -> some View {
        let start = leading()
        let end = trailing()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                start.lineLimit(1)
                Spacer(minLength: 0)
                end
            }
            VStack(alignment: .trailing, spacing: Metrics.small) {
                HStack(spacing: 12) {
                    start
                    Spacer(minLength: 0)
                }
                end
            }
        }
    }

    private func number(_ index: Int) -> some View {
        let state = notice.stepState(index)
        let fill = state == .done ? palette.live : state == .current ? palette.accent : palette.leave
        let ink = state == .done ? palette.ground : state == .current ? palette.accentInk : palette.leaveInk
        return Group {
            if state == .done {
                IconView(.check, size: 20, weight: 3)
            } else {
                Text(verbatim: "\(index + 1)").font(.system(size: 17, weight: .bold, design: .rounded))
            }
        }
        .foregroundStyle(ink)
        .frame(width: 32, height: 32)
        .background(fill.color, in: Circle())
        .accessibilityHidden(state == .done)
    }

    private func step(
        _ index: Int, _ title: LocalizedStringKey, _ action: Text, icon: Icon,
        perform: @escaping () -> Void
    ) -> some View {
        let current = notice.stepState(index) == .current
        return card {
            wrapping {
                number(index)
                Text(title).font(Self.title)
            } trailing: {
                Button {
                    perform()
                } label: {
                    HStack(spacing: Metrics.small) {
                        IconView(icon, size: 20, weight: 2.3)
                        action
                    }
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .padding(.horizontal, Metrics.edge)
                    .frame(minHeight: Metrics.minTap)
                    .foregroundStyle(current ? palette.accentInk : palette.ink)
                    .background((current ? palette.accent : palette.ground).color, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.steady)
                .disabled(notice.busy)
            }
            .padding(.horizontal, Metrics.edge)
            .padding(.vertical, 14)
            .frame(minHeight: 72)
        }
    }

    /// The system's own button, which reads the clipboard without asking. It keeps its label, and
    /// stays filled: the system refuses to paste from one that is hard to read.
    private var paste: some View {
        PasteButton(payloadType: String.self) { [notice] strings in
            Task { @MainActor in notice.paste(strings.first) }
        }
        .labelStyle(.titleAndIcon)
        .buttonBorderShape(.capsule)
        .tint(palette.accent.color)
        .disabled(notice.busy)
    }

    private var field: some View {
        HStack(spacing: 10) {
            IconView(.link, size: 20, weight: 2.1).accessibilityHidden(true)
            TextField(
                "Address of Bark",
                text: Binding(get: { notice.address }, set: { notice.address = $0 }),
                prompt: Text(verbatim: "https://api.day.app/"), axis: .vertical
            )
            .font(.system(.body, design: .rounded))
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .disabled(notice.busy)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(minHeight: Metrics.primaryButton)
        .background(palette.ground.color, in: RoundedRectangle(cornerRadius: Metrics.bubble))
        .overlay {
            if notice.addressMarked {
                RoundedRectangle(cornerRadius: Metrics.bubble)
                    .strokeBorder(palette.danger.color, lineWidth: 2.5)
            }
        }
    }

    private var addressCard: some View {
        card {
            VStack(spacing: Metrics.small) {
                wrapping {
                    Text("Address of Bark").font(Self.title)
                } trailing: {
                    paste
                }
                field
            }
            .padding(.horizontal, Metrics.edge)
            .padding(.vertical, 14)
        }
    }

    @ViewBuilder private var problemRow: some View {
        switch notice.problem {
        case .badAddress: ErrorNotice(Text("The address of Bark is not right"))
        case .testFailed: ErrorNotice(Text("The test could not be sent"))
        case .notSaved: ErrorNotice(Text("The change was not saved"))
        case nil: EmptyView()
        }
    }

    private var testButton: some View {
        PrimaryButton(waiting: notice.busy || notice.secondsLeft > 0) {
            Task { await notice.sendTest() }
        } label: {
            if notice.busy {
                Spinner(size: 22)
                Text("Sending")
            } else if notice.secondsLeft > 0 {
                countdown
            } else {
                IconView(.bell, size: 22, weight: 2.2)
                notice.problem == .testFailed ? Text("Send again") : Text("Send a test notification")
            }
        }
        .disabled(!notice.canTest)
    }

    /// The server takes no more tests for a while.
    @ViewBuilder private var countdown: some View {
        IconView(.activity, size: 22, weight: 2.2)
        Text("Send in \(notice.secondsLeft) s").monospacedDigit()
    }

    @ViewBuilder private var sentContent: some View {
        VStack(spacing: Metrics.section) {
            RingingBell()
            Text("Sent. Did it arrive?")
                .font(.system(.title, design: .rounded, weight: .bold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        problemRow
        PrimaryButton(waiting: notice.busy) {
            Task { await notice.arrived() }
        } label: {
            IconView(.check, size: 22, weight: 2.8)
            Text("It arrived")
        }
        .disabled(notice.busy)
        PrimaryButton(secondary: true) {
            Task { await notice.sendTest() }
        } label: {
            if notice.secondsLeft > 0 {
                countdown
            } else {
                IconView(.retry, size: 22, weight: 2.4)
                Text("Send again")
            }
        }
        .disabled(!notice.canRepeatTest)
    }

    // MARK: Once it is on

    private var toggles: some View {
        let settings = notice.settings
        return card {
            VStack(spacing: 0) {
                toggle(\.msg, "Private message", .message, palette.accent, palette.accentInk)
                line
                toggle(\.mention, "Mentions of you", .mention, palette.accent, palette.accentInk)
                line
                toggle(\.follow, "Followed players join", .join, palette.join, palette.joinInk)
                if settings.follow {
                    line
                    followed
                }
                line
                toggle(\.death, "Death", .death, palette.death, palette.deathInk)
                line
                toggle(\.advancement, "Advancement", .advancement, palette.ach, palette.achInk)
            }
        }
    }

    private var line: some View {
        Rectangle().fill(palette.line.color).frame(height: 1)
    }

    private func toggle(
        _ key: WritableKeyPath<PushSettings, Bool>, _ title: LocalizedStringKey, _ icon: Icon,
        _ fill: Paint, _ ink: Paint
    ) -> some View {
        let on = notice.settings[keyPath: key]
        return Button {
            notice.toggle(key)
        } label: {
            HStack(spacing: 12) {
                IconView(icon, size: 21, weight: 2.2)
                    .foregroundStyle(ink)
                    .frame(width: 36, height: 36)
                    .background(fill.color, in: Circle())
                Text(title)
                    .font(Self.title)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Capsule()
                    .fill((on ? palette.accent : palette.switchOff).color)
                    .frame(width: 51, height: 31)
                    .overlay(alignment: on ? .trailing : .leading) {
                        Circle()
                            .fill(palette.knob.color)
                            .frame(width: 27, height: 27)
                            .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
                            .padding(2)
                    }
            }
            .padding(.horizontal, Metrics.edge)
            .padding(.vertical, Metrics.small)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.steady)
        .animation(.easeOut(duration: 0.15), value: on)
        .accessibilityRepresentation {
            Toggle(title, isOn: Binding(get: { on }, set: { _ in notice.toggle(key) }))
        }
    }

    private var followed: some View {
        let players = notice.settings.followed
        return Button {
            picking = Picking(visit: notice.visit)
        } label: {
            HStack(spacing: 12) {
                if players.isEmpty {
                    IconView(.plus, size: 20, weight: 2.6)
                        .frame(width: 36, height: 36)
                        .dashedOutline(palette.accentText, in: RoundedRectangle(cornerRadius: 14))
                    Text("Choose players").font(Self.title)
                } else {
                    HStack(spacing: -8) {
                        ForEach(players.prefix(4), id: \.uuid) { player in
                            AvatarView(player, me: model.server.player, size: 36)
                                .padding(2.5)
                                .background(palette.chrome.color, in: RoundedRectangle(cornerRadius: 17))
                        }
                    }
                }
                Spacer(minLength: 0)
                IconView(.next, size: 20, weight: 2.6).foregroundStyle(palette.muted)
            }
            .foregroundStyle(palette.accentText)
            // In line with the names above.
            .padding(.leading, 64)
            .padding(.trailing, Metrics.edge)
            .padding(.vertical, Metrics.small)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.steady)
        .accessibilityLabel("Followed players")
        .accessibilityValue(Text(verbatim: players.map(\.name).formatted(.list(type: .and))))
    }

    @ViewBuilder private var rows: some View {
        card {
            VStack(spacing: 0) {
                row(
                    notice.busy
                        ? "Sending"
                        : notice.rowSent
                            ? "Sent"
                            : notice.secondsLeft > 0
                                ? "Send in \(notice.secondsLeft) s" : "Send another test",
                    ink: notice.rowSent ? palette.live : palette.ink
                ) {
                    if notice.busy {
                        Spinner(size: 24)
                    } else if notice.rowSent {
                        IconView(.check, size: 24, weight: 2.8)
                    } else if notice.secondsLeft > 0 {
                        IconView(.activity, size: 24, weight: 2.1)
                    } else {
                        IconView(.bell, size: 24, weight: 2.1)
                    }
                } action: {
                    Task { await notice.sendTest() }
                }
                .monospacedDigit()
                .disabled(!notice.canRepeatTest)
                line
                row("Change the address", ink: palette.ink) {
                    IconView(.link, size: 24, weight: 2.1)
                } action: {
                    notice.changeAddress()
                }
            }
        }
        card {
            row("Turn off notifications", ink: palette.danger) {
                IconView(.close, size: 24, weight: 2.4)
            } action: {
                confirmingOff = true
            }
        }
    }

    private func row(
        _ title: LocalizedStringKey, ink: Paint, @ViewBuilder icon: () -> some View,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                icon()
                Text(title)
                    .font(Self.title)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(ink)
            .padding(.horizontal, Metrics.edge)
            .padding(.vertical, Metrics.small)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.steady)
    }

    // MARK: Turning off

    private var confirmation: some View {
        ZStack(alignment: .bottom) {
            Button {
                confirmingOff = false
            } label: {
                palette.dim.color.contentShape(Rectangle())
            }
            .buttonStyle(.steady)
            .ignoresSafeArea()
            .accessibilityHidden(true)
            VStack(spacing: Metrics.small) {
                choice(Text("Turn off notifications for \(model.server.name)"), ink: palette.danger) {
                    confirmingOff = false
                    Task { await notice.turnOff() }
                }
                choice(Text("Cancel"), ink: palette.ink) { confirmingOff = false }
            }
            .padding(.horizontal, Metrics.edge)
            .padding(.bottom, Metrics.edge)
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { confirmingOff = false }
    }

    private func choice(_ title: Text, ink: Paint, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            title
                .font(Self.title)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Metrics.section)
                .padding(.vertical, Metrics.bubblePadding)
                .frame(maxWidth: .infinity, minHeight: Metrics.primaryButton)
                .foregroundStyle(ink)
                .background(palette.pop.color, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.steady)
    }
}

/// The bell of the desk, large and ringing.
private struct RingingBell: View {
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack(alignment: .topLeading) {
            Path(svg: "M18 46c-7-12-5-26 5-35M114 46c7-12 5-26-5-35")
                .stroke(palette.shade.color, style: StrokeStyle(lineWidth: 6, lineCap: .round))
            Path(ellipseIn: CGRect(x: 59, y: 15, width: 14, height: 14)).fill(palette.pole.color)
            Path(svg: "M26 66a40 40 0 0 1 80 0z").fill(palette.shade.color)
            Path(roundedRect: CGRect(x: 16, y: 66, width: 100, height: 14), cornerRadius: 7)
                .fill(palette.pole.color)
        }
        // Drawn in 132 by 98, shown 200 wide.
        .frame(width: 132, height: 98, alignment: .topLeading)
        .scaleEffect(200.0 / 132.0)
        .frame(width: 200, height: 150)
        .accessibilityHidden(true)
    }
}
#endif
