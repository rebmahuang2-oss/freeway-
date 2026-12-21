import Foundation
import CryptoKit
import Security

// 幻影協定（2026-12-21 由原 IPA 反組譯 PhantomClient.loadAuthorized /
// decrypt / bytes 確認，不再是猜測）：
//
//   1. 每次載入產生暫時 RSA-2048 金鑰對（SecKeyCreateRandomKey，
//      kSecPrivateKeyAttrs: [kSecAttrIsPermanent: false]，不存 Keychain）。
//      公鑰送 SPKI DER（24-byte 前綴 + 270-byte PKCS#1 外部表示，
//      共 294 bytes）的 base64url（無 padding）。
//   2. Headers：X-Phantom-Protocol: 2、X-Phantom-Public-Key: <上述公鑰>，
//      外加 APIClient 的 X-App-*/X-Device-*（原版共用 request()）。
//   3. 幻影連結：GET /api/ios-mobile/phantom/<code>（無 body）；
//      啾遊卡片：POST /api/ios-mobile/community/phantom-load，body {code}。
//      回應 envelope 含 ok/cryptoVersion/code/serverTime/title/keyTicket/
//      iv/aad/ciphertext（座標不在 envelope 明文，route/waits/teleports
//      出現即拒絕）。
//   4. POST /api/ios-mobile/phantom-key，body {keyTicket, publicKey}，
//      同 headers。回應 reply 含 ok/cryptoVersion/code/serverTime/
//      wrappedKey。
//   5. 解密（原版 decrypt）：兩邊 ok == true、cryptoVersion == 2、
//      code 相符、serverTime 有限且 envelope <= reply、差 <= 120000；
//      iv/aad/ciphertext/wrappedKey 為 base64url（bytes(_:max:) 上限
//      32/200/1500000/400），iv 12 bytes、wrappedKey 256 bytes、
//      ciphertext >= 17 bytes，aad 必須等於 "ac-phantom:v2:" + code。
//      wrappedKey 以 RSA-OAEP-SHA256（kSecKeyAlgorithmRSAEncryption
//      OAEPSHA256）解密得 32-byte AES 金鑰；AES-GCM open：nonce = iv、
//      ciphertext = 密文 dropLast(16)、tag = suffix(16)、
//      authenticating = aad。明文是 PhantomRoute JSON
//      （code/route [[lat,lng]]/title/speedKmh/simulationSeconds/waits/
//      teleports/validFrom/routeMinCode/loopMode/label/validUntil），
//      顯示名稱以 envelope.title 覆寫（原版行為）。
//
// 分享（sharePhantom）body 欄位仍是猜測，未經反組譯確認，失敗會誠實
// 回報，不假裝成功。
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
            if let data = body.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data)
                   as? [String: Any],
               let message = obj["message"] as? String, !message.isEmpty {
                return "幻影伺服器回應 \(code)：\(message)"
            }
            return "幻影伺服器回應 \(code)，請稍後再試（可能需先建立分享者 ID 或原版授權身分）。"
        case .unrecognizedResponse:
            return "幻影回應格式無法辨識（與原版協定不符）。"
        case .decryptionFailed:
            return "幻影座標解密失敗（金鑰或密文不符）。"
        case .expired:
            return "幻影連結已過期或讀不到。"
        }
    }
}

final class PhantomClient {
    static let shared = PhantomClient()
    private let base = "https://mushgo-control.coco394.workers.dev"

    private init() {}

    // MARK: - 載入（原版 loadAuthorized）

    // 啾遊卡片載入（原版 loadCommunityPhantom → loadAuthorized(plaza: true)）。
    func loadCommunityPhantom(code: String) async throws -> PhantomRouteResult {
        try await loadAuthorized(code: code, plaza: true)
    }

    // 幻影連結載入（原版 load → loadAuthorized(plaza: false)）。
    func loadPhantom(code: String) async throws -> PhantomRouteResult {
        try await loadAuthorized(code: code, plaza: false)
    }

    private func loadAuthorized(code: String,
                                plaza: Bool) async throws -> PhantomRouteResult {
        let keyPair = try Self.makeEphemeralKeyPair()
        let headers = [
            "X-Phantom-Protocol": "2",
            "X-Phantom-Public-Key": keyPair.publicKeyBase64URL,
        ]
        let envelope: [String: Any]
        if plaza {
            envelope = try await phantomRequestObject(
                path: "/api/ios-mobile/community/phantom-load",
                method: "POST", jsonBody: ["code": code],
                extraHeaders: headers)
        } else {
            envelope = try await phantomRequestObject(
                path: "/api/ios-mobile/phantom/\(code)",
                method: "GET", jsonBody: nil,
                extraHeaders: headers)
        }
        guard let keyTicket = envelope["keyTicket"] as? String else {
            throw PhantomError.unrecognizedResponse
        }
        // 原版先以 bytes(_:max: 8192) 驗證 keyTicket 是合法 base64url。
        _ = try Self.bytes(keyTicket, max: 8192)
        let reply = try await phantomRequestObject(
            path: "/api/ios-mobile/phantom-key",
            method: "POST",
            jsonBody: ["keyTicket": keyTicket,
                       "publicKey": keyPair.publicKeyBase64URL],
            extraHeaders: headers)
        return try Self.decrypt(envelope: envelope, reply: reply,
                                privateKey: keyPair.privateKey, code: code)
    }

    private func phantomRequestObject(
        path: String, method: String, jsonBody: [String: Any]?,
        extraHeaders: [String: String]) async throws -> [String: Any] {
        let data = try await phantomRequest(path: path, method: method,
                                            jsonBody: jsonBody,
                                            extraHeaders: extraHeaders)
        guard let object = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any] else {
            throw PhantomError.unrecognizedResponse
        }
        return object
    }

    private func phantomRequest(path: String, method: String = "GET",
                                jsonBody: [String: Any]? = nil,
                                extraHeaders: [String: String] = [:])
        async throws -> Data {
        guard let url = URL(string: base + path) else {
            throw PhantomError.unrecognizedResponse
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        // 原版 request() 固定 headers + X-Device-ID/Token（缺了回 426）。
        for (field, value) in await APIClient.shared.authorizedHeaders() {
            req.setValue(value, forHTTPHeaderField: field)
        }
        for (field, value) in extraHeaders {
            req.setValue(value, forHTTPHeaderField: field)
        }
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

    // MARK: - 暫時 RSA 金鑰（原版 loadAuthorized 前段）

    private struct EphemeralKeyPair {
        var privateKey: SecKey
        var publicKeyBase64URL: String
    }

    // SPKI 前綴（原版 __const 24 bytes）：SEQUENCE + rsaEncryption OID +
    // BIT STRING header，後接 270-byte PKCS#1 RSAPublicKey。
    private static let spkiPrefix: [UInt8] = [
        0x30, 0x82, 0x01, 0x22, 0x30, 0x0d, 0x06, 0x09,
        0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01,
        0x01, 0x05, 0x00, 0x03, 0x82, 0x01, 0x0f, 0x00,
    ]

    private static func makeEphemeralKeyPair() throws -> EphemeralKeyPair {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: false,
            ],
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(
                attributes as CFDictionary, &error),
              let publicKey = SecKeyCopyPublicKey(privateKey),
              let raw = SecKeyCopyExternalRepresentation(
                publicKey, &error) as Data?,
              raw.count == 270 else {
            throw PhantomError.decryptionFailed
        }
        let spki = Data(spkiPrefix) + raw
        return EphemeralKeyPair(privateKey: privateKey,
                                publicKeyBase64URL: base64URLEncode(spki))
    }

    // MARK: - 解密（原版 decrypt）

    private static func decrypt(envelope: [String: Any],
                                reply: [String: Any],
                                privateKey: SecKey,
                                code: String) throws -> PhantomRouteResult {
        func fail() -> PhantomError { .unrecognizedResponse }
        guard (envelope["ok"] as? Bool) == true,
              (reply["ok"] as? Bool) == true,
              (envelope["cryptoVersion"] as? NSNumber)?.intValue == 2,
              (reply["cryptoVersion"] as? NSNumber)?.intValue == 2,
              (envelope["code"] as? String) == code,
              (reply["code"] as? String) == code,
              let envelopeTime = (envelope["serverTime"] as? NSNumber)?
                .doubleValue,
              let replyTime = (reply["serverTime"] as? NSNumber)?.doubleValue,
              envelopeTime.isFinite, replyTime.isFinite,
              envelopeTime > 0, envelopeTime <= replyTime,
              replyTime - envelopeTime <= 120_000 else {
            throw fail()
        }
        // 明文座標欄位出現在 envelope/reply 即拒絕（原版防降級檢查）。
        for key in ["route", "waits", "teleports"] {
            if envelope[key] != nil || reply[key] != nil { throw fail() }
        }
        guard let ivString = envelope["iv"] as? String,
              let aadString = envelope["aad"] as? String,
              let ciphertextString = envelope["ciphertext"] as? String,
              let wrappedKeyString = reply["wrappedKey"] as? String else {
            throw fail()
        }
        let iv = try bytes(ivString, max: 32)
        let aad = try bytes(aadString, max: 200)
        let ciphertext = try bytes(ciphertextString, max: 1_500_000)
        let wrappedKey = try bytes(wrappedKeyString, max: 400)
        guard iv.count == 12, wrappedKey.count == 256,
              ciphertext.count >= 17,
              aad == Data(("ac-phantom:v2:" + code).utf8) else {
            throw fail()
        }
        var error: Unmanaged<CFError>?
        guard let aesKeyData = SecKeyCreateDecryptedData(
                privateKey, .rsaEncryptionOAEPSHA256,
                wrappedKey as CFData, &error) as Data?,
              aesKeyData.count == 32 else {
            throw PhantomError.decryptionFailed
        }
        let plaintext: Data
        do {
            let nonce = try AES.GCM.Nonce(data: iv)
            let box = try AES.GCM.SealedBox(
                nonce: nonce,
                ciphertext: ciphertext.dropLast(16),
                tag: ciphertext.suffix(16))
            plaintext = try AES.GCM.open(
                box, using: SymmetricKey(data: aesKeyData),
                authenticating: aad)
        } catch {
            throw PhantomError.decryptionFailed
        }
        guard let route = try? JSONSerialization.jsonObject(with: plaintext)
                as? [String: Any],
              (route["code"] as? String) == code,
              let pairs = route["route"] as? [[NSNumber]] else {
            throw fail()
        }
        let points = pairs.compactMap { pair -> CoordinatePoint? in
            guard pair.count >= 2 else { return nil }
            let latitude = pair[0].doubleValue
            let longitude = pair[1].doubleValue
            guard latitude.isFinite, longitude.isFinite,
                  (-90.0...90.0).contains(latitude),
                  (-180.0...180.0).contains(longitude) else { return nil }
            return CoordinatePoint(latitude: latitude, longitude: longitude)
        }
        guard !points.isEmpty, points.count == pairs.count else {
            throw fail()
        }
        // 原版以 envelope.title 覆寫顯示名稱；沒有才用 route 的 title/label。
        let name = (envelope["title"] as? String)
            ?? (route["title"] as? String)
            ?? (route["label"] as? String)
            ?? "幻影路徑"
        let validUntil = (route["validUntil"] as? NSNumber)?.doubleValue
        if let validUntil, validUntil > 100_000_000_000,
           replyTime > 100_000_000_000, validUntil < replyTime {
            throw PhantomError.expired
        }
        return PhantomRouteResult(name: name, points: points,
                                  serverTime: replyTime,
                                  expiresAt: validUntil)
    }

    // 原版 bytes(_:max:)：base64url 解碼（-/_ 換回 +/、補 padding），
    // 解碼後長度不得超過 max，且重新編碼必須與輸入完全一致（canonical）。
    private static func bytes(_ string: String, max: Int) throws -> Data {
        var normalized = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = normalized.count % 4
        if remainder != 0 {
            normalized += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: normalized),
              data.count <= max,
              base64URLEncode(data) == string else {
            throw PhantomError.unrecognizedResponse
        }
        return data
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - 分享（猜測欄位，未經反組譯確認）

    func sharePhantom(name: String, points: [CoordinatePoint],
                      flower: Bool) async throws -> String {
        let body: [String: Any] = [
            "name": name,
            "flower": flower,
            "points": points.map { [$0.latitude, $0.longitude] },
        ]
        let data = try await phantomRequest(
            path: "/api/ios-mobile/phantom-share-v2",
            method: "POST", jsonBody: body,
            extraHeaders: ["X-Phantom-Protocol": "2"])
        guard let object = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              let code = (object["code"] as? String)
                ?? (object["id"] as? String) else {
            throw PhantomError.unrecognizedResponse
        }
        return code
    }
}
