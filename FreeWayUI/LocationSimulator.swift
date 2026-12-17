import Foundation
import Combine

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
        do {
            try await backend.connect(pairingData: data)
            state = .simulating
            lastErrorMessage = nil
        } catch {
            state = .unavailable(error.localizedDescription)
            lastErrorMessage = error.localizedDescription
        }
    }

    // 路線引擎每 tick 呼叫；未連線時只記錄、不假裝成功。
    func setCoordinate(_ point: CoordinatePoint) {
        lastSentPoint = point
        guard state == .simulating, let backend else { return }
        Task { try? await backend.setCoordinate(point) }
    }

    // 恢復 GPS：清除模擬座標，回到真實定位。
    func restoreGPS() async {
        if let backend, state == .simulating {
            try? await backend.clearCoordinate()
            await backend.disconnect()
        }
        lastSentPoint = nil
        refreshPairingState()
        if state == .simulating { state = .paired }
    }
}
