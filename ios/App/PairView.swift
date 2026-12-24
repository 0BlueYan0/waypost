import AVFoundation
import SwiftUI
import VisionKit
import WaypostKit

/// What the pairing form starts with.
struct PairPrefill: Identifiable {
    let id = UUID()
    var address = ""
    var code = ""
}

enum PairInput {
    /// Typed values go through `PairLink`, so there is one set of rules.
    static func parse(address: String, code: String) -> (base: URL, code: String)? {
        var address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !address.contains("://") { address = "https://" + address }
        var link = URLComponents()
        link.scheme = "waypost"
        link.host = "pair"
        link.queryItems = [URLQueryItem(name: "u", value: address), URLQueryItem(name: "c", value: code)]
        return link.url.flatMap(PairLink.parse)
    }
}

enum PairFailure: Equatable {
    case invalidInput, needsHTTPS, codeExpired, rateLimited, notAllowed, unreachable

    init(_ error: any Error) {
        self =
            switch error as? APIError {
            case .codeExpired: .codeExpired
            case .rateLimited: .rateLimited
            case .notAllowed: .notAllowed
            default: .unreachable
            }
    }

    var message: LocalizedStringKey {
        switch self {
        case .invalidInput: "Check the address and the code"
        case .needsHTTPS: "The address has to use https"
        case .codeExpired: "The pairing code is no longer valid"
        case .rateLimited: "Too many attempts, try again later"
        case .notAllowed: "This server does not allow you"
        case .unreachable: "Cannot reach the server"
        }
    }
}

struct PairView: View {
    let store: ServerStore
    let cancellable: Bool

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var address: String
    @State private var code: String
    @State private var busy = false
    @State private var failure: PairFailure?
    @State private var scanning = false
    @State private var camera = AVCaptureDevice.authorizationStatus(for: .video)

    init(store: ServerStore, prefill: PairPrefill, cancellable: Bool) {
        self.store = store
        self.cancellable = cancellable
        _address = State(initialValue: prefill.address)
        _code = State(initialValue: prefill.code)
    }

    var body: some View {
        Form {
            if DataScannerViewController.isSupported {
                Section {
                    if camera == .denied || camera == .restricted {
                        Button("Open Settings", systemImage: "gear") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    } else {
                        Button("Scan QR code", systemImage: "qrcode.viewfinder", action: scan)
                            .disabled(busy)
                    }
                }
            }
            Section {
                TextField("Address", text: $address)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Pairing code", text: $code)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .monospaced()
            }
            Section {
                Button(action: submit) {
                    HStack {
                        Text("Pair")
                        Spacer()
                        if busy { ProgressView() }
                    }
                }
                .disabled(busy || address.isEmpty || code.isEmpty)
                if let failure {
                    Label(failure.message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Pair")
        .toolbar {
            if cancellable {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { store.pairing = nil }
                }
            }
        }
        .sheet(isPresented: $scanning) {
            QRScanner { found in
                guard let link = URL(string: found).flatMap(PairLink.parse) else { return }
                scanning = false
                address = link.base.absoluteString
                code = link.code
                submit()
            }
            .ignoresSafeArea()
        }
        .onChange(of: scenePhase) {
            // The permission may have been changed in Settings.
            camera = AVCaptureDevice.authorizationStatus(for: .video)
        }
    }

    private func scan() {
        Task {
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            camera = AVCaptureDevice.authorizationStatus(for: .video)
            if granted && DataScannerViewController.isAvailable { scanning = true }
        }
    }

    private func submit() {
        guard !busy else { return }
        guard let link = PairInput.parse(address: address, code: code) else {
            let plain = address.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("http://")
            failure = plain ? .needsHTTPS : .invalidInput
            return
        }
        busy = true
        failure = nil
        let device = UIDevice.current.name
        Task {
            defer { busy = false }
            do {
                try await store.pair(base: link.base, code: link.code, deviceName: String(device.prefix(64)))
            } catch {
                failure = PairFailure(error)
            }
        }
    }
}

private struct QRScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        if !controller.isScanning { try? controller.startScanning() }
    }

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void

        init(found: @escaping (String) -> Void) {
            self.found = found
        }

        func dataScanner(
            _ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]
        ) {
            for case .barcode(let barcode) in items {
                if let value = barcode.payloadStringValue { found(value) }
            }
        }
    }
}
