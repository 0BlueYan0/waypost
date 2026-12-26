import Foundation

/// The icons of the design, as it writes them, in a box of 24 by 24. All are drawn as strokes.
enum Icon: CaseIterable {
    case join
    case leave
    case advancement
    case quest
    case death
    case chat
    case message
    case start
    case stop
    case filter
    case send
    case chevron
    case check
    case arrow
    case reply
    case people
    case activity
    case map
    case quests
    case all
    case home
    case back
    case next
    case plus
    case close
    case alert
    case retry
    case offline
    case scan
    case keyboard
    case link
    case cameraOff
    case pen
    case paste
    case settings
    case key
    case qrCode
    case bell
    case layers
    case nav
    case mapOff
    case eye
    case aim
    case download
    case mention
    case star
    case half
    case gift
    case fit
    case zoomIn
    case ask
    case tick
    case spot
    case maybe
    case box
    case up
    case eyeOff

    var path: String {
        switch self {
        case .join: "M14 4h4a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2h-4M4 12h11M11 8l4 4-4 4"
        case .leave: "M10 4H6a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h4M9 12h11M16 8l4 4-4 4"
        case .advancement: "M8 4h8v6a4 4 0 0 1-8 0zM8 6H4.5c0 3 1.2 4.6 3.7 4.9M16 6h3.5c0 3-1.2 4.6-3.7 4.9M12 14v6M8.5 20h7"
        case .quest: "M6 21V4M6 5h13l-3.5 4L19 13H6"
        case .death: "M12 3a8 8 0 0 0-5 14.2V20h10v-2.8A8 8 0 0 0 12 3zM8 11.5a1 1 0 1 0 2 0a1 1 0 1 0-2 0M14 11.5a1 1 0 1 0 2 0a1 1 0 1 0-2 0M12 20v-2.5"
        case .chat: "M5 5h14a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2h-7l-5 4v-4H5a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2z"
        case .message: "M7 11h10a1.5 1.5 0 0 1 1.5 1.5v6A1.5 1.5 0 0 1 17 20H7a1.5 1.5 0 0 1-1.5-1.5v-6A1.5 1.5 0 0 1 7 11zM8.5 11V8a3.5 3.5 0 0 1 7 0v3"
        case .start: "M12 3v8M6.5 6.5a8 8 0 1 0 11 0"
        case .stop: "M12 3.5a8.5 8.5 0 1 0 0 17a8.5 8.5 0 0 0 0-17zM9.5 9.5h5v5h-5z"
        case .filter: "M4 7h16M7 12h10M10 17h4"
        case .send: "M12 19V5M6 11l6-6 6 6"
        case .chevron: "M6 9l6 6 6-6"
        case .check: "M5 12.5l4.5 4.5L19 7.5"
        case .arrow: "M4 12h15M13 6l6 6-6 6"
        case .reply: "M9 7l-5 5 5 5M4 12h10a6 6 0 0 1 6 6"
        case .people: "M9 11a3.5 3.5 0 1 0 0-7a3.5 3.5 0 0 0 0 7zM2.5 20c0-3.6 2.6-6 6.5-6s6.5 2.4 6.5 6M15.5 4.3a3.5 3.5 0 0 1 0 6.4M18 14.6c2.2 .9 3.5 2.800 3.5 5.400"
        case .activity: "M12 3a9 9 0 1 0 0 18a9 9 0 0 0 0-18zM12 7v5l3 2"
        case .map: "M9 5l6 2 5-2v13l-5 2-6-2-5 2V7zM9 5v13M15 7v13"
        case .quests: "M4 6l1.500 1.500L8 5M4 12l1.500 1.500L8 11M4 18l1.500 1.500L8 17M12 6.500h8M12 12.500h8M12 18.500h8"
        case .all: "M5 5h14v14H5zM5 12h14"
        case .home: "M4 11.5L12 4.5l8 7M6 10v9.500h12V10M10 19.500v-5h4v5"
        case .back: "M15 5l-7 7 7 7"
        case .next: "M9 5l7 7-7 7"
        case .plus: "M12 5v14M5 12h14"
        case .close: "M6 6l12 12M18 6L6 18"
        case .alert: "M12 3a9 9 0 1 0 0 18a9 9 0 0 0 0-18zM12 7.500v5.500M12 16.500v.1"
        case .retry: "M19 12a7 7 0 1 1-2.200-5.100M19 4v4h-4"
        case .offline: "M3 3l18 18M8.500 16a5 5 0 0 1 7 0M5 12.500a10 10 0 0 1 5.200-2.800M19 12.500a10 10 0 0 0-3-2.100M2 9a15 15 0 0 1 4.800-3M22 9a15 15 0 0 0-11-3.900M12 19.500v.1"
        case .scan: "M4 8V5.500A1.500 1.500 0 0 1 5.500 4H8M16 4h2.500A1.500 1.500 0 0 1 20 5.500V8M20 16v2.500a1.500 1.500 0 0 1-1.500 1.500H16M8 20H5.500A1.500 1.500 0 0 1 4 18.500V16M8.500 8.500h2.500v2.500H8.500zM13.500 13.500h2v2h-2zM13.500 8.500h2v2h-2zM8.500 13.500h2v2h-2z"
        case .keyboard: "M4 7h16v10H4zM7.500 10.500v.1M12 10.500v.1M16.500 10.500v.1M8.500 14h7"
        case .link: "M10 14a4 4 0 0 0 5.700 0l3-3a4 4 0 0 0-5.700-5.700l-1.200 1.200M14 10a4 4 0 0 0-5.700 0l-3 3a4 4 0 0 0 5.700 5.700l1.200-1.200"
        case .cameraOff: "M3 3l18 18M9.500 5h5l1.500 2.500H19A1.500 1.500 0 0 1 20.500 9v8M17.500 19H5a1.500 1.500 0 0 1-1.500-1.500V9A1.500 1.500 0 0 1 5 7.500h1.500M9.300 10.800a3.500 3.500 0 0 0 4.900 4.900"
        case .pen: "M4 20l1-4.500L16 4.500l3.500 3.500L8.500 19zM13.500 7l3.500 3.500"
        case .paste: "M9 5H6.500A1.500 1.500 0 0 0 5 6.500v13A1.500 1.500 0 0 0 6.500 21h11a1.500 1.500 0 0 0 1.500-1.500v-13A1.500 1.500 0 0 0 17.500 5H15M9 3.500h6v3H9zM9 12h6M9 16h4"
        case .settings: "M4 7h9M17 7h3M4 17h3M11 17h9M15 4.500a2.500 2.500 0 1 0 0 5a2.500 2.500 0 0 0 0-5zM9 14.500a2.500 2.500 0 1 0 0 5a2.500 2.500 0 0 0 0-5z"
        case .key: "M8.500 10.500a4 4 0 1 0 0 8a4 4 0 0 0 0-8zM11.500 12l7.500-7.500M16 7.500l2.500 2.500"
        case .qrCode: "M4 4h6v6H4zM14 4h6v6h-6zM4 14h6v6H4zM14 14h2v2h-2zM18 14h2v2h-2zM16 17h2v3h-2zM20 18v2"
        case .bell: "M6 16v-5a6 6 0 0 1 12 0v5l1.500 2h-15zM10 21h4"
        case .layers: "M12 3.500l9 4.500-9 4.500L3 8zM4 12.500l8 4 8-4M4 16.500l8 4 8-4"
        case .nav: "M20 4L3.500 11l7 2.500L13 20.500z"
        case .mapOff: "M3 3l18 18M9 5l6 2 5-2v11M4 7v13l5-2 6 2 2.500-1M9 9v9M15 7v4"
        case .eye: "M2.500 12S6 5.500 12 5.500 21.500 12 21.500 12 18 18.500 12 18.500 2.500 12 2.500 12zM12 9a3 3 0 1 0 0 6a3 3 0 0 0 0-6z"
        case .aim: "M12 5a7 7 0 1 0 0 14a7 7 0 0 0 0-14zM12 2v4M12 18v4M2 12h4M18 12h4"
        case .download: "M12 4v11M7 11l5 5 5-5M5 20h14"
        case .mention: "M16 12a4 4 0 1 0-1.200 2.900M16 8v5.500a2.500 2.500 0 0 0 5 0V12a9 9 0 1 0-3.500 7.100"
        case .star: "M12 4l2.4 5 5.6 .7-4.1 3.8 1.100 5.500-5-2.800-5 2.800 1.100-5.500L4 9.700 9.600 9z"
        case .half: "M12 3.500a8.500 8.500 0 1 0 0 17a8.500 8.500 0 0 0 0-17zM12 3.500v17M12 7h6.800M12 12h8.500M12 17h6.800"
        case .gift: "M4 11h16v9H4zM3 7h18v4H3zM12 7v13M12 7C9.500 7 7.500 6 7.500 4.500S10 2.500 12 7c2-4.500 4.500-4 4.500-2.500S14.500 7 12 7z"
        case .fit: "M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5"
        case .zoomIn: "M9 4v5H4M15 4v5h5M9 20v-5H4M15 20v-5h5"
        case .ask: "M9 9a3 3 0 1 1 4.500 2.600c-1 .600-1.500 1.200-1.500 2.400M12 18v.1"
        case .tick: "M5 4h14a1 1 0 0 1 1 1v14a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V5a1 1 0 0 1 1-1zM8 12.500l3 3 5.500-6"
        case .spot: "M12 21s-7-6.200-7-11.500a7 7 0 0 1 14 0C19 14.800 12 21 12 21zM12 7a2.500 2.500 0 1 0 0 5a2.500 2.500 0 0 0 0-5z"
        case .maybe: "M12 3.500a8.500 8.500 0 0 1 4.200 1.100M20 9a8.500 8.500 0 0 1 0 6M16.200 19.400a8.500 8.500 0 0 1-8.400 0M4 15a8.500 8.500 0 0 1 0-6M7.800 4.600A8.500 8.500 0 0 1 12 3.500"
        case .box: "M12 3l8 4.500v9L12 21l-8-4.500v-9zM4 7.500l8 4.500 8-4.500M12 12v9"
        case .up: "M6 15l6-6 6 6"
        case .eyeOff: "M4 4l16 16M9.500 5.900A9.600 9.600 0 0 1 12 5.500C18 5.500 21.500 12 21.500 12a17 17 0 0 1-2.800 3.500M6.200 7.800C3.800 9.500 2.500 12 2.500 12S6 18.500 12 18.500c1.600 0 3-.400 4.200-1M10 10a3 3 0 0 0 4 4"
        }
    }
}

#if canImport(SwiftUI)
import SwiftUI

/// Takes the foreground style of its surroundings. The weight is the stroke width in the 24 box.
struct IconView: View {
    let icon: Icon
    let size: CGFloat
    let weight: CGFloat

    init(_ icon: Icon, size: CGFloat, weight: CGFloat) {
        self.icon = icon
        self.size = size
        self.weight = weight
    }

    var body: some View {
        Path(svg: icon.path)
            .applying(CGAffineTransform(scaleX: size / 24, y: size / 24))
            .stroke(style: StrokeStyle(lineWidth: weight * size / 24, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

#Preview {
    LazyVGrid(columns: Array(repeating: GridItem(), count: 6), spacing: 16) {
        ForEach(Icon.allCases, id: \.self) { IconView($0, size: 32, weight: 2.2) }
    }
    .padding()
}
#endif
