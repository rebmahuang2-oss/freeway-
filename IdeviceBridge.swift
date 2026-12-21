import Foundation

// idevice Rust 後端的 Swift 包裝（C 介面見 Bridge/freeway_idevice.h，
// 經 bridging header 匯入）。
//
// 連線前提：LocalDevVPN App 已安裝並開啟連線。iOS 不允許 App 直接連
// 自己裝置的 remotepairing 服務，LocalDevVPN 的 packet tunnel 會把
// 10.7.0.1 的封包繞回本機；免費 Apple ID 簽名拿不到 packet-tunnel
// entitlement，所以 tunnel 不能內建在 FreeWay 裡，必須用外部 App。
//
// 閃退防護（2026-12-20）：配對檔空資料/baseAddress nil 先擋下不進 FFI；
// host 用 withCString 明確保證呼叫期間有效；座標範圍先驗證；
// 連線前把步驟 log 路徑交給 Rust，每步同步寫檔，閃退重開後
// 設定→連線診斷看得到卡在哪一步。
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
    // FFI 呼叫會 block（網路往返），全部丟到專用 serial queue，
    // 避免卡 UI，也保證 FFI 呼叫不並發（fw_last_error 讀取安全）。
    private let queue = DispatchQueue(label: "app.freeway.idevice", qos: .userInitiated)

    // Rust 步驟 log 檔（Application Support/FreeWayDiagnostics/）。
    static var diagnosticsDirectory: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("FreeWayDiagnostics",
                                              isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var stepLogURL: URL {
        diagnosticsDirectory.appendingPathComponent("rust-steps.log")
    }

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

    func connect(pairingData: Data, port: UInt16) async throws {
        guard !pairingData.isEmpty else {
            throw BridgeError.failed("配對檔內容為空，請重新匯入 Remote pairing 檔。")
        }
        guard port != 0 else {
            throw BridgeError.failed("配對服務 port 無效（0），請確認 LocalDevVPN 已 Connect 後再試。")
        }
        let host = self.host
        let stepLogPath = Self.stepLogURL.path
        try await run {
            // 先交步驟 log 路徑，Rust 每步同步寫檔，閃退也留紀錄。
            _ = stepLogPath.withCString { fw_set_step_log_path($0) }
            return host.withCString { hostPointer in
                pairingData.withUnsafeBytes { raw -> Int32 in
                    guard let baseAddress =
                        raw.bindMemory(to: UInt8.self).baseAddress else {
                        return -1
                    }
                    return fw_connect(hostPointer, port,
                                      baseAddress,
                                      UInt(pairingData.count))
                }
            }
        }
    }

    func setCoordinate(_ point: CoordinatePoint) async throws {
        guard point.latitude.isFinite, point.longitude.isFinite,
              (-90.0...90.0).contains(point.latitude),
              (-180.0...180.0).contains(point.longitude) else {
            throw BridgeError.failed(
                "座標超出範圍：\(point.latitude), \(point.longitude)")
        }
        try await run { fw_set_location(point.latitude, point.longitude) }
    }

    func clearCoordinate() async throws {
        try await run { fw_clear_location() }
    }

    func disconnect() async {
        _ = try? await run { fw_disconnect() }
    }
}
