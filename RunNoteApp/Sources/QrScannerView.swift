import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import Vision

public struct QrScannerView: View {
    public let onScanned: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.runPalette) private var palette

    @State private var authStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var errorHint: String = ""
    @State private var hasDelivered: Bool = false

    public init(onScanned: @escaping (String) -> Void) {
        self.onScanned = onScanned
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if authStatus == .authorized {
                    QrCameraPreviewRepresentable { code in
                        deliverOnce(code)
                    }
                    .frame(maxWidth: .infinity)
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: RunNoteRadii.modal, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: RunNoteRadii.modal, style: .continuous)
                            .strokeBorder(palette.accent.opacity(0.6), lineWidth: 2)
                    )
                    .padding(.horizontal, 20)
                } else if authStatus == .notDetermined {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: 260)
                        .task {
                            let ok = await AVCaptureDevice.requestAccess(for: .video)
                            authStatus = ok ? .authorized : .denied
                        }
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 34))
                            .foregroundStyle(palette.textMuted)
                        Text("未开启相机权限，可从相册选取二维码")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.textSecondary)
                        Button("前往系统设置") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity, minHeight: 240)
                    .background(palette.bgInset, in: RoundedRectangle(cornerRadius: RunNoteRadii.card))
                    .padding(.horizontal, 20)
                }

                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    HStack(spacing: 6) {
                        Image(systemName: "photo.on.rectangle")
                        Text("从相册识别")
                    }
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(palette.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(palette.accent, in: Capsule())
                }
                .padding(.horizontal, 20)

                if !errorHint.isEmpty {
                    Text(errorHint)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.danger)
                }

                Spacer()
            }
            .padding(.top, 16)
            .background(palette.bgApp.ignoresSafeArea())
            .navigationTitle("扫描二维码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onChange(of: selectedPhoto) { newItem in
                guard let newItem else { return }
                Task {
                    await decodePhotoBarcode(newItem)
                    selectedPhoto = nil
                }
            }
        }
    }

    private func deliverOnce(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !hasDelivered else { return }
        hasDelivered = true
        onScanned(trimmed)
        dismiss()
    }

    private func decodePhotoBarcode(_ item: PhotosPickerItem) async {
        errorHint = ""
        guard let data = try? await item.loadTransferable(type: Data.self),
              let cgImage = downsampledUIImage(from: data, maxPixelSize: 2400)?.cgImage else {
            errorHint = "无法读取图片"
            return
        }

        let payload: String? = await Task.detached(priority: .userInitiated) {
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try? handler.perform([request])
            return request.results?.compactMap { $0.payloadStringValue }.first
        }.value

        if let code = payload, !code.isEmpty {
            deliverOnce(code)
        } else {
            errorHint = "未识别到二维码"
        }
    }
}

private struct QrCameraPreviewRepresentable: UIViewControllerRepresentable {
    let onCodeDetected: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerCameraController {
        let vc = ScannerCameraController()
        vc.onCodeDetected = onCodeDetected
        return vc
    }

    func updateUIViewController(_ uiViewController: ScannerCameraController, context: Context) {}

    final class ScannerCameraController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onCodeDetected: ((String) -> Void)?
        private let session = AVCaptureSession()
        private var previewLayer: AVCaptureVideoPreviewLayer?
        private let sessionQueue = DispatchQueue(label: "com.yellowdking.runnote.qrscan")
        private var delivered = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black

            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            view.layer.addSublayer(layer)
            previewLayer = layer

            sessionQueue.async { [weak self] in
                self?.configureSession()
            }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            previewLayer?.frame = view.bounds
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            sessionQueue.async { [weak self] in
                guard let self, !self.session.isRunning else { return }
                self.session.startRunning()
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            sessionQueue.async { [weak self] in
                guard let self, self.session.isRunning else { return }
                self.session.stopRunning()
            }
        }

        private func configureSession() {
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else {
                return
            }
            session.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            if output.availableMetadataObjectTypes.contains(.qr) {
                output.metadataObjectTypes = [.qr]
            }
        }

        func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            guard !delivered,
                  let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let str = obj.stringValue,
                  !str.isEmpty else {
                return
            }
            delivered = true
            sessionQueue.async { [weak self] in
                self?.session.stopRunning()
            }
            onCodeDetected?(str)
        }
    }
}
