import Foundation
import CoreLocation
import Combine

// 路線引擎：座標序列產生 + 播放狀態機。
// 模式行為（依原版畫面與設定文字重建；細節參數為合理預設，非逐項驗證）：
//   單點：定位到單一座標後停留。
//   編輯：沿使用者編輯的點連續移動（直線插值）。
//   種花：依 FlowerSettingsView 的每輪設定逐輪執行（見 playFlower）。
//   跳躍：逐點瞬移，每點停留等待秒數（原版預設移動前 1 秒、到點後 3 秒，
//         資訊卡顯示「跳躍設定・30 m」為跳躍半徑設定）。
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

    // 種花每輪執行階段（逐點：到點後等待 → 繞圈 → 離開前等待 → 前往下一點）。
    private enum FlowerPhase {
        case waitingAfter       // 到點後等待
        case enteringCircle     // 走到繞圈半徑的起點（中心正北方）
        case circling           // 依半徑／圈數繞圈
        case waitingBefore      // 離開前等待
        case travelingToPoint   // 前往 currentIndex 指向的點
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
    // 路徑開始方式設「詢問」且已有進度時，start() 先不播放、改由
    // RootView 跳出選擇（重新開始／接續／取消）。
    @Published private(set) var pendingStartChoice = false

    // 設定（原版設定畫面對應項目）
    @Published var jumpWaitBeforeSeconds: Int = 1
    @Published var jumpWaitAfterSeconds: Int = 3
    @Published var jumpRadiusMeters: Double = 30
    @Published var jumpReverse: Bool = false
    @Published var flowerLoops: Int = 1          // 0 = 無限循環

    // 種花每輪設定（FlowerSettingsView 存入 UserDefaults
    // "flower.roundsJSON"；載入路線／開始播放時重新讀取）。
    @Published private(set) var flowerRounds: [FlowerRound] = [FlowerRound()]
    @Published private(set) var flowerRoundIndex: Int = 0
    // 每輪實際開始時間（第 i 輪開始執行時記錄，供主畫面顯示）。
    @Published private(set) var flowerRoundStartedAt: [Date] = []

    var onLocationUpdate: ((CoordinatePoint) -> Void)?

    private var playTask: Task<Void, Never>?
    private var completedLoops = 0
    // 連續移動模式的段內進度（公尺）
    private var segmentProgressMeters: Double = 0
    // 種花執行進度（暫停／接續時保留，不重跑目前點已完成的部分）
    private var flowerPhase: FlowerPhase = .waitingAfter
    private var flowerWaitRemainingSeconds: Double?
    private var flowerCircleProgressMeters: Double = 0
    // 「繞行一圈」等內部產生的種花路線不套用每輪設定（點已是圓周序列，
    // 再逐點繞圈會重複）；改用一輪直線、零等待。
    private var applyFlowerRoundSettings = true

    init() {
        refreshFlowerRounds()
    }

    var isRunning: Bool { state == .running }
    var pointCount: Int { points.count }

    // 是否已有可接續的進度（路徑開始方式判斷用）。
    var hasProgress: Bool {
        state == .paused || currentIndex > 0 || flowerRoundIndex > 0
            || segmentProgressMeters > 0
            || flowerPhase != .waitingAfter
            || flowerCircleProgressMeters > 0
            || flowerWaitRemainingSeconds != nil
    }

    // 目前輪次文字（懸浮資訊／資訊卡用）。非種花模式回傳「—」。
    var currentRoundText: String {
        guard mode == .flower else { return "—" }
        let total = flowerLoops == 0 ? "∞" : "\(max(flowerRounds.count, 1))"
        return "第 \(flowerRoundIndex + 1) / \(total) 輪"
    }

    var progressText: String {
        guard !points.isEmpty else { return "尚未載入路線" }
        let label = mode == .jump ? "跳躍點" : "進度"
        return "\(label) \(min(currentIndex + 1, points.count)) / \(points.count)"
            + "・剩 \(remainingText)"
    }

    var remainingSeconds: Double {
        guard !points.isEmpty else { return 0 }
        switch mode {
        case .jump:
            guard points.count > 1 else { return 0 }
            let perPoint = Double(jumpWaitBeforeSeconds + jumpWaitAfterSeconds)
            return Double(max(points.count - currentIndex - 1, 0)) * perPoint
        case .single:
            return 0
        case .flower:
            return flowerRemainingSeconds
        case .edit:
            guard points.count > 1 else { return 0 }
            return remainingDistanceMeters / metersPerSecond
        }
    }

    var remainingText: String {
        let seconds = Int(remainingSeconds.rounded())
        if seconds < 60 { return "\(seconds) 秒" }
        if seconds < 3600 { return "\(seconds / 60) 分" }
        return "\(seconds / 3600) 小時 \(seconds % 3600 / 60) 分"
    }

    private var metersPerSecond: Double {
        max(speedKmh, 1) * 1000 / 3600
    }

    private var remainingDistanceMeters: Double {
        guard points.count > 1, currentIndex < points.count - 1 else { return 0 }
        var total = -segmentProgressMeters
        for i in currentIndex..<(points.count - 1) {
            total += points[i].distance(to: points[i + 1])
        }
        return max(total, 0)
    }

    // MARK: - 種花每輪設定

    // 讀取 FlowerSettingsView 存的每輪設定；無存檔或解碼失敗用預設一輪。
    // 輪數同步到 flowerLoops（0 = 無限循環時保留，輪次參數循環套用）。
    func refreshFlowerRounds() {
        guard applyFlowerRoundSettings else { return }
        if let json = UserDefaults.standard.string(
                forKey: "flower.roundsJSON"),
           let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(
                [FlowerRound].self, from: data),
           !decoded.isEmpty {
            flowerRounds = decoded
        } else {
            flowerRounds = [FlowerRound()]
        }
        if flowerLoops != 0 {
            flowerLoops = flowerRounds.count
        }
        flowerRoundIndex = min(flowerRoundIndex,
                               max(flowerRounds.count - 1, 0))
    }

    // 第 roundIndex 輪（0 起）套用的參數；無限循環時循環取用。
    private func flowerRoundParameters(at roundIndex: Int) -> FlowerRound {
        guard !flowerRounds.isEmpty else { return FlowerRound() }
        return flowerRounds[roundIndex % flowerRounds.count]
    }

    // 估計一輪所需秒數：點間移動 + 每點（到點後等待 + 繞圈 + 離開前等待）。
    // 繞圈含走到圓周的半徑距離；includeReturn 另加最後一點回到第一點
    // 的移動（下一輪開始前的路程）。走法「直線」不繞圈、圈數不計。
    func estimatedFlowerRoundSeconds(roundIndex: Int,
                                     includeReturn: Bool) -> Double {
        guard !points.isEmpty else { return 0 }
        let round = flowerRoundParameters(at: roundIndex)
        var travelMeters = 0.0
        if points.count > 1 {
            for i in 0..<(points.count - 1) {
                travelMeters += points[i].distance(to: points[i + 1])
            }
            if includeReturn, let first = points.first, let last = points.last {
                travelMeters += last.distance(to: first)
            }
        }
        var perPointSeconds = Double(round.waitBeforeSeconds
                                     + round.waitAfterSeconds)
        if round.style == "繞圈" {
            let circleMeters = round.radiusMeters
                + round.laps * 2 * .pi * round.radiusMeters
            perPointSeconds += circleMeters / metersPerSecond
        }
        return travelMeters / metersPerSecond
            + Double(points.count) * perPointSeconds
    }

    // 第 index 輪（0 起）的開始時間：已開始的輪次回傳實際記錄時間；
    // 未開始的以「目前輪次實際開始時間 + 後續各輪估計秒數」推算；
    // 尚未開始播放時以「若現在開始」估算。超出總輪數回傳 nil。
    // 主畫面（MapHomeView 種花控制卡）接線方式：
    //   Text("第 \(index + 1) 輪開始時間 \(engine.flowerRoundStartText(index: index))")
    func flowerRoundStartDate(index: Int) -> Date? {
        guard index >= 0 else { return nil }
        if flowerLoops != 0, index >= max(flowerRounds.count, 1) {
            return nil
        }
        if index < flowerRoundStartedAt.count {
            return flowerRoundStartedAt[index]
        }
        var date: Date
        var fromRound: Int
        if let lastActual = flowerRoundStartedAt.last {
            date = lastActual
            fromRound = flowerRoundStartedAt.count - 1
        } else {
            date = Date()
            fromRound = 0
            if index == 0 { return date }
        }
        for round in fromRound..<index {
            date = date.addingTimeInterval(
                estimatedFlowerRoundSeconds(roundIndex: round,
                                            includeReturn: true))
        }
        return date
    }

    func flowerRoundStartText(index: Int) -> String {
        guard let date = flowerRoundStartDate(index: index) else {
            return "--:--:--"
        }
        return Self.clockFormatter.string(from: date)
    }

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    // 種花剩餘秒數估計：目前輪次未走完的部分 + 後續輪次。
    // 無限循環（flowerLoops == 0）只估目前輪次。
    private var flowerRemainingSeconds: Double {
        guard state != .finished, !points.isEmpty else { return 0 }
        let round = flowerRoundParameters(at: flowerRoundIndex)
        var seconds = 0.0
        if currentIndex < points.count - 1 {
            for i in currentIndex..<(points.count - 1) {
                seconds += points[i].distance(to: points[i + 1])
                    / metersPerSecond
            }
        }
        let remainingPoints = points.count - currentIndex
        var perPointSeconds = Double(round.waitBeforeSeconds
                                     + round.waitAfterSeconds)
        if round.style == "繞圈" {
            let circleMeters = round.radiusMeters
                + round.laps * 2 * .pi * round.radiusMeters
            perPointSeconds += circleMeters / metersPerSecond
        }
        seconds += Double(remainingPoints) * perPointSeconds
        if let waitRemaining = flowerWaitRemainingSeconds {
            let fullWait = flowerPhase == .waitingAfter
                ? Double(round.waitAfterSeconds)
                : Double(round.waitBeforeSeconds)
            seconds -= max(fullWait - waitRemaining, 0)
        }
        if flowerPhase == .circling {
            seconds -= flowerCircleProgressMeters / metersPerSecond
        }
        if flowerLoops != 0 {
            let totalRounds = max(flowerRounds.count, 1)
            if flowerRoundIndex + 1 < totalRounds {
                if let first = points.first, let last = points.last,
                   points.count > 1 {
                    seconds += last.distance(to: first) / metersPerSecond
                }
                for next in (flowerRoundIndex + 1)..<totalRounds {
                    seconds += estimatedFlowerRoundSeconds(
                        roundIndex: next,
                        includeReturn: next < totalRounds - 1)
                }
            }
        }
        return max(seconds, 0)
    }

    // MARK: - 載入與編輯

    func load(points newPoints: [CoordinatePoint], name: String, mode newMode: RouteMode? = nil) {
        loadInternal(points: newPoints, name: name, mode: newMode,
                     applyFlowerSettings: true)
    }

    private func loadInternal(points newPoints: [CoordinatePoint],
                              name: String, mode newMode: RouteMode?,
                              applyFlowerSettings: Bool) {
        stop()
        applyFlowerRoundSettings = applyFlowerSettings
        points = newPoints
        routeName = name
        if let newMode { mode = newMode }
        resetProgress()
        currentPosition = newPoints.first
        if mode == .flower { refreshFlowerRounds() }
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
        resetProgress()
        currentPosition = nil
        state = .idle
    }

    // 進度歸零（重新開始／載入新路線）；不改變播放狀態本身。
    func resetProgress() {
        currentIndex = 0
        completedLoops = 0
        segmentProgressMeters = 0
        flowerRoundIndex = 0
        flowerPhase = .waitingAfter
        flowerWaitRemainingSeconds = nil
        flowerCircleProgressMeters = 0
        flowerRoundStartedAt = []
        currentPosition = points.first
    }

    // MARK: - 序列產生

    // 單圈圓周座標序列（剪貼簿動作「繞行一圈」用）：中心點 +
    // 圓周等距取點，點距約 25 公尺，至少 12 點。
    static func circlePoints(center: CoordinatePoint,
                             radiusMeters: Double) -> [CoordinatePoint] {
        guard radiusMeters > 0 else { return [center] }
        var result: [CoordinatePoint] = [center]
        let metersPerDegreeLat = 111_320.0
        let metersPerDegreeLng = 111_320.0 * cos(center.latitude * .pi / 180)
        let count = max(12, Int(2 * .pi * radiusMeters / 25))
        for i in 0..<count {
            let angle = 2 * .pi * Double(i) / Double(count)
            result.append(CoordinatePoint(
                latitude: center.latitude
                    + radiusMeters * cos(angle) / metersPerDegreeLat,
                longitude: center.longitude
                    + radiusMeters * sin(angle) / metersPerDegreeLng))
        }
        return result
    }

    // 繞行一圈：以指定點為中心的小圓（剪貼簿動作「繞行一圈」）。
    // 點序列本身已是圓周，不再套用種花每輪的逐點繞圈／等待。
    func loadCircleAround(_ center: CoordinatePoint, radiusMeters: Double = 40) {
        loadInternal(points: Self.circlePoints(center: center,
                                               radiusMeters: radiusMeters),
                     name: "繞行一圈", mode: .flower,
                     applyFlowerSettings: false)
        flowerRounds = [FlowerRound(style: "直線", radiusMeters: radiusMeters,
                                    laps: 1, waitBeforeSeconds: 0,
                                    waitAfterSeconds: 0)]
        flowerLoops = 1
    }

    // MARK: - 播放控制

    // 路徑開始方式（設定 → 路徑與提醒，@AppStorage "route.startMode"）：
    // 已有進度時「重新開始」歸零重跑、「接續」從進度繼續、「詢問」
    // 先設 pendingStartChoice 由 RootView 跳出選擇。無進度或已完成
    // 直接開始（已完成歸零重跑）。
    func start() {
        guard !points.isEmpty, state != .running else { return }
        if state == .finished {
            resetProgress()
            beginPlayback()
            return
        }
        guard hasProgress else {
            beginPlayback()
            return
        }
        switch BehaviorSettings.routeStartMode {
        case "重新開始":
            resetProgress()
            beginPlayback()
        case "接續":
            beginPlayback()
        default:
            pendingStartChoice = true
        }
    }

    func startFromBeginning() {
        pendingStartChoice = false
        guard !points.isEmpty, state != .running else { return }
        resetProgress()
        beginPlayback()
    }

    func startContinuing() {
        pendingStartChoice = false
        guard !points.isEmpty, state != .running else { return }
        beginPlayback()
    }

    func cancelPendingStartChoice() {
        pendingStartChoice = false
    }

    private func beginPlayback() {
        // 暫停接續時不重讀每輪設定，避免輪數中途改變對不上進度；
        // 新開始（ready／finished 歸零後）才套用最新設定。
        if state != .paused, mode == .flower {
            refreshFlowerRounds()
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
        pendingStartChoice = false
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
        // 種花跳點後視為已到達該點，下次開始從到點後等待接續。
        flowerPhase = .waitingAfter
        flowerWaitRemainingSeconds = nil
        flowerCircleProgressMeters = 0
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
        case .flower:
            await playFlower()
        case .edit:
            await playContinuous()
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

    // 種花：逐輪套用每輪設定。每一輪依序走過所有點，每點：
    // 到點後等待 →（走法「繞圈」時走到半徑圓周並繞 laps 圈；
    // 「直線」不繞圈）→ 離開前等待 → 直線前往下一點。
    // 輪次結束後回到第一點開始下一輪；總輪數 = 每輪設定筆數
    // （flowerLoops == 0 時無限循環、參數循環套用）。
    // 每輪參數的確切原版語意未驗證，以上為依設定名稱的合理還原。
    private func playFlower() async {
        guard !points.isEmpty else {
            state = .finished
            return
        }
        if let currentPosition { emit(currentPosition) }
        let tickSeconds = 0.25
        while !Task.isCancelled {
            guard points.indices.contains(currentIndex) else { return }
            let round = flowerRoundParameters(at: flowerRoundIndex)
            let center = points[currentIndex]
            switch flowerPhase {
            case .waitingAfter:
                markFlowerRoundStartedIfNeeded()
                if await waitTick(fullSeconds: round.waitAfterSeconds,
                                  tickSeconds: tickSeconds) {
                    flowerPhase = round.style == "繞圈"
                        ? .enteringCircle : .waitingBefore
                }
            case .enteringCircle:
                let start = circlePoint(center: center,
                                        radiusMeters: round.radiusMeters,
                                        angle: 0)
                if moveStep(toward: start, tickSeconds: tickSeconds) {
                    flowerCircleProgressMeters = 0
                    flowerPhase = .circling
                }
                await sleepTick(tickSeconds)
            case .circling:
                let totalArc = round.laps * 2 * .pi * round.radiusMeters
                if flowerCircleProgressMeters >= totalArc {
                    flowerPhase = .waitingBefore
                } else {
                    flowerCircleProgressMeters += metersPerSecond * tickSeconds
                    let angle = flowerCircleProgressMeters
                        / max(round.radiusMeters, 0.01)
                    emit(circlePoint(center: center,
                                     radiusMeters: round.radiusMeters,
                                     angle: angle))
                    await sleepTick(tickSeconds)
                }
            case .waitingBefore:
                if await waitTick(fullSeconds: round.waitBeforeSeconds,
                                  tickSeconds: tickSeconds) {
                    if advanceFlowerPointOrRound() {
                        return // 全部輪次完成
                    }
                }
            case .travelingToPoint:
                if moveStep(toward: center, tickSeconds: tickSeconds) {
                    emit(center)
                    flowerPhase = .waitingAfter
                }
                await sleepTick(tickSeconds)
            }
        }
    }

    // 等待一個 tick；回傳 true 表示等待已完成。暫停取消時保留剩餘秒數，
    // 接續後從剩餘時間繼續等。
    private func waitTick(fullSeconds: Int,
                          tickSeconds: Double) async -> Bool {
        if flowerWaitRemainingSeconds == nil {
            flowerWaitRemainingSeconds = Double(fullSeconds)
        }
        guard let remaining = flowerWaitRemainingSeconds, remaining > 0
        else {
            flowerWaitRemainingSeconds = nil
            return true
        }
        await sleepTick(tickSeconds)
        if Task.isCancelled { return false }
        flowerWaitRemainingSeconds = remaining - tickSeconds
        if flowerWaitRemainingSeconds ?? 0 <= 0 {
            flowerWaitRemainingSeconds = nil
            return true
        }
        return false
    }

    private func sleepTick(_ tickSeconds: Double) async {
        try? await Task.sleep(
            nanoseconds: UInt64(tickSeconds * 1_000_000_000))
    }

    // 朝目標移動一個 tick 的距離；到達回傳 true 並 emit 目標點。
    private func moveStep(toward target: CoordinatePoint,
                          tickSeconds: Double) -> Bool {
        guard let from = currentPosition else {
            emit(target)
            return true
        }
        let distance = from.distance(to: target)
        let step = metersPerSecond * tickSeconds
        if distance <= step {
            emit(target)
            return true
        }
        let fraction = step / distance
        emit(CoordinatePoint(
            latitude: from.latitude
                + (target.latitude - from.latitude) * fraction,
            longitude: from.longitude
                + (target.longitude - from.longitude) * fraction))
        return false
    }

    // 圓周上的點：angle 0 = 中心正北方，角度增加順時針（地圖視角）。
    private func circlePoint(center: CoordinatePoint,
                             radiusMeters: Double,
                             angle: Double) -> CoordinatePoint {
        let metersPerDegreeLat = 111_320.0
        let metersPerDegreeLng = 111_320.0
            * cos(center.latitude * .pi / 180)
        return CoordinatePoint(
            latitude: center.latitude
                + radiusMeters * cos(angle) / metersPerDegreeLat,
            longitude: center.longitude
                + radiusMeters * sin(angle) / metersPerDegreeLng)
    }

    private func markFlowerRoundStartedIfNeeded() {
        guard currentIndex == 0,
              flowerRoundStartedAt.count == flowerRoundIndex else { return }
        flowerRoundStartedAt.append(Date())
    }

    // 目前點完成後前往下一點／下一輪；全部完成回傳 true。
    private func advanceFlowerPointOrRound() -> Bool {
        if currentIndex < points.count - 1 {
            currentIndex += 1
            flowerPhase = .travelingToPoint
            return false
        }
        flowerRoundIndex += 1
        if flowerLoops != 0, flowerRoundIndex >= max(flowerRounds.count, 1) {
            // 停在目前位置（繞圈結束處），不瞬移回最後一點中心；
            // 輪次顯示停在最後一輪，不出現「第 3 / 2 輪」。
            flowerRoundIndex = max(flowerRounds.count, 1) - 1
            state = .finished
            return true
        }
        currentIndex = 0
        flowerPhase = .travelingToPoint
        return false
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
                if completedLoops >= 1 {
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
            let step = metersPerSecond * tickSeconds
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
            await sleepTick(tickSeconds)
        }
    }
}
