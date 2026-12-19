import Foundation
import Combine
import UIKit

// 中央狀態：把路線引擎、路線庫、配對、定位模擬、剪貼簿偵測接在一起。
@MainActor
final class AppState: ObservableObject {
    let engine = RouteEngine()
    let store = RouteStore()
    let pairing = PairingStore()
    let simulator = LocationSimulator()

    @Published var statusMessage: String?
    @Published var pendingClipboard: ClipboardDetection?
    @Published var selectedTab: Int = 0

    private var cancellables: Set<AnyCancellable> = []
    private var scheduleTimer: Timer?
    private var lastScheduleMinuteFired: Int = -1

    init() {
        simulator.attach(pairingStore: pairing)
        engine.onLocationUpdate = { [weak self] point in
            self?.simulator.setCoordinate(point)
        }
        simulator.onConnectionLost = { [weak self] message in
            self?.engine.stop()
            self?.statusMessage = "定位連線中斷：\(message)"
        }
        // 子物件變化時通知畫面更新。
        for publisher in [engine.objectWillChange, store.objectWillChange,
                          pairing.objectWillChange, simulator.objectWillChange] {
            publisher
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &cancellables)
        }
        startScheduleWatcher()
    }

    // MARK: - 載入路線

    func loadRoute(_ route: SavedRoute, switchToMap: Bool = true) {
        store.markUsed(id: route.id)
        engine.load(points: route.points, name: route.name, mode: route.mode)
        statusMessage = "已載入「\(route.name)」\(route.points.count) 點"
        if switchToMap { selectedTab = 0 }
    }

    func loadPoints(_ points: [CoordinatePoint], name: String,
                    mode: RouteMode? = nil) {
        engine.load(points: points, name: name, mode: mode)
        statusMessage = "已載入 \(points.count) 個座標"
        selectedTab = 0
    }

    func saveCurrentRoute(name: String) {
        guard !engine.points.isEmpty else { return }
        store.addRoute(name: name, mode: engine.mode, points: engine.points)
        statusMessage = "已儲存到資料夾"
    }

    // 恢復 GPS：停止路線並清除模擬座標。
    func restoreGPS() {
        engine.stop()
        Task {
            let cleared = await simulator.restoreGPS()
            statusMessage = cleared
                ? "已恢復 GPS"
                : "恢復 GPS 失敗：\(simulator.lastErrorMessage ?? "連線已中斷")"
        }
    }

    // MARK: - 連結處理（偏移／幻影／路線）

    func handlePhantomCode(_ code: String) {
        statusMessage = "正在讀取幻影路徑…"
        Task {
            do {
                let result = try await PhantomClient.shared.loadPhantom(code: code)
                loadPoints(result.points, name: result.name, mode: .flower)
                statusMessage = "已載入幻影路徑 \(result.points.count) 點"
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    func handleRouteCode(_ code: String) {
        statusMessage = "正在讀取分享路線…"
        Task {
            do {
                let points = try await APIClient.shared.fetchSharedRoute(code: code)
                guard !points.isEmpty else {
                    statusMessage = "分享路線讀不到或已過期。"
                    return
                }
                loadPoints(points, name: "分享路線")
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    // MARK: - 剪貼簿

    func checkClipboardOnForeground() {
        guard let detection = ClipboardMonitor.shared.detectNewContent()
        else { return }
        switch detection {
        case .phantom(let code):
            // 原版：偏移網址、幻影網址直接打開。
            handlePhantomCode(code)
        case .offset:
            // 教學：偏移動作選「無動作」時，複製的偏移網址也不理。
            if ClipboardSettings.offsetAction == "無動作" { return }
            // 偏移網址交給 DeepLinkHandler 流程（由 RootView 轉交），
            // 這裡先存入 pending 讓畫面處理。
            pendingClipboard = detection
        case .route(let code):
            handleRouteCode(code)
        case .coordinates:
            let action = ClipboardSettings.action
            if action == "每次詢問" {
                pendingClipboard = detection
            } else {
                performClipboardAction(action, detection: detection)
            }
        }
    }

    func performClipboardAction(_ action: String,
                                detection: ClipboardDetection) {
        guard case .coordinates(let points) = detection, !points.isEmpty
        else { return }
        switch action {
        case "顯示在地圖", "直接定位":
            loadPoints(points, name: "剪貼簿座標",
                       mode: points.count == 1 ? .single : engine.mode)
        case "儲存地標":
            for (i, point) in points.enumerated() {
                store.addLandmark(name: "地標 \(i + 1)", point: point)
            }
            statusMessage = "已儲存 \(points.count) 個地標"
        case "加入路徑":
            points.forEach { engine.appendPoint($0) }
            statusMessage = "已加入路徑（共 \(engine.pointCount) 點）"
            selectedTab = 0
        case "從路徑移除":
            // 移除與剪貼簿座標最接近（50 公尺內）的路徑點。
            var remaining = engine.points
            for target in points {
                if let index = remaining.indices.min(by: {
                    remaining[$0].distance(to: target)
                        < remaining[$1].distance(to: target)
                }), remaining[index].distance(to: target) < 50 {
                    remaining.remove(at: index)
                }
            }
            engine.load(points: remaining, name: engine.routeName)
            statusMessage = "已從路徑移除（剩 \(remaining.count) 點）"
        case "繞行一圈":
            if let center = points.first {
                engine.loadCircleAround(center)
                selectedTab = 0
            }
        case "複製到剪貼簿":
            UIPasteboard.general.string = CoordinateParser.format(points)
            statusMessage = "已複製到剪貼簿"
        default:
            break // 無動作
        }
    }

    // MARK: - 排程

    private func startScheduleWatcher() {
        scheduleTimer = Timer.scheduledTimer(withTimeInterval: 20,
                                             repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkSchedules() }
        }
    }

    private func checkSchedules() {
        let now = Calendar.current.dateComponents([.hour, .minute], from: Date())
        guard let hour = now.hour, let minute = now.minute else { return }
        let minuteOfDay = hour * 60 + minute
        guard minuteOfDay != lastScheduleMinuteFired else { return }
        guard let entry = store.schedules.first(where: {
            $0.startMinutesFromMidnight == minuteOfDay
        }), let route = store.route(id: entry.routeID) else { return }
        lastScheduleMinuteFired = minuteOfDay
        loadRoute(route)
        engine.start()
        statusMessage = "排程開始：「\(route.name)」"
    }
}
