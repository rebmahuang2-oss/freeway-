import Foundation
import CryptoKit

// 幻影協定（盡力還原；無法確認處明確標示「猜測」）。
//
// 已由原 IPA 字串確認：
//   - 端點：GET https://mushgo-control.coco394.workers.dev/api/ios-mobile/phantom/<code>
//           /api/ios-mobile/phantom-key、/api/ios-mobile/phantom-share(-v2)、
//           /api/ios-mobile/community/phantom-load
//   - Headers：X-Phantom-Protocol: 2、X-Phantom-Public-Key，
//     外加 APIClient 的 X-App-*/X-Device-*（原版共用 request()）
//   - Swift 端 CryptoKit 只用了 SHA256 + AES.GCM.open（SealedBox
//     nonce/ciphertext/tag）+ SymmetricKey(data:)；沒有 Curve25519。
//     → 座標是以對稱金鑰 AES-GCM 加密後傳回，App 本地解密。
//   - 回應含 serverTime、expiresAt、token 等欄位名（字串中出現）。
//
// 猜測（需真實幻影連結實測才能確認）：
//   - X-Phantom-Protocol 的值（此處送 "1"）
//   - X-Phantom-Public-Key 的內容（此處送本機產生的 32-byte 身分識別
//     的 base64；原版 PhantomClient.Identity 可能綁 license/identity，
//     伺服器可能因此拒絕未授權的金鑰）
//   - AES 金鑰來源（此處依序嘗試：回應 token 的 SHA256、code 的 SHA256、
//     phantom-key 端點回傳的 key）
//   - 密文欄位名（寬鬆接受 nonce/ciphertext/tag、sealed、payload 等）
// 若以上任一猜測錯誤，load 會回報失敗原因，不會假裝成功。
struct PhantomRouteResult {
    var name: String
    var points: [CoordinatePoint]
    var serverTime: Double?
    var expiresAt: Double?
}

enum PhantomError: LocalizedError {
    case http(Int, String)
    case unrecognizedResponse
    case decryptionFailed
    case expired

    var errorDescription: String? {
        switch self {
        case .http(let code, let body):
            return "幻影伺服器回應 \(code)\(body.isEmpty ? "" : "：\(body)")（可能需原版授權身分）"
        case .unrecognizedResponse:
            return "幻影回應格式無法辨識（協定欄位待實測確認）。"
        case .decryptionFailed:
            return "幻影座標解密失敗（金鑰來源待實測確認）。"
        case .expired:
            return "幻影連結已過期或讀不到。"
        }
    }
}

final class PhantomClient {
    static let shared = PhantomClient()
    private let base = "https://mushgo-control.coco394.workers.dev"

    private init() {}

    // 本機身分識別（猜測）：首次產生 32-byte 隨機值存 UserDefaults，
    // 以 base64 放在 X-Phantom-Public-Key。
    private var identityPublicKeyBase64: String {
        let key = "phantom.identityPublicKey"
        if let existing = UserDefaults.standard.string(forKey: key) {
            return existing
        }
        let generated = SymmetricKey(size: .bits256)
            .withUnsafeBytes { Data($0) }.base64EncodedString()
        UserDefaults.standard.set(generated, forKey: key)
        return generated
    }

    private func phantomRequest(path: String, method: String = "GET",
                                jsonBody: [String: Any]? = nil) async throws -> Data {
        guard let url = URL(string: base + path) else {
            throw PhantomError.unrecognizedResponse
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        // 原版 request() 固定 headers + X-Device-ID/Token（缺了回 426），
        // 幻影請求另外帶 X-Phantom-Protocol: 2（反組譯確認）。
        for (field, value) in await APIClient.shared.authorizedHeaders() {
            req.setValue(value, forHTTPHeaderField: field)
        }
        req.setValue("2", forHTTPHeaderField: "X-Phantom-Protocol")
        req.setValue(identityPublicKeyBase64,
                     forHTTPHeaderField: "X-Phantom-Public-Key")   // 猜測內容
        if let jsonBody {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: jsonBody)
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw PhantomError.http(http.statusCode,
                                    String(decoding: data.prefix(200), as: UTF8.self))
        }
        return data
    }

    func loadPhantom(code: String) async throws -> PhantomRouteResult {
        let data = try await phantomRequest(
            path: "/api/ios-mobile/phantom/\(code)")
        guard let object = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any] else {
            throw PhantomError.unrecognizedResponse
        }
        if let expiresAt = (object["expiresAt"] as? NSNumber)?.doubleValue,
           expiresAt > 0 {
            let expiry = expiresAt > 10_000_000_000
                ? Date(timeIntervalSince1970: expiresAt / 1000)
                : Date(timeIntervalSince1970: expiresAt)
            if expiry < Date() { throw PhantomError.expired }
        }
        let name = (object["name"] as? String) ?? (object["label"] as? String) ?? "幻影路徑"
        let serverTime = (object["serverTime"] as? NSNumber)?.doubleValue
        let expiresAt = (object["expiresAt"] as? NSNumber)?.doubleValue

        // 情況一：回應直接含明文 points（社群 phantom-load 可能如此）。
        let plain = APIClient.parsePoints(object)
        if !plain.isEmpty {
            return PhantomRouteResult(name: name, points: plain,
                                      serverTime: serverTime,
                                      expiresAt: expiresAt)
        }

        // 情況二：AES-GCM 密文（原版 CryptoKit 用法）。
        guard let sealed = Self.extractSealedBox(object) else {
            throw PhantomError.unrecognizedResponse
        }
        var candidateKeys: [SymmetricKey] = []
        if let token = object["token"] as? String {
            candidateKeys.append(SymmetricKey(
                data: Data(SHA256.hash(data: Data(token.utf8)))))
        }
        candidateKeys.append(SymmetricKey(
            data: Data(SHA256.hash(data: Data(code.utf8)))))
        if let fetched = try? await fetchPhantomKey(code: code) {
            candidateKeys.append(fetched)
        }
        for key in candidateKeys {
            if let plaintext = try? AES.GCM.open(sealed, using: key),
               let points = Self.parseDecryptedPoints(plaintext),
               !points.isEmpty {
                return PhantomRouteResult(name: name, points: points,
                                          serverTime: serverTime,
                                          expiresAt: expiresAt)
            }
        }
        throw PhantomError.decryptionFailed
    }

    // 猜測：phantom-key 端點回傳金鑰（base64，欄位 key/token）。
    private func fetchPhantomKey(code: String) async throws -> SymmetricKey {
        let data = try await phantomRequest(
            path: "/api/ios-mobile/phantom-key",
            method: "POST", jsonBody: ["code": code])
        guard let object = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              let encoded = (object["key"] as? String)
                ?? (object["token"] as? String),
              let keyData = Data(base64Encoded: encoded) else {
            throw PhantomError.unrecognizedResponse
        }
        if keyData.count == 32 {
            return SymmetricKey(data: keyData)
        }
        return SymmetricKey(data: Data(SHA256.hash(data: keyData)))
    }

    // 分享幻影路徑（猜測欄位）：POST phantom-share-v2，回傳代碼。
    func sharePhantom(name: String, points: [CoordinatePoint],
                      flower: Bool) async throws -> String {
        let body: [String: Any] = [
            "name": name,
            "flower": flower,
            "points": points.map { [$0.latitude, $0.longitude] },
        ]
        let data = try await phantomRequest(
            path: "/api/ios-mobile/phantom-share-v2",
            method: "POST", jsonBody: body)
        guard let object = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              let code = (object["code"] as? String)
                ?? (object["id"] as? String) else {
            throw PhantomError.unrecognizedResponse
        }
        return code
    }

    private static func extractSealedBox(_ object: [String: Any]) -> AES.GCM.SealedBox? {
        func base64(_ value: Any?) -> Data? {
            guard let string = value as? String else { return nil }
            return Data(base64Encoded: string)
        }
        // 欄位分開：nonce / ciphertext / tag
        if let nonceData = base64(object["nonce"]),
           let ciphertext = base64(object["ciphertext"]),
           let tag = base64(object["tag"]),
           let nonce = try? AES.GCM.Nonce(data: nonceData) {
            return try? AES.GCM.SealedBox(nonce: nonce,
                                          ciphertext: ciphertext, tag: tag)
        }
        // 合併欄位：sealed / payload / data（nonce+ciphertext+tag 連接格式）
        for key in ["sealed", "payload", "data", "encrypted"] {
            if let combined = base64(object[key]),
               let box = try? AES.GCM.SealedBox(combined: combined) {
                return box
            }
        }
        return nil
    }

    private static func parseDecryptedPoints(_ data: Data) -> [CoordinatePoint]? {
        if let object = try? JSONSerialization.jsonObject(with: data)
            as? [String: Any] {
            let points = APIClient.parsePoints(object)
            if !points.isEmpty { return points }
        }
        if let pairs = try? JSONSerialization.jsonObject(with: data)
            as? [[NSNumber]] {
            return pairs.compactMap { pair in
                guard pair.count >= 2 else { return nil }
                return CoordinatePoint(latitude: pair[0].doubleValue,
                                       longitude: pair[1].doubleValue)
            }
        }
        // 明文也可能是「緯度,經度」逐行文字。
        let text = String(decoding: data, as: UTF8.self)
        let points = CoordinateParser.parse(text)
        return points.isEmpty ? nil : points
    }
}
