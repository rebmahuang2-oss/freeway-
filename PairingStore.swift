import Foundation
import Combine

// 配對檔案匯入驗證（照原版行為）：
// - 只接受 Remote pairing plist；SideStore 的 Lockdown 配對檔拒絕。
// - 驗證通過才寫入 FreeWayPrivatePairing/remote.plist；失敗保留原配對。
// Remote pairing 檔（idevice_pair 產生）的欄位（由原 IPA 字串確認）：
//   public_key / private_key（Data）、identifier（String）、alt_irk（Data）
// Lockdown 配對檔的典型欄位：HostID、SystemBUID、HostCertificate、
//   HostPrivateKey、DeviceCertificate、RootCertificate、WiFiMACAddress。
@MainActor
final class PairingStore: ObservableObject {
    enum PairingError: LocalizedError {
        case notPlist
        case lockdownFile
        case missingKeys([String])
        case invalidKeyData(String)
        case writeFailed

        var errorDescription: String? {
            switch self {
            case .notPlist:
                return "請選取 Remote pairing plist，不能使用 SideStore 的 Lockdown 檔。"
            case .lockdownFile:
                return "這是 SideStore 的 Lockdown 配對檔，不適用。請改用 Remote pairing 檔。"
            case .missingKeys(let keys):
                return "配對檔缺少欄位：\(keys.joined(separator: "、"))，不是有效的 Remote pairing 檔。"
            case .invalidKeyData(let key):
                return "配對檔的 \(key) 不是有效的金鑰資料。"
            case .writeFailed:
                return "儲存配對檔失敗，原配對已保留。"
            }
        }
    }

    @Published private(set) var hasPairing: Bool = false
    @Published private(set) var pairingIdentifier: String?
    @Published private(set) var importedAt: Date?
    @Published var lastErrorMessage: String?

    private var pairingURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first!
        let dir = base.appendingPathComponent("FreeWayPrivatePairing",
                                             isDirectory: true)
        try? FileManager.default.createDirectory(at: dir,
                                                 withIntermediateDirectories: true)
        return dir.appendingPathComponent("remote.plist")
    }

    init() { refreshStatus() }

    func refreshStatus() {
        let fm = FileManager.default
        // 檔案存在不算已配對，內容要通過驗證才算。
        if let data = try? Data(contentsOf: pairingURL) {
            hasPairing = (try? Self.validate(data)) != nil
        } else {
            hasPairing = false
        }
        if hasPairing {
            importedAt = (try? fm.attributesOfItem(atPath: pairingURL.path))?[.modificationDate] as? Date
            if let data = try? Data(contentsOf: pairingURL),
               let dict = try? PropertyListSerialization.propertyList(
                   from: data, format: nil) as? [String: Any] {
                pairingIdentifier = dict["identifier"] as? String
            }
        } else {
            importedAt = nil
            pairingIdentifier = nil
        }
    }

    // 驗證並匯入。成功回傳 true；失敗設定 lastErrorMessage 並保留舊檔。
    @discardableResult
    func importPairingFile(from url: URL) -> Bool {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            lastErrorMessage = PairingError.notPlist.errorDescription
            return false
        }
        return importPairingData(data)
    }

    @discardableResult
    func importPairingData(_ data: Data) -> Bool {
        do {
            try Self.validate(data)
        } catch let error as PairingError {
            lastErrorMessage = error.errorDescription
            return false
        } catch {
            lastErrorMessage = PairingError.notPlist.errorDescription
            return false
        }
        // 驗證通過才覆寫；atomic write 保證失敗時舊檔完整。
        do {
            try data.write(to: pairingURL, options: [.atomic])
            // 配對檔等同手機鑰匙，限制檔案保護等級。
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.complete],
                ofItemAtPath: pairingURL.path)
        } catch {
            lastErrorMessage = PairingError.writeFailed.errorDescription
            return false
        }
        lastErrorMessage = nil
        refreshStatus()
        return true
    }

    func deletePairing() {
        try? FileManager.default.removeItem(at: pairingURL)
        refreshStatus()
    }

    func pairingData() -> Data? {
        try? Data(contentsOf: pairingURL)
    }

    static func validate(_ data: Data) throws {
        guard let dict = try? PropertyListSerialization.propertyList(
                from: data, format: nil) as? [String: Any] else {
            throw PairingError.notPlist
        }
        let lockdownKeys = ["HostID", "SystemBUID", "HostCertificate",
                            "HostPrivateKey", "DeviceCertificate",
                            "RootCertificate", "RootPrivateKey",
                            "WiFiMACAddress", "EscrowBag"]
        if lockdownKeys.contains(where: { dict[$0] != nil }) {
            throw PairingError.lockdownFile
        }
        // alt_irk 在 idevice 是 Option，generate 產生的檔沒有它，選填。
        let required = ["public_key", "private_key", "identifier"]
        let missing = required.filter { dict[$0] == nil }
        if !missing.isEmpty {
            throw PairingError.missingKeys(missing)
        }
        // idevice 要求 public/private key 恰好 32 bytes，長度錯在匯入
        // 時就擋下，不要等連線才爆看不懂的錯誤。
        for key in ["public_key", "private_key"] {
            guard let value = dict[key] as? Data, value.count == 32 else {
                throw PairingError.invalidKeyData(key)
            }
        }
        if let altIrk = dict["alt_irk"] {
            guard let value = altIrk as? Data, value.count == 16 else {
                throw PairingError.invalidKeyData("alt_irk")
            }
        }
        guard let identifier = dict["identifier"] as? String,
              !identifier.isEmpty else {
            throw PairingError.invalidKeyData("identifier")
        }
    }
}
