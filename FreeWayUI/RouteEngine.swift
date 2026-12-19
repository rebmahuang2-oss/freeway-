import Foundation
import CoreLocation
import Combine

// 路線引擎：座標序列產生 + 播放狀態機。
// 模式行為（依原版畫面與設定文字重建；細節參數為合理預設，非逐項驗證）：
//   單點：定位到單一座標後停留。
//   編輯：沿使用者編輯的點連續移動（直線插值）。
//   種花：沿路線連續移動，可設定循環次數（0 = 無限，依原版設定 0...999）。
//   跳躍：逐點瞬移，每點停留等待秒數（原版預設移動前 1 秒、到點後 3 秒，
//         資訊卡顯示「跳躍設定・30 m」為跳躍半徑設定）。
//   同心圓：以中心點產生多圈圓形座標序列後連續移動。
//   排程：依時間表在指定時刻載入並開始對應路線（見 ScheduleEntry）。
// 引擎只負責算出「現在應該在哪」並透過 onLocationUpdate 通知定位模擬層；
// 真正把座標送進系統定位服務的是 LocationSimulator。
@MainActor
final class RouteEngine: ObservableObject {
    enum PlaybackState: Equatable {
        case idle        // 未載入或已清除
        case ready       // 已載入、未開始
        case running
        case paused
        case finished
    }

    @Published var mode: RouteMode = .jump
    @Published var points: [CoordinatePoint] = []
    @Published var routeName: String = ""
    @Published private(set) var state: PlaybackState = .idle
    @Published private(set) var currentIndex: Int = 0
    @Published private(set) var currentPosition: CoordinatePoint?
    @Published var speedKmh: Double = 50 {
        didSet { speedKmh = min(max(speedKmh, 1), 300) }
    }

    // 設定（原版設定畫面對應項目）
    @Published var jumpWaitBeforeSeconds: Int = 1
    @Published var jumpWaitAfterSeconds: Int = 3
    @Published var jumpRadiusMeters: Double = 30
    @Published var jumpReverse: Bool = false
    @Published var flowerLoops: Int = 1          // 0 = 無限循環
    @Published var concentricRadiusMeters: Double = 100
    @Published var concentricRings: Int = 3

    var onLocationUpdate: ((CoordinatePoint) -> Void)?

    private var playTask: Task<Void, Never>?
    private var completedLoops = 0
    // 連續移動模式的段內進度（公尺）
    private var segmentProgressMeters: Double = 0

    var isRunning: Bool { state == .running }
    var pointCount: Int { points.count }

    var progressText: String {
        guard !points.isEmpty else { return "尚未載入路線" }
        let label = mode == .jump ? "跳躍點" : "進度"
        return "\(label) \(min(currentIndex + 1, points.count)) / \(points.count)"
            + "・剩 \(remainingText)"
    }

    var remainingSeconds: Double {
        guard points.count > 1 else { return 0 }
        switch mode {
        case .jump:
            let perPoint = Double(jumpWaitBeforeSeconds + jumpWaitAfterSeconds)
            return Double(max(points.count - currentIndex - 1, 0)) * perPoint
        case .single, .schedule:
            return 0
        case .edit, .flower, .concentric:
            let remaining = remainingDistanceMeters
            let metersPerSecond = max(speedKmh, 1) * 1000 / 3600
            return remaining / metersPerSecond
        }
    }

    var remainingText: String {
        let seconds = Int(remainingSeconds.rounded())
        if seconds < 60 { return "\(seconds) 秒" }
        if seconds < 3600 { return "\(seconds / 60) 分" }
        return "\(seconds / 3600) 小時 \(seconds % 3600 / 60) 分"
    }

    private var remainingDistanceMeters: Double {
        guard points.count > 1, currentIndex < points.count - 1 else { return 0 }
        var total = -segmentProgressMeters
        for i in currentIndex..<(points.count - 1) {
            total += points[i].distance(to: points[i + 1])
        }
        return max(total, 0)
    }

    // MARK: - 載入與編輯

    func load(points newPoints: [CoordinatePoint], name: String, mode newMode: RouteMode? = nil) {
        stop()
        points = newPoints
        routeName = name
        if let newMode { mode = newMode }
        currentIndex = 0
        completedLoops = 0
        segmentProgressMeters = 0
        currentPosition = newPoints.first
        state = newPoints.isEmpty ? .idle : .ready
    }

    func appendPoint(_ point: CoordinatePoint) {
        points.append(point)
        if state == .idle { state = .ready }
        if currentPosition == nil { currentPosition = point }
    }

    func removeLastPoint() {
        guard !points.isEmpty else { return }
        // 播放中刪點會讓 playJump 的索引陣列越界，先停。
        if state == .running { stop() }
        points.removeLast()
        currentIndex = min(currentIndex, max(points.count - 1, 0))
        if points.isEmpty { clear() }
    }

    func clear() {
        stop()
        points = []
        routeName = ""
        currentIndex = 0
        currentPosition = nil
        state = .idle
    }

    // MARK: - 序列產生

    // 同心圓：由內而外每圈等距取點，圈距 = 半徑 / 圈數。
    static func concentricPoints(center: CoordinatePoint,
                                 radiusMeters: Double,
                                 rings: Int) -> [CoordinatePoint] {
        guard rings > 0, radiusMeters > 0 else { return [center] }
        var result: [CoordinatePoint] = [center]
        let metersPerDegreeLat = 111_320.0
        let metersPerDegreeLng = 111_320.0 * cos(center.latitude * .pi / 180)
        for ring in 1...rings {
            let r = radiusMeters * Double(ring) / Double(rings)
            // 點距約 25 公尺，至少 12 點
            let count = max(12, Int(2 * .pi * r / 25))
            for i in 0..<count {
                let angle = 2 * .pi * Double(i) / Double(count)
                result.append(CoordinatePoint(
                    latitude: center.latitude + r * cos(angle) / metersPerDegreeLat,
                    longitude: center.longitude + r * sin(angle) / metersPerDegreeLng))
            }
        }
        return result
    }

    func loadConcentric(center: CoordinatePoint) {
        load(points: Self.concentricPoints(center: center,
                                           radiusMeters: concentricRadiusMeters,
                                           rings: concentricRings),
             name: "同心圓", mode: .concentric)
    }

    // 繞行一圈：以指定點為中心的小圓（剪貼簿動作「繞行一圈」）。
    func loadCircleAround(_ center: CoordinatePoint, radiusMeters: Double = 40) {
        load(points: Self.concentricPoints(center: center,
                                           radiusMeters: radiusMeters, rings: 1),
             name: "繞行一圈", mode: .flower)
    }

    // MARK: - 播放控制

    func start() {
        guard !points.isEmpty, state != .running else { return }
        if state == .finished {
            currentIndex = 0
            completedLoops = 0
            segmentProgressMeters = 0
        }
        state = .running
        playTask?.cancel()
        playTask = Task { [weak self] in
            await self?.playLoop()
        }
    }

    func pause() {
        guard state == .running else { return }
        state = .paused
        playTask?.cancel()
        playTask = nil
    }

    func togglePlayPause() {
        if state == .running { pause() } else { start() }
    }

    func stop() {
        playTask?.cancel()
        playTask = nil
        if state == .running || state == .paused {
            state = points.isEmpty ? .idle : .ready
        }
    }

    func previousPoint() { seek(to: currentIndex - 1) }
    func nextPoint() { seek(to: currentIndex + 1) }

    func seek(to index: Int) {
        guard !points.isEmpty else { return }
        currentIndex = min(max(index, 0), points.count - 1)
        segmentProgressMeters = 0
        emit(points[currentIndex])
    }

    private func emit(_ point: CoordinatePoint) {
        currentPosition = point
        onLocationUpdate?(point)
    }

    private func playLoop() async {
        switch mode {
        case .single:
            if let first = points.first { emit(first) }
            state = .finished
        case .jump:
            await playJump()
        case .edit, .flower, .concentric:
            await playContinuous()
        case .schedule:
            // 排程本身不直接播放；由 AppState 依時間載入路線後切換模式播放。
            state = .ready
        }
    }

    private func playJump() async {
        let order: [Int] = jumpReverse
            ? Array((0..<points.count).reversed())
            : Array(0..<points.count)
        // 從目前進度接續
        let startPosition = order.firstIndex(of: currentIndex) ?? 0
        for position in startPosition..<order.count {
            if Task.isCancelled { return }
            currentIndex = order[position]
            if jumpWaitBeforeSeconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(jumpWaitBeforeSeconds) * 1_000_000_000)
            }
            if Task.isCancelled { return }
            guard points.indices.contains(currentIndex) else { return }
            emit(points[currentIndex])
            if jumpWaitAfterSeconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(jumpWaitAfterSeconds) * 1_000_000_000)
            }
        }
        if !Task.isCancelled { state = .finished }
    }

    private func playContinuous() async {
        guard points.count > 1 else {
            if let first = points.first { emit(first) }
            state = .finished
            return
        }
        let tickSeconds = 0.25
        while !Task.isCancelled {
            if currentIndex >= points.count - 1 {
                completedLoops += 1
                let totalLoops = (mode == .flower) ? flowerLoops : 1
                if totalLoops != 0 && completedLoops >= totalLoops {
                    emit(points[points.count - 1])
                    state = .finished
                    return
                }
                currentIndex = 0
                segmentProgressMeters = 0
            }
            let from = points[currentIndex]
            let to = points[currentIndex + 1]
            let segmentLength = from.distance(to: to)
            let step = max(speedKmh, 1) * 1000 / 3600 * tickSeconds
            segmentProgressMeters += step
            if segmentLength <= 0 || segmentProgressMeters >= segmentLength {
                currentIndex += 1
                segmentProgressMeters = 0
                emit(points[currentIndex])
            } else {
                let fraction = segmentProgressMeters / segmentLength
                emit(CoordinatePoint(
                    latitude: from.latitude + (to.latitude - from.latitude) * fraction,
                    longitude: from.longitude + (to.longitude - from.longitude) * fraction))
            }
            try? await Task.sleep(nanoseconds: UInt64(tickSeconds * 1_000_000_000))
        }
    }
}
