import AVFoundation
import SwiftUI
import VisionKit

@MainActor
enum Camera {
    static func state() -> CameraState {
        let permission: Bool? =
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .notDetermined: nil
            case .authorized: true
            default: false
            }
        return CameraState(
            supported: DataScannerViewController.isSupported, permission: permission,
            available: DataScannerViewController.isAvailable)
    }

    static func ask() async {
        _ = await AVCaptureDevice.requestAccess(for: .video)
    }
}

/// The camera, looking for QR codes while `scanning`. It stops when it leaves the screen.
struct QRScanner: UIViewControllerRepresentable {
    let scanning: Bool
    let found: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        // The screen draws its own frame around the picture.
        let controller = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])], isGuidanceEnabled: false,
            isHighlightingEnabled: false)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        context.coordinator.found = found
        if !scanning {
            controller.stopScanning()
        } else if !controller.isScanning {
            // A failure is tried again at the next update, such as on return to the front.
            try? controller.startScanning()
        }
    }

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var found: (String) -> Void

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
