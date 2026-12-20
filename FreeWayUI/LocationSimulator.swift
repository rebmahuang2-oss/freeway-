import Foundation
import Combine
import CoreLocation
import Network

// 定位模擬抽象層。
//
// 後端已接上 idevice Rust 靜態函式庫（rust/ 目錄，IdeviceBridge 包裝）：
//   1. 以 Remote pairing 檔與手機的 remotepairing 服務 pair-verify
//   2. TLS-PSK + CDTunnel，jktcp 軟體 TCP stack 連 RSD
//   3. DVT LocationSimulation channel 送座標（連線保持中才有效）
// 前提：LocalDevVPN App 已開啟（免費簽名拿不到 packet-tunnel
// entitlement，tunnel 不能內建）。狀態如實顯示，失敗回報實際錯誤。
protocol LocationSimulationBackend {
    func connect(pairingData: Data, port: UInt16) async throws
    func setCoordinate(_ point: CoordinatePoint) async throws
    func clearCoordinate() async throws
    func disconnect() async
}

enum LocationSimulatorError: LocalizedError {
    case backendUnavailable
    case notPaired
    case notConnected

    var errorDescription: String? {
        switch self {
        case .backendUnavailable:
            return "定位模擬後端未接上。"
        case .notPaired:
            return "尚未匯入 Remote pairing 配對檔。"
        case .notConnected:
            return "尚未連線到定位服務。"
        }
    }
}

@MainActor
final class LocationSimulator: ObservableObject {
    enum State: Equatable {
        case unpaired        // 未配對
        case paired          // 已配對（有配對檔，未連線）
        case connecting      // 連線中
        case simulating      // 模擬中
        case unavailable(String) // 無法連線（含原因）
    }

    @Published private(set) var state: State = .unpaired
    @Published private(set) var lastSentPoint: CoordinatePoint?
    @Published var lastErrorMessage: String?
    // 連線診斷逐步紀錄（設定→手機與連線顯示，可複製回報）。
    @Published private(set) var diagnosticLog: [String] = []

    func logDiagnostic(_ step: String) {
        let time = Date().formatted(date: .omitted, time: .standard)
        diagnosticLog.append("[\(time)] \(step)")
        if diagnosticLog.count > 40 { diagnosticLog.removeFirst() }
    }
    // 背景保活（CLLocationManager）目前是否真的啟動中，設定畫面
    // 「背景活動」欄位顯示這個實際狀態，不再只看開關。
    @Published private(set) var isBackgroundKeeperActive = false

    private var backend: LocationSimulationBackend? = IdeviceBridge()
    private weak var pairingStore: PairingStore?
    private let backgroundKeeper = BackgroundLocationKeeper()
    private var connectGeneration = 0
    // 路線執行／暫停中（AppState 依引擎狀態通知），背景維持判斷用。
    private var routeActive = false
    // 送座標失敗（tunnel 斷線等）時通知 AppState 停路線並顯示原因。
    var onConnectionLost: ((String) -> Void)?

    var stateText: String {
        switch state {
        case .unpaired: return "未配對"
        case .paired: return "已配對"
        case .connecting: return "連線中"
        case .simulating: return "模擬中"
        case .unavailable: return "無法連線"
        }
    }

    var isSimulating: Bool { state == .simulating }

    // MARK: - 背景維持（設定「背景維持（路線與終點）」）

    func setRouteActive(_ active: Bool) {
        routeActive = active
        refreshBackgroundKeepAlive()
    }

    // 開關開且（路線執行／暫停中或定位模擬中）才啟動保活；
    // 開關關、路線停止且未模擬、或恢復 GPS 後停止。設定畫面切換
    // 開關時 AppState 會呼叫這裡立即生效。
    // 注意：開關關閉時切到背景 App 可能被 suspend、路線座標停送，
    // 這是該開關的原意；懸浮 PiP 的 audio session 只在懸浮開著時
    // 另外提供背景執行，不取代這個開關。
    func refreshBackgroundKeepAlive() {
        let shouldKeepAlive = BehaviorSettings.backgroundKeepAlive
            && (routeActive || state == .simulating)
        if shouldKeepAlive {
            backgroundKeeper.start()
            isBackgroundKeeperActive = true
        } else {
            backgroundKeeper.stop()
            isBackgroundKeeperActive = false
        }
    }

    func attach(pairingStore: PairingStore) {
        self.pairingStore = pairingStore
        refreshPairingState()
    }

    func refreshPairingState() {
        if state == .simulating || state == .connecting { return }
        state = (pairingStore?.hasPairing == true) ? .paired : .unpaired
    }

    // 回傳是否真的連上（state == .simulating）。失敗原因在
    // lastErrorMessage 與 diagnosticLog，呼叫端必須顯示給使用者，
    // 不能只把狀態留在「已配對」讓人以為按了沒反應。
    @discardableResult
    func connect() async -> Bool {
        logDiagnostic("開始連線定位服務")
        guard let pairingStore, pairingStore.hasPairing else {
            state = .unpaired
            lastErrorMessage = LocationSimulatorError.notPaired.errorDescription
            logDiagnostic("✗ 配對檔：尚未匯入 Remote pairing 檔")
            return false
        }
        guard let data = pairingStore.pairingData() else {
            // 檔案保護 .complete：裝置鎖定時讀不到，講清楚。
            state = .unavailable("配對檔讀取失敗")
            lastErrorMessage = "配對檔讀取失敗（裝置鎖定中檔案受保護？請解鎖後再試）。"
            logDiagnostic("✗ 配對檔：檔案存在但讀取失敗")
            return false
        }
        logDiagnostic("✓ 配對檔：已匯入（\(data.count) bytes）")
        guard let backend else {
            state = .unavailable(LocationSimulatorError.backendUnavailable
                .errorDescription ?? "")
            lastErrorMessage = LocationSimulatorError.backendUnavailable
                .errorDescription
            logDiagnostic("✗ 後端未接上")
            return false
        }
        // 先探 LocalDevVPN 通不通：TCP 連不到就直接講原因，
        // 不要進 Rust 等 8 秒逾時還看不懂。
        // remotepairing port 不是固定的：49152 只是重開機後第一個
        // 拿到的 port，服務重啟過就會變（StikDebug 是用 Bonjour
        // _remotepairing._tcp 找 port）。先 Bonjour 找，找不到退回
        // 49152。舊版寫死 49152，port 一變就永遠連不上。
        logDiagnostic("Bonjour 尋找 _remotepairing._tcp 服務…")
        let discoveredPort = await Self.discoverRemotePairingPort()
        let port = discoveredPort ?? 49152
        logDiagnostic(discoveredPort != nil
            ? "✓ Bonjour 找到 remotepairing port：\(port)"
            : "Bonjour 沒找到，退回預設 port 49152")
        logDiagnostic("探測 LocalDevVPN（10.7.0.1:\(port)）…")
        let reachable = await Self.probeLocalDevVPN(port: port)
        if !reachable {
            let message = "連不到手機的配對服務（10.7.0.1:\(port)）。LocalDevVPN 已開的話，可能是配對服務 port 已變或 Wi-Fi 未開（remotepairing 需要 Wi-Fi）。請確認 Wi-Fi 開啟、LocalDevVPN 已 Connect，再試一次；仍不行請重開機後先開 LocalDevVPN 再進 FreeWay。"
            state = .unavailable(message)
            lastErrorMessage = message
            logDiagnostic("✗ LocalDevVPN：10.7.0.1:\(port) TCP 連不上")
            refreshBackgroundKeepAlive()
            return false
        }
        logDiagnostic("✓ LocalDevVPN：TCP 已通，開始配對驗證／tunnel／定位服務")
        state = .connecting
        connectGeneration += 1
        let generation = connectGeneration
        do {
            try await backend.connect(pairingData: data, port: port)
            // 連線途中按了恢復 GPS：這次連線結果作廢。
            guard generation == connectGeneration else {
                await backend.disconnect()
                return false
            }
            state = .simulating
            lastErrorMessage = nil
            refreshBackgroundKeepAlive()
            logDiagnostic("✓ 定位服務已連線（模擬中）")
            // 補送連線前已 emit 的座標（單點/跳躍模式只 emit 一次，
            // 不補送的話畫面顯示模擬中但系統定位不動）。
            if let point = lastSentPoint {
                try await backend.setCoordinate(point)
                logDiagnostic("✓ 已送出座標 \(point.latitude), \(point.longitude)")
            }
            return true
        } catch {
            guard generation == connectGeneration else { return false }
            state = .unavailable(error.localizedDescription)
            refreshBackgroundKeepAlive()
            lastErrorMessage = error.localizedDescription
            logDiagnostic("✗ 連線失敗：\(error.localizedDescription)")
            return false
        }
    }

    // Bonjour 找 _remotepairing._tcp 的實際 port（4 秒逾時）。
    // 需要 Info.plist NSBonjourServices 與區域網路權限。
    private static func discoverRemotePairingPort() async -> UInt16? {
        await withCheckedContinuation { continuation in
            let browser = NWBrowser(
                for: .bonjour(type: "_remotepairing._tcp", domain: nil),
                using: NWParameters())
            let lock = NSLock()
            var finished = false
            func finish(_ port: UInt16?) {
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                browser.cancel()
                continuation.resume(returning: port)
            }
            browser.browseResultsChangedHandler = { results, _ in
                guard let endpoint = results.first?.endpoint else { return }
                // endpoint 是 service 形式，連一次解析出實際 port。
                let connection = NWConnection(to: endpoint, using: .tcp)
                connection.stateUpdateHandler = { state in
                    if case .ready = state,
                       let remote = connection.currentPath?.remoteEndpoint,
                       case .hostPort(_, let port) = remote {
                        connection.cancel()
                        finish(port.rawValue)
                    } else if case .failed = state {
                        connection.cancel()
                    }
                }
                connection.start(queue: .global(qos: .userInitiated))
            }
            browser.stateUpdateHandler = { state in
                if case .failed = state { finish(nil) }
            }
            browser.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
                finish(nil)
            }
        }
    }

    // TCP 探測 LocalDevVPN 的 remotepairing port，3 秒逾時。
    private static func probeLocalDevVPN(port: UInt16) async -> Bool {
        await withCheckedContinuation { continuation in
            let connection = NWConnection(
                host: NWEndpoint.Host("10.7.0.1"),
                port: NWEndpoint.Port(rawValue: port)!,
                using: .tcp)
            let lock = NSLock()
            var finished = false
            func finish(_ ok: Bool) {
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                connection.cancel()
                continuation.resume(returning: ok)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                default: break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                finish(false)
            }
        }
    }

    // 確保已連線並送出座標；失敗回傳完整錯誤訊息，成功回 nil。
    // 單點「定位到此」與「開始路線」都走這裡，不再靜默丟座標。
    func ensureSimulating(point: CoordinatePoint?) async -> String? {
        if let point { lastSentPoint = point }
        if state != .simulating {
            guard await connect() else {
                return lastErrorMessage ?? "連線定位服務失敗"
            }
        }
        if let point, let backend {
            do {
                try await backend.setCoordinate(point)
                logDiagnostic("✓ 已送出座標 \(point.latitude), \(point.longitude)")
            } catch {
                state = .unavailable(error.localizedDescription)
                lastErrorMessage = error.localizedDescription
                logDiagnostic("✗ 送出座標失敗：\(error.localizedDescription)")
                refreshBackgroundKeepAlive()
                return error.localizedDescription
            }
        }
        return nil
    }

    // 路線引擎每 tick 呼叫；未連線時只記錄、不假裝成功。
    func setCoordinate(_ point: CoordinatePoint) {
        lastSentPoint = point
        guard state == .simulating, let backend else { return }
        Task { [weak self] in
            do {
                try await backend.setCoordinate(point)
            } catch {
                guard let self, self.state == .simulating else { return }
                // 不吞錯誤：斷線就如實顯示，否則使用者以為還在模擬。
                self.state = .unavailable(error.localizedDescription)
                self.lastErrorMessage = error.localizedDescription
                self.refreshBackgroundKeepAlive()
                // AppState 收到後會停路線並 setRouteActive(false)，
                // 保活隨之停止；斷線通知也由 AppState 發。
                self.onConnectionLost?(error.localizedDescription)
            }
        }
    }

    // 恢復 GPS：清除模擬座標，回到真實定位。
    // 回傳 clear 是否真的成功，讓畫面不要假裝已恢復。
    @discardableResult
    func restoreGPS() async -> Bool {
        connectGeneration += 1 // 作廢進行中的連線
        var cleared = true
        if let backend, state == .simulating {
            do {
                try await backend.clearCoordinate()
            } catch {
                cleared = false
                lastErrorMessage = error.localizedDescription
            }
            await backend.disconnect()
        }
        // 恢復 GPS 結束這次背景活動（設定畫面說明文字的行為）。
        routeActive = false
        lastSentPoint = nil
        state = (pairingStore?.hasPairing == true) ? .paired : .unpaired
        refreshBackgroundKeepAlive()
        return cleared
    }
}

// 背景保活：project.yml 宣告了 UIBackgroundModes location，但宣告本身
// 不給背景執行權，必須真的啟動 CLLocationManager，否則切到遊戲後
// App 被 suspend、路線座標不再送出。
private final class BackgroundLocationKeeper: NSObject,
    CLLocationManagerDelegate {
    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 50
        manager.pausesLocationUpdatesAutomatically = false
    }

    func start() {
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        if manager.authorizationStatus == .notDetermined {
            manager.requestAlwaysAuthorization()
        }
        manager.startUpdatingLocation()
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
    }
}
