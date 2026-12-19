import AVFoundation
import AVKit
import CoreMedia
import CoreVideo
import SwiftUI
import UIKit

// 懸浮資訊畫中畫（PiP）。
//
// 做法：AVSampleBufferDisplayLayer 自繪資訊畫面（模式／輪次／目前點／
// 總點數／剩餘時間），以 AVPictureInPictureController 的 sample-buffer
// content source 呈現（iOS 15+ API，部署目標 iOS 18）。
//   - 路線執行中且「懸浮資訊」開關開時 prepare()：啟用 audio session
//     （.playback + mixWithOthers，配合 project.yml 的 audio 背景模式）、
//     每秒產生一張資訊畫面 sample buffer。
//   - App 進入背景時 startPictureInPicture()（另開
//     canStartPictureInPictureAutomaticallyFromInline 作為系統自動路徑）；
//     回到前景、暫停、停止、完成或關閉開關時收起（AppState 依引擎狀態呼叫
//     stop()）。
//   - 使用者在 PiP 視窗按暫停會回呼 onSetPlaying(false)，由 AppState
//     暫停引擎，進而收起 PiP；使用者手動關閉 PiP 後，本次背景期間不再
//     自動重開。
// 未實機驗證：PiP 是否如預期在切到其他 App 時跳出，取決於系統畫中畫
// 設定（設定 → 一般 → 畫中畫 → 自動開始畫中畫）與背景執行是否被維持；
// 啟動失敗會透過 onError 回報，不假裝成功。

struct FloatingInfoSnapshot {
    var routeName: String
    var modeText: String
    var roundText: String
    var pointText: String
    var remainingText: String
    var isRunning: Bool
}

final class FloatingInfoPiPController: NSObject {
    /// 每秒產生畫面時讀取最新資訊（由 AppState 提供）。
    var snapshotProvider: (() -> FloatingInfoSnapshot)?
    /// PiP 視窗的播放／暫停操作（true = 播放，false = 暫停）。
    var onSetPlaying: ((Bool) -> Void)?
    /// PiP 啟動失敗時回報原因。
    var onError: ((String) -> Void)?

    private let displayLayer = AVSampleBufferDisplayLayer()
    private var pipController: AVPictureInPictureController?
    private var frameTimer: Timer?
    private var timebase: CMTimebase?
    private var observers: [NSObjectProtocol] = []
    private var isPrepared = false
    private var programmaticStop = false
    private var userClosedInBackground = false
    private var frameIndex: Int64 = 0

    var isPictureInPictureActive: Bool {
        pipController?.isPictureInPictureActive ?? false
    }

    override init() {
        super.init()
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor.black.cgColor
        // sample buffer 的 presentation time 以 host clock timebase 為準。
        var created: CMTimebase?
        if CMTimebaseCreateWithSourceClock(
            allocator: nil,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &created) == noErr, let created {
            CMTimebaseSetRate(created, rate: 1)
            timebase = created
            displayLayer.controlTimebase = created
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main) { [weak self] _ in
            self?.startPictureInPictureIfPrepared()
        })
        observers.append(center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main) { [weak self] _ in
            // 回到飛躍即收起；下次進背景可再自動開啟。
            self?.userClosedInBackground = false
            self?.stopPictureInPicture()
        })
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        frameTimer?.invalidate()
    }

    // MARK: - Host view（layer 需在 view hierarchy 內）

    func attach(to view: UIView) {
        if displayLayer.superlayer !== view.layer {
            displayLayer.removeFromSuperlayer()
            view.layer.addSublayer(displayLayer)
        }
        displayLayer.frame = view.bounds.isEmpty
            ? CGRect(x: 0, y: 0, width: 320, height: 180)
            : view.bounds
    }

    // MARK: - 啟用／收起

    /// 路線執行中且懸浮開關開時呼叫：準備畫面與 audio session，
    /// PiP 本身在 App 進背景時才跳出（已在背景則立即嘗試）。
    func prepare() {
        guard AVPictureInPictureController.isPictureInPictureSupported()
        else { return }
        activateAudioSession()
        setUpControllerIfNeeded()
        isPrepared = true
        startFrameTimer()
        enqueueFrame()
        if UIApplication.shared.applicationState == .background {
            startPictureInPictureIfPrepared()
        }
    }

    /// 暫停／停止／完成／關閉開關時呼叫：收起 PiP 並釋放 audio session。
    func stop() {
        isPrepared = false
        frameTimer?.invalidate()
        frameTimer = nil
        stopPictureInPicture()
        displayLayer.flushAndRemoveImage()
        deactivateAudioSession()
    }

    private func setUpControllerIfNeeded() {
        guard pipController == nil else { return }
        let contentSource = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer,
            playbackDelegate: self)
        let controller = AVPictureInPictureController(
            contentSource: contentSource)
        controller.delegate = self
        // 資訊畫面沒有可拖曳的時間軸。
        controller.requiresLinearPlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        pipController = controller
    }

    private func startPictureInPictureIfPrepared() {
        guard isPrepared, !userClosedInBackground,
              let pipController,
              !pipController.isPictureInPictureActive else { return }
        enqueueFrame()
        pipController.startPictureInPicture()
    }

    private func stopPictureInPicture() {
        guard let pipController,
              pipController.isPictureInPictureActive else { return }
        programmaticStop = true
        pipController.stopPictureInPicture()
    }

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default,
                                 options: [.mixWithOthers])
        try? session.setActive(true)
    }

    private func deactivateAudioSession() {
        try? AVAudioSession.sharedInstance()
            .setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - 畫面產生

    private func startFrameTimer() {
        guard frameTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.enqueueFrame()
        }
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
    }

    private func enqueueFrame() {
        guard isPrepared,
              let snapshot = snapshotProvider?(),
              let sampleBuffer = makeSampleBuffer(snapshot: snapshot)
        else { return }
        if displayLayer.status == .failed {
            displayLayer.flush()
        }
        displayLayer.enqueue(sampleBuffer)
    }

    private func makeSampleBuffer(
        snapshot: FloatingInfoSnapshot) -> CMSampleBuffer? {
        let width = 480
        let height = 270
        let attributes: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(
            nil, width, height, kCVPixelFormatType_32BGRA,
            attributes as CFDictionary, &pixelBuffer) == kCVReturnSuccess,
            let pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer),
            width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }

        // CGContext 原點在左下，翻轉後用 UIKit 座標畫文字。
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        UIColor(red: 0.05, green: 0.12, blue: 0.16, alpha: 1).setFill()
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let title = snapshot.routeName.isEmpty
            ? "飛躍懸浮資訊" : snapshot.routeName
        let lines: [(String, CGFloat, UIColor)] = [
            (title, 34, .white),
            ("模式：\(snapshot.modeText)"
                + (snapshot.isRunning ? "・執行中" : "・已暫停"),
             30, UIColor(white: 0.85, alpha: 1)),
            ("輪次：\(snapshot.roundText)", 30,
             UIColor(white: 0.85, alpha: 1)),
            ("目前點：\(snapshot.pointText)", 30,
             UIColor(white: 0.85, alpha: 1)),
            ("剩餘時間：\(snapshot.remainingText)", 30,
             UIColor(red: 1, green: 0.65, blue: 0.2, alpha: 1)),
        ]
        var y: CGFloat = 24
        for (index, line) in lines.enumerated() {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(
                    ofSize: line.1,
                    weight: index == 0 ? .bold : .regular),
                .foregroundColor: line.2,
            ]
            (line.0 as NSString).draw(
                at: CGPoint(x: 28, y: y), withAttributes: attributes)
            y += line.1 + 14
        }
        UIGraphicsPopContext()

        var formatDescription: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: nil, imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription) == noErr,
            let formatDescription else { return nil }

        frameIndex += 1
        let presentationTime = timebase.map { CMTimebaseGetTime($0) }
            ?? CMTime(value: frameIndex, timescale: 1)
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 1),
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateForImageBuffer(
            allocator: nil, imageBuffer: pixelBuffer, dataReady: true,
            makeDataReadyCallback: nil, refcon: nil,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer) == noErr,
            let sampleBuffer else { return nil }

        // 立即顯示，不要等 timebase 走到 presentation time。
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer, createIfNecessary: true),
            CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(
                CFArrayGetValueAtIndex(attachments, 0),
                to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(
                    kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sampleBuffer
    }
}

// MARK: - AVPictureInPictureControllerDelegate

extension FloatingInfoPiPController:
    AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        enqueueFrame()
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error) {
        onError?("懸浮資訊啟動失敗：\(error.localizedDescription)")
    }

    func pictureInPictureControllerWillStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        if !programmaticStop {
            // 使用者手動關閉：本次背景期間不再自動重開。
            userClosedInBackground = true
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        programmaticStop = false
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler
        completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }
}

// MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

extension FloatingInfoPiPController:
    AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.onSetPlaying?(playing)
        }
    }

    func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController)
        -> CMTimeRange {
        // 即時資訊畫面，沒有固定長度。
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController) -> Bool {
        !(snapshotProvider?().isRunning ?? false)
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}

// MARK: - Host view

/// 把 PiP 的 display layer 放進 view hierarchy（RootView 放在主畫面
/// 後方、被地圖蓋住，不改變主畫面外觀；layer 尺寸維持 16:9）。
struct FloatingPiPHostView: UIViewRepresentable {
    let controller: FloatingInfoPiPController

    func makeUIView(context: Context) -> UIView {
        let view = PiPHostUIView()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        view.onLayout = { [weak controller, weak view] in
            guard let controller, let view else { return }
            controller.attach(to: view)
        }
        controller.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        controller.attach(to: uiView)
    }
}

private final class PiPHostUIView: UIView {
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}
