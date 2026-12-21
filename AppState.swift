import Foundation
import Combine
import UIKit
import UserNotifications

// 設定畫面的 @AppStorage 開關（SettingsView）。@AppStorage 的預設值
// 在使用者第一次切換前不會寫入 UserDefaults，所以讀取時要用
// object(forKey:) 判斷未設定並套用與設定畫面相同的預設值，
// 不能直接 bool(forKey:)（未設定會回傳 false，與預設開相反）。
enum BehaviorSettings {
    static var backgroundKeepAlive: Bool {
        UserDefaults.standard.object(
            forKey: "settings.backgroundKeepAlive") as? Bool ?? true
    }
    static var floatingEnabled: Bool {
        UserDefaults.standard.object(
            forKey: "floating.enabled") as? Bool ?? true
    }
    static var notifyOnDisconnect: Bool {
        UserDefaults.standard.object(
            forKey: "notify.disconnect") as? Bool ?? true
    }
    static var routeStartMode: String {
        UserDefaults.standard.string(forKey: "route.startMode") ?? "詢問"
    }
}

// 中央狀態：把路線引擎、路線庫、配對、定位模擬、剪貼簿偵測接在一起。
@MainActor
final class AppState: ObservableObject {
    let engine = RouteEngine()
    let store = RouteStore()
    let pairing = PairingStore()
    let simulator = LocationSimulator()
    let floatingPiP = FloatingInfoPiPController()

    @Published var statusMessage: String?
    @Published var pendingClipboard: ClipboardDetection?
    @Published var selectedTab: Int = 0
    // 定位連線失敗 alert（完整錯誤，不截斷）。
    @Published var locationAlert: String?

    private var cancellables: Set<AnyCancellable> = []
    private var didRequestNotificationAuthorization = false

    init() {
        simulator.attach(pairingStore: pairing)
        engine.onLocationUpdate = { [weak self] point in
            self?.simulator.setCoordinate(point)
        }
        simulator.onConnectionLost = { [weak self] message in
            guard let self else { return }
            self.engine.stop()
            self.simulator.setRouteActive(false)
            self.floatingPiP.stop()
            self.statusMessage = "定位連線中斷：\(message)"
            self.notifyDisconnectIfEnabled(message: message)
        }
        // 懸浮資訊 PiP：內容讀引擎即時狀態；PiP 視窗按暫停就暫停引擎
        // （暫停後 PiP 依 handleEngineState 收起）。
        floatingPiP.snapshotProvider = { [weak self] in
            guard let self else {
                return FloatingInfoSnapshot(
                    routeName: "", modeText: "—", roundText: "—",
                    pointText: "0 / 0", remainingText: "0 秒",
                    isRunning: false)
            }
            let engine = self.engine
            return FloatingInfoSnapshot(
                routeName: engine.routeName,
                modeText: engine.mode.rawValue,
                roundText: engine.currentRoundText,
                pointText: engine.points.isEmpty
                    ? "0 / 0"
                    : "\(min(engine.currentIndex + 1, engine.points.count))"
                        + " / \(engine.points.count)",
                remainingText: engine.remainingText,
                isRunning: engine.isRunning)
        }
        floatingPiP.onSetPlaying = { [weak self] playing in
            guard let self else { return }
            if playing {
                self.engine.startContinuing()
            } else {
                self.engine.pause()
            }
        }
        floatingPiP.onError = { [weak self] message in
            self?.statusMessage = message
        }
        // 引擎狀態變化：背景維持、懸浮 PiP、斷線通知權限的接線點。
        engine.$state
            .sink { [weak self] state in
                Task { @MainActor in self?.handleEngineState(state) }
            }
            .store(in: &cancellables)
        // 子物件變化時通知畫面更新。
        for publisher in [engine.objectWillChange, store.objectWillChange,
                          pairing.objectWillChange, simulator.objectWillChange] {
            publisher
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &cancellables)
        }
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

    // MARK: - 行為設定接線（背景維持／懸浮／斷線通知）

    private func handleEngineState(_ state: RouteEngine.PlaybackState) {
        // 背景維持：路線執行或暫停中視為需要保活（實際是否啟動還看
        // 設定開關，見 LocationSimulator.refreshBackgroundKeepAlive）。
        simulator.setRouteActive(state == .running || state == .paused)
        if state == .running {
            requestNotificationAuthorizationIfNeeded()
            if BehaviorSettings.floatingEnabled {
                floatingPiP.prepare()
            }
        } else {
            // 暫停／停止／完成／清除：懸浮資訊收起。
            floatingPiP.stop()
        }
    }

    // 設定畫面切換「懸浮資訊」時呼叫。
    func applyFloatingSetting() {
        if BehaviorSettings.floatingEnabled, engine.isRunning {
            floatingPiP.prepare()
        } else if !BehaviorSettings.floatingEnabled {
            floatingPiP.stop()
        }
    }

    // 設定畫面切換「背景維持」時呼叫。
    func applyBackgroundKeepAliveSetting() {
        simulator.refreshBackgroundKeepAlive()
    }

    // 斷線通知開著且權限未決定時，在路線開始（前景）先請求權限；
    // 等到真的斷線（多半在背景）才請求就來不及跳系統詢問。
    private func requestNotificationAuthorizationIfNeeded() {
        guard BehaviorSettings.notifyOnDisconnect,
              !didRequestNotificationAuthorization else { return }
        didRequestNotificationAuthorization = true
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(
                    options: [.alert, .sound, .badge])
            }
        }
    }

    // 連線中斷本地通知：開關開且系統已允許通知才發；每次斷線只發
    // 一次（simulator 只在狀態轉為無法連線時回呼一次）。
    private func notifyDisconnectIfEnabled(message: String) {
        guard BehaviorSettings.notifyOnDisconnect else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                break
            default:
                return
            }
            let content = UNMutableNotificationContent()
            content.title = "飛躍定位連線中斷"
            content.body = message
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: "freeway.disconnect.\(UUID().uuidString)",
                content: content, trigger: nil)
            try? await center.add(request)
        }
    }

    // 開始／暫停路線：開始前先連線定位服務並送第一個座標，
    // 連不上就跳 alert 講原因，不再讓引擎空跑、座標被靜默丟掉
    // （舊版只呼叫 engine.togglePlayPause，從未 connect）。
    func togglePlayPause() {
        if engine.isRunning {
            engine.togglePlayPause()
            return
        }
        Task {
            if let error = await simulator.ensureSimulating(
                point: engine.currentPosition ?? engine.points.first) {
                locationAlert = error
                statusMessage = "定位連線失敗"
                return
            }
            engine.togglePlayPause()
        }
    }

    // 恢復 GPS：停止路線並清除模擬座標。
    func restoreGPS() {
        engine.stop()
        floatingPiP.stop()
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

    // 啾遊卡片「載入幻影」：走 community/phantom-load（item id/code），
    // 與幻影連結代碼的 GET /phantom/<code> 不同。
    func handleCommunityPhantom(code: String) {
        statusMessage = "正在載入幻影…"
        Task {
            do {
                let result = try await PhantomClient.shared
                    .loadCommunityPhantom(code: code)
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
}
