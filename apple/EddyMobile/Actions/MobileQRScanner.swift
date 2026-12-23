@preconcurrency import AVFoundation
import EddyKit
import SwiftUI

struct MobileQRScannerSheet: View {
    let onScanned: (EddyPairingLink) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var camera = Camera.checking
    @State private var torch = false
    @State private var invalid = false
    @State private var pasting = false
    @State private var text = ""
    @State private var finished = false
    @FocusState private var editing: Bool

    private enum Camera {
        case checking, denied, unavailable
        case ready(AVCaptureDevice)
    }

    var body: some View {
        ZStack {
            Theme.list.ignoresSafeArea()
            if pasting {
                pasteForm
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Button("Close") { finished = true; dismiss() }.paneAction()
                        Spacer()
                        if case .ready(let device) = camera, device.hasTorch {
                            Button(torch ? "Turn Off Flashlight" : "Turn On Flashlight",
                                   systemImage: torch ? "flashlight.on.fill" : "flashlight.off.fill") {
                                torch.toggle()
                            }
                            .labelStyle(.iconOnly)
                            .paneButton()
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    content
                    Button("Paste Pairing Link", systemImage: "doc.on.clipboard") {
                        torch = false
                        pasting = true
                    }
                    .paneAction()
                    .accessibilityIdentifier("QRScanner.paste")
                    .padding(.vertical, 10)
                }
                .background {
                    if case .ready = camera { Color.black.opacity(0.54).ignoresSafeArea() }
                }
                .compositingGroup()
                .background {
                    if case .ready(let device) = camera, phase == .active, !finished {
                        QRPreview(device: device, torch: torch, detected: detected) {
                            camera = .unavailable
                        }
                        .ignoresSafeArea()
                    }
                }
            }
        }
        .task(id: phase) {
            guard phase == .active else { torch = false; return }
            await checkCamera()
        }
        .onDisappear { finished = true }
    }

    @ViewBuilder private var content: some View {
        switch camera {
        case .checking:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            VStack(spacing: 10) {
                GeometryReader { geo in
                    let side = min(336, geo.size.width * 0.78, geo.size.height * 0.90)
                    let frame = RoundedRectangle(cornerRadius: min(24, side / 8))
                    frame.fill(.black).blendMode(.destinationOut)
                        .overlay {
                            frame.stroke(.white.opacity(0.9), lineWidth: 3)
                                .mask {
                                    // Reveal just the four corners of the frame.
                                    VStack(spacing: 0) {
                                        HStack(spacing: 0) { Rectangle(); Spacer(minLength: side * 0.62); Rectangle() }
                                        Spacer(minLength: side * 0.62)
                                        HStack(spacing: 0) { Rectangle(); Spacer(minLength: side * 0.62); Rectangle() }
                                    }
                                }
                        }
                        .frame(width: side, height: side)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
                // Keep the viewfinder in place when a foreign QR code is detected.
                ZStack {
                    Text("Point at the QR code in Eddy Server admin or terminal.")
                        .font(.callout.weight(.medium))
                        .opacity(invalid ? 0 : 1)
                    if invalid {
                        Text("Not an Eddy pairing QR code")
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(.black.opacity(0.72), in: Capsule())
                            .task {
                                try? await Task.sleep(for: .seconds(2))
                                if !Task.isCancelled { invalid = false }
                            }
                    }
                }
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
                .frame(maxWidth: 310)
                .padding(.horizontal)
            }
        case .denied, .unavailable:
            ContentUnavailableView {
                Label("Camera Unavailable", systemImage: "camera.fill")
            } description: {
                Text("Scanning requires camera access. You can also paste an Eddy pairing link.")
            } actions: {
                if case .denied = camera, let url = URL(string: UIApplication.openSettingsURLString) {
                    Button("Open Settings") { UIApplication.shared.open(url) }.paneAction()
                }
            }
        }
    }

    private var pasteForm: some View {
        let link = EddyPairingLink(string: text)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Paste Pairing Link").font(.title2.bold())
                TextField("eddy://pair?…", text: $text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .privacySensitive()
                    .focused($editing)
                    .padding(12)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                    .accessibilityIdentifier("QRScanner.linkField")
                if !text.isEmpty, link == nil {
                    Text("Enter a valid Eddy pairing link.").font(.callout).foregroundStyle(Theme.danger)
                }
                HStack {
                    Button("Cancel") { text = ""; pasting = false }.paneAction()
                    Spacer()
                    Button("Continue") {
                        if let link { finish(link) }
                    }
                    .paneAction(prominent: true)
                    .disabled(link == nil)
                    .accessibilityIdentifier("QRScanner.submit")
                }
            }
            .frame(maxWidth: 480)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .onAppear { editing = true }
    }

    private func checkCamera() async {
        guard let device = AVCaptureDevice.default(for: .video) else { camera = .unavailable; return }
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
        }
        guard !Task.isCancelled else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: camera = .ready(device)
        case .denied: camera = .denied
        default: camera = .unavailable
        }
    }

    private func detected(_ link: EddyPairingLink?) {
        guard !pasting, phase == .active else { return }
        guard let link else { invalid = true; return }
        finish(link)
    }

    private func finish(_ link: EddyPairingLink) {
        guard !finished else { return }
        finished = true
        Haptics.success()
        dismiss()
        onScanned(link)
    }
}

/// The preview layer follows UIView sizing through rotations and Duo posture changes.
private final class QRPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var observation: NSKeyValueObservation?

    func trackRotation(of device: AVCaptureDevice) {
        rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
        observation = rotation?.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) {
            [weak self] _, change in
            guard let angle = change.newValue else { return }
            Task { @MainActor in
                guard let connection = self?.preview.connection, connection.isVideoRotationAngleSupported(angle) else { return }
                connection.videoRotationAngle = angle
            }
        }
    }
}

private struct QRPreview: UIViewRepresentable {
    let device: AVCaptureDevice
    let torch: Bool
    let detected: (EddyPairingLink?) -> Void
    let unavailable: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(device: device, detected: detected) }

    func makeUIView(context: Context) -> QRPreviewView {
        let view = QRPreviewView()
        view.preview.videoGravity = .resizeAspectFill
        context.coordinator.start(view, unavailable: unavailable)
        return view
    }

    func updateUIView(_ view: QRPreviewView, context: Context) {
        context.coordinator.setTorch(torch)
    }

    static func dismantleUIView(_ view: QRPreviewView, coordinator: Coordinator) {
        coordinator.stop()
    }

    // Session configuration, torch and start/stop all share one serial queue.
    // Metadata is delivered on main so stopping also invalidates queued callbacks.
    @MainActor final class Coordinator: NSObject, @preconcurrency AVCaptureMetadataOutputObjectsDelegate {
        private static let queue = DispatchQueue(label: "dev.eddy.pairing.camera", qos: .userInitiated)
        private let session = AVCaptureSession()
        private let device: AVCaptureDevice
        private var detected: ((EddyPairingLink?) -> Void)?
        private var torch = false

        init(device: AVCaptureDevice, detected: @escaping (EddyPairingLink?) -> Void) {
            self.device = device
            self.detected = detected
        }

        func start(_ view: QRPreviewView, unavailable: @escaping () -> Void) {
            view.preview.session = session
            Self.queue.async { [session, device, weak self, weak view] in
                guard let self else { return }
                let running = self.configureAndStart(session, device: device)
                DispatchQueue.main.async {
                    guard self.detected != nil else { return }
                    if running { view?.trackRotation(of: device) }
                    else { unavailable() }
                }
            }
        }

        private nonisolated func configureAndStart(_ session: AVCaptureSession, device: AVCaptureDevice) -> Bool {
            let output = AVCaptureMetadataOutput()
            guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return false }
            session.addInput(input)
            guard session.canAddOutput(output) else { return false }
            session.addOutput(output)
            guard output.availableMetadataObjectTypes.contains(.qr) else { return false }
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
            session.startRunning()
            return session.isRunning
        }

        func setTorch(_ enabled: Bool) {
            guard torch != enabled, device.hasTorch else { return }
            torch = enabled
            Self.queue.async { [device] in
                guard (try? device.lockForConfiguration()) != nil else { return }
                defer { device.unlockForConfiguration() }
                let mode: AVCaptureDevice.TorchMode = enabled ? .on : .off
                if device.isTorchModeSupported(mode) { device.torchMode = mode }
            }
        }

        func stop() {
            guard detected != nil else { return }
            detected = nil
            setTorch(false)
            Self.queue.async { [session] in session.stopRunning() }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                            from connection: AVCaptureConnection) {
            guard let detected, !objects.isEmpty else { return }
            for case let object as AVMetadataMachineReadableCodeObject in objects {
                if let raw = object.stringValue, let link = EddyPairingLink(string: raw) {
                    stop()
                    detected(link)
                    return
                }
            }
            detected(nil)
        }
    }
}
