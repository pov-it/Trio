import AVFoundation
import PhotosUI
import SwiftUI
import UIKit

// MARK: - Camera Capture (custom AVCapture-based with explicit flash toggle)

extension AIInsights {
    /// Custom camera capture using AVCaptureSession. Provides explicit Flash
    /// (auto / on / off) and a shortcut to the photo library — UIImagePickerController
    /// hid those behind small icons that users missed.
    struct CameraCaptureView: UIViewControllerRepresentable {
        static let mealPhotoTarget = 3

        @Environment(\.dismiss) var dismiss
        var targetCount: Int = Self.mealPhotoTarget
        /// Called for each new product barcode seen while the camera is open. The camera stays open;
        /// report the result through the completion so it can show a confirmation.
        var onBarcodeScanned: ((String, @escaping (CameraBarcodeOutcome) -> Void) -> Void)?
        var onImagesCaptured: ([Data]) -> Void

        func makeUIViewController(context: Context) -> AICameraCaptureViewController {
            let vc = AICameraCaptureViewController()
            vc.targetCount = max(1, targetCount)
            vc.onBarcodeScanned = onBarcodeScanned
            vc.onCapturedBatch = { images in
                if !images.isEmpty {
                    onImagesCaptured(images)
                }
                dismiss()
            }
            vc.onCancel = { dismiss() }
            return vc
        }

        func updateUIViewController(_ uiViewController: AICameraCaptureViewController, context _: Context) {
            uiViewController.targetCount = max(1, targetCount)
        }
    }

    /// What happened to a barcode the camera saw.
    enum CameraBarcodeOutcome {
        case added(String)
        case duplicate(String)
        case notFound
    }

    /// Standalone Photo Library picker. Used as the entry-point when the user wants
    /// to analyze an existing photo instead of taking one.
    struct PhotoLibraryPickerView: UIViewControllerRepresentable {
        @Environment(\.dismiss) var dismiss
        let selectionLimit: Int
        var onImagesPicked: ([Data]) -> Void

        init(selectionLimit: Int = 1, onImagesPicked: @escaping ([Data]) -> Void) {
            self.selectionLimit = max(1, selectionLimit)
            self.onImagesPicked = onImagesPicked
        }

        func makeUIViewController(context: Context) -> PHPickerViewController {
            var config = PHPickerConfiguration()
            config.filter = .images
            config.selectionLimit = selectionLimit
            let picker = PHPickerViewController(configuration: config)
            picker.delegate = context.coordinator
            return picker
        }

        func updateUIViewController(_: PHPickerViewController, context _: Context) {}

        func makeCoordinator() -> Coordinator { Coordinator(self) }

        final class Coordinator: NSObject, PHPickerViewControllerDelegate {
            let parent: PhotoLibraryPickerView
            init(_ parent: PhotoLibraryPickerView) { self.parent = parent }

            func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
                guard !results.isEmpty else {
                    parent.dismiss()
                    return
                }

                let group = DispatchGroup()
                let lock = NSLock()
                var pickedImages: [(Int, Data)] = []

                for (idx, result) in results.enumerated() {
                    let provider = result.itemProvider
                    guard provider.canLoadObject(ofClass: UIImage.self) else { continue }
                    group.enter()
                    provider.loadObject(ofClass: UIImage.self) { object, _ in
                        defer { group.leave() }
                        guard let image = object as? UIImage,
                              let data = image.jpegData(compressionQuality: 0.7)
                        else { return }
                        lock.lock()
                        pickedImages.append((idx, data))
                        lock.unlock()
                    }
                }

                group.notify(queue: .main) { [weak self] in
                    let ordered = pickedImages
                        .sorted { $0.0 < $1.0 }
                        .map { $0.1 }
                    if !ordered.isEmpty {
                        self?.parent.onImagesPicked(ordered)
                    }
                    self?.parent.dismiss()
                }
            }
        }
    }

    /// Backing view-controller for `CameraCaptureView`.
    /// Stays open after each shot until `targetCount` (default 3) or Done.
    final class AICameraCaptureViewController: UIViewController, AVCapturePhotoCaptureDelegate, PHPickerViewControllerDelegate,
        AVCaptureMetadataOutputObjectsDelegate
    {
        var onBarcodeScanned: ((String, @escaping (CameraBarcodeOutcome) -> Void) -> Void)?
        var onCapturedBatch: (([Data]) -> Void)?
        var onCancel: (() -> Void)?
        var targetCount: Int = CameraCaptureView.mealPhotoTarget

        private let session = AVCaptureSession()
        private let photoOutput = AVCapturePhotoOutput()
        private let metadataOutput = AVCaptureMetadataOutput()
        private var scannedCodes = Set<String>()
        private var scannedCount = 0
        private weak var toastLabel: CameraToastLabel?
        private var toastToken = 0
        private var previewLayer: AVCaptureVideoPreviewLayer?
        private weak var device: AVCaptureDevice?
        private var flashMode: AVCaptureDevice.FlashMode = .auto
        private weak var flashButton: UIButton?
        private weak var doneButton: UIButton?
        private weak var countLabel: UILabel?
        private weak var captureButton: UIButton?
        private weak var hintView: MealAngleHintView?
        private weak var hintCaption: UILabel?
        private var capturedJPEGs: [Data] = []
        private var isCapturing = false
        private var didFinish = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            configureSession()
            configureUI()
            showHint(flash: false)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if session.isRunning {
                session.stopRunning()
            }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            previewLayer?.frame = view.layer.bounds
        }

        private func configureSession() {
            guard let videoDevice = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: videoDevice)
            else { return }
            self.device = videoDevice

            session.beginConfiguration()
            session.sessionPreset = .photo
            if session.canAddInput(input) {
                session.addInput(input)
            }
            if session.canAddOutput(photoOutput) {
                session.addOutput(photoOutput)
            }
            if onBarcodeScanned != nil, session.canAddOutput(metadataOutput) {
                session.addOutput(metadataOutput)
                metadataOutput.setMetadataObjectsDelegate(self, queue: .main)
                // Product barcodes only; QR codes on packaging are not food data.
                let wanted: [AVMetadataObject.ObjectType] = [.ean13, .ean8, .upce]
                metadataOutput.metadataObjectTypes = wanted.filter { metadataOutput.availableMetadataObjectTypes.contains($0) }
            }
            session.commitConfiguration()

            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.videoGravity = .resizeAspectFill
            preview.frame = view.layer.bounds
            view.layer.insertSublayer(preview, at: 0)
            previewLayer = preview

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.session.startRunning()
            }
        }

        private func configureUI() {
            let topBar = UIView()
            topBar.translatesAutoresizingMaskIntoConstraints = false
            topBar.backgroundColor = UIColor.black.withAlphaComponent(0.4)
            view.addSubview(topBar)

            let cancel = UIButton(type: .system)
            cancel.setTitle(NSLocalizedString("Cancel", comment: "Cancel camera"), for: .normal)
            cancel.setTitleColor(.white, for: .normal)
            cancel.titleLabel?.font = .boldSystemFont(ofSize: 16)
            cancel.translatesAutoresizingMaskIntoConstraints = false
            cancel.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
            topBar.addSubview(cancel)

            let done = UIButton(type: .system)
            done.setTitle(NSLocalizedString("Done", comment: "Finish multi-photo camera"), for: .normal)
            done.setTitleColor(.white, for: .normal)
            done.titleLabel?.font = .boldSystemFont(ofSize: 16)
            done.translatesAutoresizingMaskIntoConstraints = false
            done.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
            done.isEnabled = false
            done.alpha = 0.45
            topBar.addSubview(done)
            doneButton = done

            let count = UILabel()
            count.textColor = .white
            count.font = .boldSystemFont(ofSize: 15)
            count.textAlignment = .center
            count.translatesAutoresizingMaskIntoConstraints = false
            topBar.addSubview(count)
            countLabel = count

            let flash = UIButton(type: .system)
            flash.tintColor = .white
            flash.setImage(UIImage(systemName: "bolt.badge.a.fill"), for: .normal)
            flash.imageView?.contentMode = .scaleAspectFit
            flash.translatesAutoresizingMaskIntoConstraints = false
            flash.addTarget(self, action: #selector(flashTapped), for: .touchUpInside)
            topBar.addSubview(flash)
            flashButton = flash

            let hint = MealAngleHintView()
            hint.translatesAutoresizingMaskIntoConstraints = false
            hint.isUserInteractionEnabled = false
            view.addSubview(hint)
            hintView = hint

            let caption = UILabel()
            caption.textColor = .white
            caption.font = .systemFont(ofSize: 16, weight: .semibold)
            caption.textAlignment = .center
            caption.translatesAutoresizingMaskIntoConstraints = false
            caption.layer.shadowColor = UIColor.black.cgColor
            caption.layer.shadowOpacity = 0.8
            caption.layer.shadowRadius = 4
            caption.numberOfLines = 2
            view.addSubview(caption)
            hintCaption = caption

            let toast = CameraToastLabel()
            toast.translatesAutoresizingMaskIntoConstraints = false
            toast.alpha = 0
            view.addSubview(toast)
            toastLabel = toast

            let bottomBar = UIView()
            bottomBar.translatesAutoresizingMaskIntoConstraints = false
            bottomBar.backgroundColor = UIColor.black.withAlphaComponent(0.4)
            view.addSubview(bottomBar)

            let library = UIButton(type: .system)
            library.tintColor = .white
            library.setImage(UIImage(systemName: "photo.on.rectangle"), for: .normal)
            library.imageView?.contentMode = .scaleAspectFit
            library.translatesAutoresizingMaskIntoConstraints = false
            library.addTarget(self, action: #selector(libraryTapped), for: .touchUpInside)
            bottomBar.addSubview(library)

            let capture = UIButton(type: .system)
            capture.translatesAutoresizingMaskIntoConstraints = false
            capture.backgroundColor = .white
            capture.layer.cornerRadius = 36
            capture.layer.borderWidth = 4
            capture.layer.borderColor = UIColor.lightGray.cgColor
            capture.addTarget(self, action: #selector(captureTapped), for: .touchUpInside)
            bottomBar.addSubview(capture)
            captureButton = capture

            NSLayoutConstraint.activate([
                topBar.topAnchor.constraint(equalTo: view.topAnchor),
                topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                topBar.heightAnchor.constraint(equalToConstant: 96),

                cancel.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 16),
                cancel.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -12),

                done.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -16),
                done.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -12),

                flash.trailingAnchor.constraint(equalTo: done.leadingAnchor, constant: -16),
                flash.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -12),
                flash.widthAnchor.constraint(equalToConstant: 32),
                flash.heightAnchor.constraint(equalToConstant: 32),

                count.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
                count.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -16),

                hint.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                hint.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -24),
                hint.widthAnchor.constraint(equalToConstant: 220),
                hint.heightAnchor.constraint(equalToConstant: 180),

                caption.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                caption.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -14),

                toast.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                toast.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 12),
                toast.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 20),
                toast.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20),
                caption.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
                caption.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),

                bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                bottomBar.heightAnchor.constraint(equalToConstant: 140),

                capture.centerXAnchor.constraint(equalTo: bottomBar.centerXAnchor),
                capture.bottomAnchor.constraint(equalTo: bottomBar.safeAreaLayoutGuide.bottomAnchor, constant: -12),
                capture.widthAnchor.constraint(equalToConstant: 72),
                capture.heightAnchor.constraint(equalToConstant: 72),

                library.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 28),
                library.centerYAnchor.constraint(equalTo: capture.centerYAnchor),
                library.widthAnchor.constraint(equalToConstant: 36),
                library.heightAnchor.constraint(equalToConstant: 36)
            ])

            refreshChrome()
        }

        private func refreshChrome() {
            let taken = capturedJPEGs.count
            var countText = "\(taken)/\(targetCount)"
            if scannedCount > 0 {
                countText += "  ·  ▮ \(scannedCount)"
            }
            countLabel?.text = countText
            let hasContent = taken > 0 || scannedCount > 0
            doneButton?.isEnabled = hasContent
            doneButton?.alpha = hasContent ? 1 : 0.45
            captureButton?.isEnabled = !isCapturing && taken < targetCount
            captureButton?.alpha = (taken < targetCount) ? 1 : 0.4
        }

        /// A soft, always-on cue instead of fixed camera angles: photos and barcodes both work here.
        private func showHint(flash: Bool) {
            hintView?.isHidden = true
            let text = NSMutableAttributedString()
            if let icon = UIImage(systemName: "barcode.viewfinder")?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                let attachment = NSTextAttachment()
                attachment.image = icon
                attachment.bounds = CGRect(x: 0, y: -4, width: 22, height: 20)
                text.append(NSAttributedString(attachment: attachment))
                text.append(NSAttributedString(string: "  "))
            }
            text.append(NSAttributedString(
                string: NSLocalizedString(
                    "Scan barcodes or try different views",
                    comment: "Camera hint: barcodes are scanned automatically, photos from any angle work"
                )
            ))
            hintCaption?.attributedText = text
            hintCaption?.textColor = .white
            hintCaption?.alpha = 1
            guard flash else { return }
            hintCaption?.alpha = 0
            UIView.animate(withDuration: 0.2) { self.hintCaption?.alpha = 1 }
        }

        private enum ToastKind { case pending, success, warning }

        private func showToast(_ text: String, kind: ToastKind) {
            guard let toast = toastLabel else { return }
            toastToken += 1
            let token = toastToken
            toast.text = text
            switch kind {
            case .pending: toast.backgroundColor = UIColor.black.withAlphaComponent(0.65)
            case .success: toast.backgroundColor = UIColor.systemGreen.withAlphaComponent(0.9)
            case .warning: toast.backgroundColor = UIColor.systemOrange.withAlphaComponent(0.92)
            }
            UIView.animate(withDuration: 0.15) { toast.alpha = 1 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
                guard let self, token == self.toastToken else { return }
                UIView.animate(withDuration: 0.3) { self.toastLabel?.alpha = 0 }
            }
        }

        func metadataOutput(
            _: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from _: AVCaptureConnection
        ) {
            guard !didFinish, let onBarcodeScanned else { return }
            for object in metadataObjects {
                guard let code = (object as? AVMetadataMachineReadableCodeObject)?.stringValue,
                      !code.isEmpty,
                      scannedCodes.insert(code).inserted
                else { continue }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                showToast(NSLocalizedString("Barcode scanned…", comment: "Camera barcode toast while the product loads"), kind: .pending)
                onBarcodeScanned(code) { [weak self] outcome in
                    DispatchQueue.main.async { self?.barcodeResolved(code, outcome: outcome) }
                }
            }
        }

        private func barcodeResolved(_ code: String, outcome: CameraBarcodeOutcome) {
            switch outcome {
            case let .added(name):
                scannedCount += 1
                refreshChrome()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                showToast(
                    String(format: NSLocalizedString("Added: %@", comment: "Camera barcode toast, product name"), name),
                    kind: .success
                )
            case let .duplicate(name):
                showToast(
                    String(format: NSLocalizedString("Already added: %@", comment: "Camera barcode toast, product already attached"), name),
                    kind: .warning
                )
            case .notFound:
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                showToast(
                    NSLocalizedString("Barcode not found", comment: "Camera barcode toast when the product is unknown"),
                    kind: .warning
                )
                // Let the same code be tried again after a pause.
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                    self?.scannedCodes.remove(code)
                }
            }
        }

        @objc private func cancelTapped() {
            guard !didFinish else { return }
            didFinish = true
            onCancel?()
        }

        @objc private func doneTapped() {
            finishIfNeeded()
        }

        @objc private func flashTapped() {
            switch flashMode {
            case .auto: flashMode = .on
            case .on: flashMode = .off
            case .off: flashMode = .auto
            @unknown default: flashMode = .auto
            }
            let iconName: String
            switch flashMode {
            case .auto: iconName = "bolt.badge.a.fill"
            case .on: iconName = "bolt.fill"
            case .off: iconName = "bolt.slash.fill"
            @unknown default: iconName = "bolt.badge.a.fill"
            }
            flashButton?.setImage(UIImage(systemName: iconName), for: .normal)
        }

        @objc private func captureTapped() {
            guard !isCapturing, capturedJPEGs.count < targetCount else { return }
            isCapturing = true
            refreshChrome()
            let settings = AVCapturePhotoSettings()
            if photoOutput.supportedFlashModes.contains(flashMode) {
                settings.flashMode = flashMode
            }
            photoOutput.capturePhoto(with: settings, delegate: self)
        }

        @objc private func libraryTapped() {
            guard capturedJPEGs.count < targetCount else { return }
            var config = PHPickerConfiguration()
            config.filter = .images
            config.selectionLimit = max(1, targetCount - capturedJPEGs.count)
            let picker = PHPickerViewController(configuration: config)
            picker.delegate = self
            present(picker, animated: true)
        }

        func photoOutput(
            _: AVCapturePhotoOutput,
            didFinishProcessingPhoto photo: AVCapturePhoto,
            error _: Error?
        ) {
            let jpeg: Data?
            if let data = photo.fileDataRepresentation(),
               let image = UIImage(data: data)
            {
                jpeg = image.jpegData(compressionQuality: 0.7)
            } else {
                jpeg = photo.fileDataRepresentation()
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isCapturing = false
                guard let jpeg else {
                    self.refreshChrome()
                    return
                }
                self.appendPhoto(jpeg)
            }
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard !results.isEmpty else { return }
            let remaining = max(0, targetCount - capturedJPEGs.count)
            let group = DispatchGroup()
            let lock = NSLock()
            var picked: [(Int, Data)] = []
            for (idx, result) in results.prefix(remaining).enumerated() {
                let provider = result.itemProvider
                guard provider.canLoadObject(ofClass: UIImage.self) else { continue }
                group.enter()
                provider.loadObject(ofClass: UIImage.self) { object, _ in
                    defer { group.leave() }
                    guard let image = object as? UIImage,
                          let data = image.jpegData(compressionQuality: 0.7)
                    else { return }
                    lock.lock()
                    picked.append((idx, data))
                    lock.unlock()
                }
            }
            group.notify(queue: .main) { [weak self] in
                guard let self else { return }
                for data in picked.sorted(by: { $0.0 < $1.0 }).map(\.1) {
                    self.appendPhoto(data)
                    if self.capturedJPEGs.count >= self.targetCount { break }
                }
            }
        }

        private func appendPhoto(_ data: Data) {
            guard !didFinish, capturedJPEGs.count < targetCount else { return }
            capturedJPEGs.append(data)
            isCapturing = false
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            refreshChrome()
            // Stay open at the photo limit: barcodes can still be scanned, and Done finishes.
        }

        private func finishIfNeeded() {
            guard !didFinish else { return }
            didFinish = true
            let photos = capturedJPEGs
            onCapturedBatch?(photos)
        }
    }

    /// Small rounded pill for camera confirmations.
    final class CameraToastLabel: UILabel {
        private let insets = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)

        override init(frame: CGRect) {
            super.init(frame: frame)
            font = .systemFont(ofSize: 14, weight: .semibold)
            textColor = .white
            textAlignment = .center
            numberOfLines = 2
            layer.cornerRadius = 16
            layer.masksToBounds = true
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        override func drawText(in rect: CGRect) {
            super.drawText(in: rect.inset(by: insets))
        }

        override var intrinsicContentSize: CGSize {
            let base = super.intrinsicContentSize
            return CGSize(width: base.width + insets.left + insets.right, height: base.height + insets.top + insets.bottom)
        }
    }

    enum MealCaptureAngle: Int, CaseIterable {
        case topDown
        case side
        case otherSide

        var instruction: String {
            switch self {
            case .topDown:
                return NSLocalizedString("Top-down view", comment: "FoodFinder camera angle hint top-down")
            case .side:
                return NSLocalizedString("Side view", comment: "FoodFinder camera angle hint side")
            case .otherSide:
                return NSLocalizedString("Other side", comment: "FoodFinder camera angle hint other side")
            }
        }
    }

    /// Diagrammatic (not photoreal) overlay: plate + pulsing arrows for the next angle.
    final class MealAngleHintView: UIView {
        var angle: MealCaptureAngle = .topDown {
            didSet {
                guard oldValue != angle else { return }
                setNeedsDisplay()
                layoutArrowFrame()
                restartPulse()
            }
        }

        private let pulseHost = UIView()
        private let arrowView = MealAngleArrowView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            commonInit()
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            commonInit()
        }

        private func commonInit() {
            backgroundColor = .clear
            isOpaque = false
            isUserInteractionEnabled = false
            pulseHost.backgroundColor = .clear
            pulseHost.isUserInteractionEnabled = false
            arrowView.isUserInteractionEnabled = false
            pulseHost.addSubview(arrowView)
            addSubview(pulseHost)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                pulseHost.layer.removeAnimation(forKey: "mealAngleMove")
                arrowView.layer.removeAnimation(forKey: "mealAnglePulse")
            } else {
                restartPulse()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            layoutArrowFrame()
        }

        override func draw(_ rect: CGRect) {
            guard let ctx = UIGraphicsGetCurrentContext() else { return }
            ctx.clear(rect)
            let plate = plateRect(in: rect)
            UIColor.white.withAlphaComponent(0.92).setStroke()
            let platePath = UIBezierPath(ovalIn: plate)
            platePath.lineWidth = 3
            platePath.stroke()
            UIBezierPath(ovalIn: plate.insetBy(dx: 10, dy: 8)).stroke()
        }

        private func plateRect(in rect: CGRect) -> CGRect {
            CGRect(x: rect.midX - 54, y: rect.midY - 28, width: 108, height: 72)
        }

        private func layoutArrowFrame() {
            let plate = plateRect(in: bounds)
            let size = CGSize(width: 44, height: 52)
            switch angle {
            case .topDown:
                pulseHost.frame = CGRect(
                    x: plate.midX - size.width / 2,
                    y: plate.minY - size.height - 2,
                    width: size.width,
                    height: size.height
                )
                arrowView.pointing = .down
            case .side:
                pulseHost.frame = CGRect(
                    x: plate.maxX + 4,
                    y: plate.midY - size.height / 2,
                    width: size.width,
                    height: size.height
                )
                arrowView.pointing = .left
            case .otherSide:
                pulseHost.frame = CGRect(
                    x: plate.minX - size.width - 2,
                    y: plate.minY - size.height + 18,
                    width: size.width,
                    height: size.height
                )
                arrowView.pointing = .downRight
            }
            arrowView.frame = pulseHost.bounds
        }

        private func restartPulse() {
            layoutArrowFrame()
            pulseHost.layer.removeAnimation(forKey: "mealAngleMove")
            arrowView.layer.removeAnimation(forKey: "mealAnglePulse")
            guard window != nil || superview != nil else { return }

            let translation: CGPoint
            switch angle {
            case .topDown: translation = CGPoint(x: 0, y: 11)
            case .side: translation = CGPoint(x: -11, y: 0)
            case .otherSide: translation = CGPoint(x: 9, y: 9)
            }

            let move = CABasicAnimation(keyPath: "transform")
            move.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
            move.toValue = NSValue(
                caTransform3D: CATransform3DMakeTranslation(translation.x, translation.y, 0)
            )

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.42
            fade.toValue = 1

            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.88
            scale.toValue = 1.1

            let visual = CAAnimationGroup()
            visual.animations = [fade, scale]
            visual.duration = 0.78
            visual.autoreverses = true
            visual.repeatCount = .infinity
            visual.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            visual.isRemovedOnCompletion = false
            arrowView.layer.add(visual, forKey: "mealAnglePulse")

            move.duration = 0.78
            move.autoreverses = true
            move.repeatCount = .infinity
            move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            move.isRemovedOnCompletion = false
            pulseHost.layer.add(move, forKey: "mealAngleMove")
        }
    }

    /// White diagrammatic chevron used by `MealAngleHintView`.
    final class MealAngleArrowView: UIView {
        enum Pointing {
            case down
            case left
            case downRight
        }

        var pointing: Pointing = .down {
            didSet { setNeedsDisplay() }
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isOpaque = false
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            backgroundColor = .clear
            isOpaque = false
        }

        override func draw(_ rect: CGRect) {
            let inset = rect.insetBy(dx: 8, dy: 6)
            let from: CGPoint
            let to: CGPoint
            switch pointing {
            case .down:
                from = CGPoint(x: inset.midX, y: inset.minY)
                to = CGPoint(x: inset.midX, y: inset.maxY)
            case .left:
                from = CGPoint(x: inset.maxX, y: inset.midY)
                to = CGPoint(x: inset.minX, y: inset.midY)
            case .downRight:
                from = CGPoint(x: inset.minX, y: inset.minY)
                to = CGPoint(x: inset.maxX, y: inset.maxY)
            }
            UIColor.white.withAlphaComponent(0.95).setStroke()
            UIColor.white.withAlphaComponent(0.95).setFill()
            let line = UIBezierPath()
            line.move(to: from)
            line.addLine(to: to)
            line.lineWidth = 4
            line.lineCapStyle = .round
            line.stroke()

            let dx = to.x - from.x
            let dy = to.y - from.y
            let length = max(1, hypot(dx, dy))
            let ux = dx / length
            let uy = dy / length
            let head: CGFloat = 12
            let left = CGPoint(x: to.x - ux * head - uy * 7, y: to.y - uy * head + ux * 7)
            let right = CGPoint(x: to.x - ux * head + uy * 7, y: to.y - uy * head - ux * 7)
            let triangle = UIBezierPath()
            triangle.move(to: to)
            triangle.addLine(to: left)
            triangle.addLine(to: right)
            triangle.close()
            triangle.fill()
        }
    }

    // MARK: - Barcode Scanner View (AVFoundation)

    /// A SwiftUI wrapper around AVCaptureSession for scanning barcodes.
    /// When `dismissOnScan` is false the session stays open so multiple
    /// products can be attached to one in-progress meal; the user dismisses
    /// with Done when finished.
    struct BarcodeScannerView: UIViewControllerRepresentable {
        @Environment(\.dismiss) var dismiss
        var dismissOnScan: Bool = true
        var onBarcodeScanned: (String) -> Void

        func makeUIViewController(context: Context) -> BarcodeScannerViewController {
            let vc = BarcodeScannerViewController()
            vc.dismissOnScan = dismissOnScan
            vc.onBarcodeScanned = { barcode in
                onBarcodeScanned(barcode)
                if dismissOnScan {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        dismiss()
                    }
                }
            }
            vc.onCancel = {
                dismiss()
            }
            return vc
        }

        func updateUIViewController(_: BarcodeScannerViewController, context _: Context) {}
    }

    class BarcodeScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onBarcodeScanned: ((String) -> Void)?
        var onCancel: (() -> Void)?
        var dismissOnScan: Bool = true

        private var captureSession: AVCaptureSession?
        private var previewLayer: AVCaptureVideoPreviewLayer?
        private weak var captureDevice: AVCaptureDevice?
        private weak var torchButton: UIButton?
        private weak var scanFrameView: UIView?
        private weak var instructionLabel: UILabel?
        private var hasScanned = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black

            let session = AVCaptureSession()

            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device)
            else {
                showError()
                return
            }
            captureDevice = device

            if session.canAddInput(input) {
                session.addInput(input)
            }

            let output = AVCaptureMetadataOutput()
            if session.canAddOutput(output) {
                session.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: .main)
                output.metadataObjectTypes = [.ean8, .ean13, .upce, .code128, .code39, .code93, .qr]
            }

            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.frame = view.layer.bounds
            preview.videoGravity = .resizeAspectFill
            view.layer.addSublayer(preview)
            previewLayer = preview

            captureSession = session

            // Cancel / Done button
            let cancelButton = UIButton(type: .system)
            let cancelTitle = dismissOnScan
                ? NSLocalizedString("Cancel", comment: "Cancel barcode scan")
                : NSLocalizedString("Done", comment: "Finish barcode scanning")
            cancelButton.setTitle(cancelTitle, for: .normal)
            cancelButton.setTitleColor(.white, for: .normal)
            cancelButton.titleLabel?.font = .boldSystemFont(ofSize: 17)
            cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
            cancelButton.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(cancelButton)
            NSLayoutConstraint.activate([
                cancelButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
                cancelButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20)
            ])

            // Torch / flashlight button (only if the device has a torch)
            if device.hasTorch {
                let torch = UIButton(type: .system)
                torch.tintColor = .white
                torch.setImage(UIImage(systemName: "bolt.slash.fill"), for: .normal)
                torch.translatesAutoresizingMaskIntoConstraints = false
                torch.addTarget(self, action: #selector(torchTapped), for: .touchUpInside)
                view.addSubview(torch)
                NSLayoutConstraint.activate([
                    torch.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
                    torch.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
                    torch.widthAnchor.constraint(equalToConstant: 32),
                    torch.heightAnchor.constraint(equalToConstant: 32)
                ])
                torchButton = torch
            }

            // Scan frame overlay
            let frameView = UIView()
            frameView.layer.borderColor = UIColor.systemBlue.cgColor
            frameView.layer.borderWidth = 2
            frameView.layer.cornerRadius = 12
            frameView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(frameView)
            scanFrameView = frameView
            NSLayoutConstraint.activate([
                frameView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                frameView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                frameView.widthAnchor.constraint(equalToConstant: 280),
                frameView.heightAnchor.constraint(equalToConstant: 140)
            ])

            // Instruction label
            let label = UILabel()
            label.text = dismissOnScan
                ? NSLocalizedString("Point at a barcode", comment: "Barcode scanner instruction")
                : NSLocalizedString("Scan products, then tap Done", comment: "Barcode scanner multi-scan instruction")
            label.textColor = .white
            label.font = .systemFont(ofSize: 15, weight: .medium)
            label.textAlignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(label)
            instructionLabel = label
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                label.topAnchor.constraint(equalTo: frameView.bottomAnchor, constant: 20)
            ])

            DispatchQueue.global(qos: .userInitiated).async {
                session.startRunning()
            }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            previewLayer?.frame = view.layer.bounds
        }

        @objc private func cancelTapped() {
            captureSession?.stopRunning()
            disableTorch()
            onCancel?()
        }

        @objc private func torchTapped() {
            guard let device = captureDevice, device.hasTorch else { return }
            do {
                try device.lockForConfiguration()
                if device.torchMode == .on {
                    device.torchMode = .off
                    torchButton?.setImage(UIImage(systemName: "bolt.slash.fill"), for: .normal)
                } else {
                    try device.setTorchModeOn(level: 1.0)
                    torchButton?.setImage(UIImage(systemName: "bolt.fill"), for: .normal)
                }
                device.unlockForConfiguration()
            } catch {
                // Silently ignore torch errors (e.g. device too hot, permission denied).
            }
        }

        private func disableTorch() {
            guard let device = captureDevice, device.hasTorch, device.torchMode == .on else { return }
            try? device.lockForConfiguration()
            device.torchMode = .off
            device.unlockForConfiguration()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            disableTorch()
        }

        func metadataOutput(
            _: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from _: AVCaptureConnection
        ) {
            guard !hasScanned,
                  let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let barcode = object.stringValue
            else { return }

            hasScanned = true

            // Haptic feedback
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.success)

            showScanSuccess()
            onBarcodeScanned?(barcode)

            if dismissOnScan {
                captureSession?.stopRunning()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                    self?.resetForNextScan()
                }
            }
        }

        private func showScanSuccess() {
            scanFrameView?.layer.borderColor = UIColor.systemGreen.cgColor
            scanFrameView?.layer.borderWidth = 4
            instructionLabel?.text = NSLocalizedString("Barcode scanned", comment: "Barcode scanner success")
            instructionLabel?.textColor = .systemGreen

            let check = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
            check.tintColor = .systemGreen
            check.contentMode = .scaleAspectFit
            check.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(check)
            NSLayoutConstraint.activate([
                check.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                check.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                check.widthAnchor.constraint(equalToConstant: 56),
                check.heightAnchor.constraint(equalToConstant: 56)
            ])
            check.transform = CGAffineTransform(scaleX: 0.75, y: 0.75)
            check.alpha = 0
            UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut]) {
                check.alpha = 1
                check.transform = .identity
            }
            check.tag = 9_401
        }

        private func resetForNextScan() {
            hasScanned = false
            scanFrameView?.layer.borderColor = UIColor.systemBlue.cgColor
            scanFrameView?.layer.borderWidth = 2
            instructionLabel?.text = NSLocalizedString("Scan products, then tap Done", comment: "Barcode scanner multi-scan instruction")
            instructionLabel?.textColor = .white
            view.viewWithTag(9_401)?.removeFromSuperview()
            if captureSession?.isRunning == false {
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    self?.captureSession?.startRunning()
                }
            }
        }

        private func showError() {
            let label = UILabel()
            label.text = NSLocalizedString("Camera not available", comment: "Camera error")
            label.textColor = .white
            label.textAlignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: view.centerYAnchor)
            ])
        }
    }
}
