@preconcurrency import AVFoundation
import CamCore
import CoreGraphics
import FermiumCore
import os
import VideoToolbox

/// Lists cameras and their formats. Listing needs no permission and doesn't turn a camera on.
enum Cameras {
    static func list() -> [CameraInfo] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera],
                                         mediaType: .video, position: .unspecified).devices
            // The one macOS prefers comes first, because Automatic uses it.
            .sorted { a, _ in a.uniqueID == AVCaptureDevice.default(for: .video)?.uniqueID }.map(info)
    }

    static func info(_ device: AVCaptureDevice) -> CameraInfo {
        CameraInfo(id: device.uniqueID, name: device.localizedName, formats: sorted(videoSizes(device), .video) + sorted(photoSizes(device), .photo))
    }

    private static func sorted(_ sizes: [CMVideoDimensions], _ kind: CaptureFormat.Kind) -> [CaptureFormat] {
        Set(sizes.filter { $0.width > 0 && $0.height > 0 }.map { CaptureFormat(kind: kind, width: Int($0.width), height: Int($0.height)) })
            .sorted { ($0.width * $0.height, $0.width) > ($1.width * $1.height, $1.width) }
    }

    static func videoSizes(_ d: AVCaptureDevice) -> [CMVideoDimensions] { d.formats.map { CMVideoFormatDescriptionGetDimensions($0.formatDescription) } }
    static func photoSizes(_ d: AVCaptureDevice) -> [CMVideoDimensions] { d.formats.flatMap(\.supportedMaxPhotoDimensions) }
}

/// The real camera. It is on only while a frame is being taken, plus `keepOn` seconds for fast timers.
final class CameraSource: NSObject, FrameSource, @unchecked Sendable {
    /// Exposure and white balance need a moment after the camera starts.
    private static let settle: TimeInterval = 1
    private static let timeout: TimeInterval = 12

    private let queue = DispatchQueue(label: "com.fermium.camtoapi.camera")
    /// Frames arrive on their own queue: stopping the session from the queue it delivers on can deadlock.
    private let frames = DispatchQueue(label: "com.fermium.camtoapi.frames")
    private let onActive: @Sendable (Bool) -> Void
    // Everything below is used on `queue` only.
    private var live: Live?
    private var pending: (id: UUID, keepOn: TimeInterval, reply: CheckedContinuation<CGImage, Error>)?
    private var off: DispatchWorkItem?

    private struct Live {
        var key: String
        var session: AVCaptureSession
        var photo: AVCapturePhotoOutput?
        var photoSize: CMVideoDimensions?
        var firstFrame: Date?
    }

    init(onActive: @escaping @Sendable (Bool) -> Void) { self.onActive = onActive }

    static func allowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .video)
        default: false
        }
    }

    func frame(_ request: FrameRequest) async throws -> CGImage {
        guard await Self.allowed() else { throw CaptureError.notAllowed }
        return try await withCheckedThrowingContinuation { reply in
            queue.async { self.begin(request, reply) }
        }
    }

    private func begin(_ request: FrameRequest, _ reply: CheckedContinuation<CGImage, Error>) {
        guard pending == nil else { reply.resume(throwing: CaptureError.busy); return }
        off?.cancel()
        let id = UUID()
        pending = (id, request.keepOn, reply)
        do {
            try open(request)
        } catch {
            finish(.failure(error as? CaptureError ?? .failed))
            return
        }
        queue.asyncAfter(deadline: .now() + Self.timeout) { [weak self] in
            if self?.pending?.id == id { self?.finish(.failure(.timedOut)) }
        }
        if live?.photo != nil { takePhoto(id, after: live?.firstFrame == nil ? Self.settle : 0) }
    }

    private func open(_ request: FrameRequest) throws {
        let device: AVCaptureDevice
        if let id = request.cameraID {
            guard let chosen = AVCaptureDevice(uniqueID: id), chosen.isConnected else { throw CaptureError.disconnected }
            device = chosen
        } else {
            guard let standard = AVCaptureDevice.default(for: .video) else { throw CaptureError.noCamera }
            device = standard
        }
        guard let format = request.format ?? Cameras.info(device).formats.first(where: { $0.kind == .video }) else { throw CaptureError.formatGone }
        let key = "\(device.uniqueID) \(format.id)"
        if let live, live.key == key, live.session.isRunning { return }
        close()

        let size = CMVideoDimensions(width: Int32(format.width), height: Int32(format.height))
        func same(_ d: CMVideoDimensions) -> Bool { d.width == size.width && d.height == size.height }
        let matching = device.formats.filter { f in
            format.kind == .video ? same(CMVideoFormatDescriptionGetDimensions(f.formatDescription)) : f.supportedMaxPhotoDimensions.contains(where: same)
        }
        guard let active = matching.max(by: { Self.rate($0) < Self.rate($1) }) else { throw CaptureError.formatGone }

        let session = AVCaptureSession()
        let input: AVCaptureDeviceInput
        do { input = try AVCaptureDeviceInput(device: device) } catch {
            throw (error as? AVError)?.code == .deviceInUseByAnotherApplication ? CaptureError.busy : CaptureError.failed
        }
        var photo: AVCapturePhotoOutput?
        session.beginConfiguration()
        guard session.canAddInput(input) else { throw CaptureError.failed }
        session.addInput(input)
        if format.kind == .photo {
            let output = AVCapturePhotoOutput()
            guard session.canAddOutput(output) else { throw CaptureError.failed }
            session.addOutput(output)
            photo = output
        } else {
            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                    kCVPixelBufferWidthKey as String: format.width, kCVPixelBufferHeightKey as String: format.height]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: frames)
            guard session.canAddOutput(output) else { throw CaptureError.failed }
            session.addOutput(output)
        }
        session.commitConfiguration()
        // Holding the lock across startRunning stops the session from picking its own format.
        do { try device.lockForConfiguration() } catch { throw CaptureError.busy }
        device.activeFormat = active
        if let photo, active.supportedMaxPhotoDimensions.contains(where: same) { photo.maxPhotoDimensions = size }
        live = Live(key: key, session: session, photo: photo, photoSize: format.kind == .photo ? size : nil)
        onActive(true)
        session.startRunning()
        device.unlockForConfiguration()
    }

    private static func rate(_ f: AVCaptureDevice.Format) -> Double {
        // Above 30 fps cameras trade light for speed.
        let best = f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
        return best <= 31 ? best : 30 / best
    }

    private func takePhoto(_ id: UUID, after delay: TimeInterval) {
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.pending?.id == id, let output = self.live?.photo else { return }
            let settings = AVCapturePhotoSettings()
            if let size = self.live?.photoSize, output.maxPhotoDimensions.width == size.width { settings.maxPhotoDimensions = size }
            self.live?.firstFrame = Date()
            output.capturePhoto(with: settings, delegate: self)
        }
    }

    private func finish(_ result: Result<CGImage, CaptureError>) {
        guard let p = pending else { return }
        pending = nil
        if case .success = result, p.keepOn > 0 {
            let work = DispatchWorkItem { [weak self] in self?.close() }
            off = work
            queue.asyncAfter(deadline: .now() + p.keepOn, execute: work)
        } else {
            close()
        }
        p.reply.resume(with: result.mapError { $0 })
    }

    private func close() {
        guard let l = live else { return }
        live = nil
        l.session.stopRunning()
        onActive(false)
    }

    func shutDown() { queue.sync { close() } }
}

extension CameraSource: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixels = CMSampleBufferGetImageBuffer(buffer) else { return }
        nonisolated(unsafe) let handed = pixels
        queue.async { self.received(handed) }
    }

    private func received(_ pixels: CVPixelBuffer) {
        guard live != nil else { return }
        let first = live?.firstFrame ?? Date()
        live?.firstFrame = first
        guard pending != nil, Date().timeIntervalSince(first) >= Self.settle else { return }
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image)
        finish(image.map { .success($0) } ?? .failure(.failed))
    }
}

extension CameraSource: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let image = error == nil ? photo.cgImageRepresentation() : nil
        queue.async { self.finish(image.map { .success($0) } ?? .failure(.failed)) }
    }
}
