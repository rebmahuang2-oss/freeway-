import Foundation

// idevice Rust 後端的 Swift 包裝（C 介面見 Bridge/freeway_idevice.h，
// 經 bridging header 匯入）。
//
// 連線前提：LocalDevVPN App 已安裝並開啟連線。iOS 不允許 App 直接連
// 自己裝置的 remotepairing 服務，LocalDevVPN 的 packet tunnel 會把
// 10.7.0.1 的封包繞回本機；免費 Apple ID 簽名拿不到 packet-tunnel
// entitlement，所以 tunnel 不能內建在 FreeWay 裡，必須用外部 App。
// LocalDevVPN 開啟後，remotepairing 服務在 10.7.0.1:49152。
final class IdeviceBridge: LocationSimulationBackend {
    enum BridgeError: LocalizedError {
        case failed(String)
        var errorDescription: String? {
            switch self {
            case .failed(let message): return message
            }
        }
    }

    private let host = "10.7.0.1"
    private let port: UInt16 = 49152
    // FFI 呼叫會 block（網路往返），全部丟到專用 queue，避免卡 UI。
    private let queue = DispatchQueue(label: "app.freeway.idevice", qos: .userInitiated)

    private func lastError() -> String {
        guard let cString = fw_last_error() else { return "未知錯誤" }
        let message = String(cString: cString)
        return message.isEmpty ? "未知錯誤" : message
    }

    private func run(_ body: @escaping () -> Int32) async throws {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if body() == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: BridgeError.failed(self.lastError()))
                }
            }
        }
    }

    func connect(pairingData: Data) async throws {
        let host = self.host
        let port = self.port
        try await run {
            pairingData.withUnsafeBytes { raw in
                fw_connect(host, port,
                           raw.bindMemory(to: UInt8.self).baseAddress,
                           UInt(pairingData.count))
            }
        }
    }

    func setCoordinate(_ point: CoordinatePoint) async throws {
        try await run { fw_set_location(point.latitude, point.longitude) }
    }

    func clearCoordinate() async throws {
        try await run { fw_clear_location() }
    }

    func disconnect() async {
        _ = try? await run { fw_disconnect() }
    }
}
