import Foundation
import Combine
import CoreLocation

// 定位模擬抽象層。
//
// 後端已接上 idevice Rust 靜態函式庫（rust/ 目錄，IdeviceBridge 包裝）：
//   1. 以 Remote pairing 檔與手機的 remotepairing 服務 pair-verify
//   2. TLS-PSK + CDTunnel，jktcp 軟體 TCP stack 連 RSD
//   3. DVT LocationSimulation channel 送座標（連線保持中才有效）
// 前提：LocalDevVPN App 已開啟（免費簽名拿不到 packet-tunnel
// entitlement，tunnel 不能內建）。狀態如實顯示，失敗回報實際錯誤。
protocol LocationSimulationBackend {
    func connect(pairingData: Data) async throws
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

    private var backend: LocationSimulationBackend? = IdeviceBridge()
    private weak var pairingStore: PairingStore?
    private let backgroundKeeper = BackgroundLocationKeeper()
    private var connectGeneration = 0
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

    func attach(pairingStore: PairingStore) {
        self.pairingStore = pairingStore
        refreshPairingState()
    }

    func refreshPairingState() {
        if state == .simulating || state == .connecting { return }
        state = (pairingStore?.hasPairing == true) ? .paired : .unpaired
    }

    func connect() async {
        guard let pairingStore, pairingStore.hasPairing,
              let data = pairingStore.pairingData() else {
            state = .unpaired
            lastErrorMessage = LocationSimulatorError.notPaired.errorDescription
            return
        }
        guard let backend else {
            state = .unavailable(LocationSimulatorError.backendUnavailable
                .errorDescription ?? "")
            lastErrorMessage = LocationSimulatorError.backendUnavailable
                .errorDescription
            return
        }
        state = .connecting
        connectGeneration += 1
        let generation = connectGeneration
        do {
            try await backend.connect(pairingData: data)
            // 連線途中按了恢復 GPS：這次連線結果作廢。
            guard generation == connectGeneration else {
                await backend.disconnect()
                return
            }
            state = .simulating
            lastErrorMessage = nil
            backgroundKeeper.start()
            // 補送連線前已 emit 的座標（單點/跳躍模式只 emit 一次，
            // 不補送的話畫面顯示模擬中但系統定位不動）。
            if let point = lastSentPoint {
                try await backend.setCoordinate(point)
            }
        } catch {
            guard generation == connectGeneration else { return }
            backgroundKeeper.stop()
            state = .unavailable(error.localizedDescription)
            lastErrorMessage = error.localizedDescription
        }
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
                self.backgroundKeeper.stop()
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
        backgroundKeeper.stop()
        lastSentPoint = nil
        state = (pairingStore?.hasPairing == true) ? .paired : .unpaired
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
