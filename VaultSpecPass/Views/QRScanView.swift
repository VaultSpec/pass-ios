import PhotosUI
import SwiftUI
import Vision
import VisionKit
import PassCore

/// Adds a one-time code from a QR code: the live camera, a photo or screenshot, or an image on the clipboard.
struct QRScanSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    let onResult: (String) -> Void

    @State private var photo: PhotosPickerItem?
    @State private var error: String?
    @State private var reading = false
    /// The last text the camera saw, so a code that won't work isn't reported every frame.
    @State private var lastSeen = ""

    private var cameraAvailable: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
        #endif
    }

    var body: some View {
        let p = PassColors.current(scheme)
        VStack(spacing: 0) {
            HStack {
                RoundAction(symbol: "xmark", label: "Close", bordered: true) { dismiss() }
                Text("Scan QR Code").font(.title3.weight(.semibold)).foregroundStyle(p.text).frame(maxWidth: .infinity)
                Color.clear.frame(width: ControlSize.medium, height: ControlSize.medium)
            }
            .padding(.horizontal, Space.lg)
            .frame(height: 64)

            ScrollView {
                VStack(spacing: Space.lg) {
                    ZStack {
                        if cameraAvailable {
                            #if !targetEnvironment(macCatalyst)
                            CameraScanner { text in found(text, fromCamera: true) }
                            #endif
                            RoundedRectangle(cornerRadius: 24)
                                .strokeBorder(.white.opacity(0.9), lineWidth: 2)
                                .frame(width: 220, height: 220)
                                .allowsHitTesting(false)
                        } else {
                            VStack(spacing: Space.sm) {
                                Image(systemName: "camera.fill").font(.title).foregroundStyle(p.muted)
                                Text("The camera isn't available here. Choose a screenshot of the QR code, or copy it and paste.")
                                    .font(.subheadline).foregroundStyle(p.muted).multilineTextAlignment(.center)
                            }
                            .padding(Space.xl)
                        }
                    }
                    .frame(height: 340)
                    .frame(maxWidth: .infinity)
                    .background(Color.black.opacity(cameraAvailable ? 1 : 0))
                    .clipShape(RoundedRectangle(cornerRadius: Radius.large, style: .continuous))

                    HStack(spacing: Space.sm) {
                        PhotosPicker(selection: $photo, matching: .images) {
                            PickerLabel()
                        }
                        .buttonStyle(.plain)
                        SecondaryButton(title: "Paste", symbol: "doc.on.clipboard", action: paste)
                    }
                    if reading { ProgressView() }
                    ErrorText(message: error)
                    Text("Use the QR code a site shows when you turn on two-factor authentication. The image stays on this device.")
                        .font(.footnote).foregroundStyle(p.muted).multilineTextAlignment(.center)
                }
                .padding(.horizontal, Space.lg)
                .padding(.bottom, Space.xxl)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Backdrop())
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task { await read(item) }
        }
    }

    private func found(_ text: String?, fromCamera: Bool = false) {
        guard let text else {
            error = "No QR code found. Try a sharper or closer image."
            return
        }
        if fromCamera {
            guard text != lastSeen else { return }
            lastSeen = text
        }
        if let problem = OneTimeCode.problem(text) {
            error = problem
            return
        }
        onResult(text.trimmingCharacters(in: .whitespacesAndNewlines))
        dismiss()
    }

    private func read(_ item: PhotosPickerItem) async {
        reading = true
        defer { reading = false; photo = nil }
        guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
            error = "That image couldn't be read."
            return
        }
        found(await QRReader.read(image))
    }

    private func paste() {
        let board = UIPasteboard.general
        if let image = board.image {
            Task { found(await QRReader.read(image)) }
        } else if let text = board.string, text.lowercased().hasPrefix("otpauth") {
            found(text)
        } else {
            error = "Copy a screenshot of the QR code or an otpauth:// link first."
        }
    }
}

private struct PickerLabel: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Label("Choose Photo", systemImage: "photo")
            .font(.body.weight(.semibold))
            .foregroundStyle(PassColors.current(scheme).text)
            .frame(maxWidth: .infinity)
            .frame(height: ControlSize.large)
            .passPill()
    }
}

/// QR codes in a still image.
enum QRReader {
    static func read(_ image: UIImage) async -> String? {
        guard let cgImage = image.cgImage else { return nil }
        var request = DetectBarcodesRequest()
        request.symbologies = [.qr]
        let found = try? await request.perform(on: cgImage, orientation: CGImagePropertyOrientation(image.imageOrientation))
        return found?.compactMap(\.payloadString).first
    }
}

private extension CGImagePropertyOrientation {
    init(_ o: UIImage.Orientation) {
        self = switch o {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        case .upMirrored: .upMirrored
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        case .rightMirrored: .rightMirrored
        @unknown default: .up
        }
    }
}

#if !targetEnvironment(macCatalyst)
/// The live camera, reporting each QR code it recognizes.
private struct CameraScanner: UIViewControllerRepresentable {
    let onText: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        context.coordinator.onText = onText
    }

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onText: onText) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onText: (String) -> Void
        init(onText: @escaping (String) -> Void) { self.onText = onText }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in items {
                if let text = code.payloadStringValue { onText(text); return }
            }
        }
    }
}
#endif
