import Foundation

// 原版伺服器 API client 骨架。
// 端點由原 IPA 字串確認：
//   https://mushgo-control.coco394.workers.dev
//   /api/ios-mobile/group/list、/api/ios-mobile/group/、
//   /api/ios-mobile/community、/api/ios-mobile/community/phantom-load、
//   /api/ios-mobile/route/share、/api/ios-mobile/route/、
//   /api/ios-mobile/register、/api/ios-mobile/identity/、
//   /api/ios-mobile/license/status、/api/ios-mobile/backup、
//   wss://mushgo-control.coco394.workers.dev/api/group/socket
// ⚠️ 請求/回應 JSON 欄位與身分驗證方式無法從字串確認，以下欄位為
// 寬鬆解碼（多種常見欄位名都接受），實際格式需用真實帳號流量驗證；
// 若伺服器要求授權（license/identity 綁定），未授權時會回錯誤，
// UI 會如實顯示，不會假裝載入成功。
//
// 身分驗證（2026-12-19 實機啾遊回 426 ios_mobile_access_denied 後查原版）：
// 原 IPA strings 證據：
//   - X- 開頭 header 只有 X-Phantom-Protocol / X-Phantom-Public-Key；
//     無 Authorization、無 User-Agent 字串 → 身分不是走標準授權 header。
//   - 端點有 /api/ios-mobile/register、/api/ios-mobile/capabilities、
//     /api/ios-mobile/identity/、/api/ios-mobile/license/status 等；
//     register 旁有字串 "freeway-ios-mobile:"、
//     "fwCloudIdentityEstablished"、Keychain service
//     "app.freeway.mobile.cloud-identity-v1"、
//     "FreeWayIdentity/recovery-v1.json"。
//   - 型別：PhantomClient.cloudIdentity() -> Identity、
//     MobileModel.refreshLicense(activate:redeemCode:)、LicenseReceipt /
//     LicenseLease（欄位名 token / expiresAt / receipt / leaseUntil）、
//     AppIdentity（更新檢查用，含 version / build）。
//   - CryptoKit 只用 SHA256 + AES.GCM，無非對稱簽章 → 身分應是
//     register 發給的對稱 token/識別，存 Keychain 後隨請求帶上。
// 猜測（無法從 strings 確認，需真實流量驗證）：register 的請求/回應欄位、
// token 隨請求傳遞的位置（header 名 / query / body）。以下寬鬆實作：
// 首次先 POST register（帶 deviceId + 版本 1.2.1 / build 161），
// 回應寬鬆撈 token/identityId/clientId 存起來，之後每個請求同時帶
// 版本與身分 header + query；收到 426 會清掉身分、重新 register 後重試一次。
// 若猜測錯誤，仍會回 426，UI 顯示友善訊息，不假裝成功。
struct GroupRoom: Identifiable, Equatable {
    var id: String
    var name: String
    var memberCount: Int
    var hostStatus: String
}

// 啾遊自取卡片（欄位對齊官方教學畫面；伺服器實際欄位名未驗證，見檔頭註解）。
struct CommunityMushroom: Identifiable, Equatable {
    var id: String
    var title: String
    var place: String
    var remainingText: String
    var category: String
    var point: CoordinatePoint?
    var publisher: String = ""      // 發布者（分享者 ID）
    var loadCount: Int = 0          // 載入人數
    var nodeCount: Int = 0          // 節點數
    var durationText: String = ""   // 例「2 小時 30 分」
    var bloomTimeText: String = ""  // 開花時間「HH:mm」（台灣時間），可能空
    var code: String = ""           // 幻影代碼，可能空
}

enum APIError: LocalizedError {
    case http(Int, String)
    case accessDenied          // 426 ios_mobile_access_denied
    case decoding
    case transport(String)

    // 只給使用者友善文字，不丟 raw JSON（body 僅供內部判斷）。
    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return "身分驗證未通過，請稍後再試。"
        case .http(let code, _):
            return "伺服器回應 \(code)，請稍後再試。"
        case .decoding:
            return "伺服器回應格式無法解析（協定欄位待驗證）。"
        case .transport(let message):
            return "連線失敗：\(message)"
        }
    }
}

final class APIClient {
    static let shared = APIClient()
    let baseURL = URL(string: "https://mushgo-control.coco394.workers.dev")!
    let groupSocketURL = URL(string: "wss://mushgo-control.coco394.workers.dev/api/group/socket")!

    // 原版已知值（Info.plist / MobileReleases.json）。
    static let appVersion = "1.2.1"
    static let appBuild = 161
    static let bundleID = "app.freeway.mobile.prototype"

    private init() {}

    // MARK: - 雲端身分（register / identity，格式為猜測，見檔頭註解）

    // key 名沿用原版字串：fwCloudIdentityEstablished 為原版旗標名；
    // 其餘以原版 Keychain service 名為前綴（重製版先存 UserDefaults）。
    private enum IdentityKey {
        static let established = "fwCloudIdentityEstablished"
        static let deviceID = "app.freeway.mobile.cloud-identity-v1.deviceId"
        static let token = "app.freeway.mobile.cloud-identity-v1.token"
        static let identityID = "app.freeway.mobile.cloud-identity-v1.identityId"
    }

    private var identityAttemptedThisLaunch = false

    private var deviceID: String {
        if let existing = UserDefaults.standard.string(forKey: IdentityKey.deviceID) {
            return existing
        }
        let generated = UUID().uuidString
        UserDefaults.standard.set(generated, forKey: IdentityKey.deviceID)
        return generated
    }

    private var identityToken: String? {
        UserDefaults.standard.string(forKey: IdentityKey.token)
    }

    private var identityID: String? {
        UserDefaults.standard.string(forKey: IdentityKey.identityID)
    }

    private var identityEstablished: Bool {
        UserDefaults.standard.bool(forKey: IdentityKey.established)
    }

    // 首次需要時先 register 取得身分；失敗不擋下後續請求，
    // 讓真正的端點錯誤如實浮現（每啟動最多自動試一次，426 時強制重試）。
    private func ensureIdentity(force: Bool = false) async {
        if identityEstablished && !force { return }
        if identityAttemptedThisLaunch && !force { return }
        identityAttemptedThisLaunch = true
        // 猜測欄位：原版字串確認有 deviceId / version / build / capabilities。
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let body: [String: Any] = [
            "deviceId": deviceID,
            "version": Self.appVersion,
            "build": Self.appBuild,
            "platform": "ios",
            "bundleId": Self.bundleID,
            "osVersion": "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            "capabilities": ["community", "group", "phantom", "route"],
        ]
        guard let data = try? await rawRequest(
                path: "/api/ios-mobile/register", method: "POST",
                jsonBody: body, includeIdentity: false),
              let object = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any] else { return }
        // 寬鬆撈身分欄位（可能巢狀在 identity/data 裡）。
        let scopes = [object,
                      object["identity"] as? [String: Any],
                      object["data"] as? [String: Any]].compactMap { $0 }
        for scope in scopes {
            if let token = scope["token"] as? String
                ?? scope["accessToken"] as? String, !token.isEmpty {
                UserDefaults.standard.set(token, forKey: IdentityKey.token)
            }
            if let id = scope["identityId"] as? String
                ?? scope["identityID"] as? String
                ?? scope["clientId"] as? String
                ?? scope["id"] as? String, !id.isEmpty {
                UserDefaults.standard.set(id, forKey: IdentityKey.identityID)
            }
        }
        UserDefaults.standard.set(true, forKey: IdentityKey.established)
    }

    private func clearIdentity() {
        UserDefaults.standard.set(false, forKey: IdentityKey.established)
        UserDefaults.standard.removeObject(forKey: IdentityKey.token)
        UserDefaults.standard.removeObject(forKey: IdentityKey.identityID)
    }

    // MARK: - 請求核心

    private func request(path: String, method: String = "GET",
                         jsonBody: [String: Any]? = nil) async throws -> Data {
        await ensureIdentity()
        do {
            return try await rawRequest(path: path, method: method,
                                        jsonBody: jsonBody,
                                        includeIdentity: true)
        } catch APIError.accessDenied {
            // 身分被拒：清掉舊身分、重新 register 後重試一次。
            clearIdentity()
            await ensureIdentity(force: true)
            return try await rawRequest(path: path, method: method,
                                        jsonBody: jsonBody,
                                        includeIdentity: true)
        }
    }

    private func rawRequest(path: String, method: String,
                            jsonBody: [String: Any]?,
                            includeIdentity: Bool) async throws -> Data {
        var components = URLComponents(
            url: baseURL.appendingPathComponent(path),
            resolvingAgainstBaseURL: false)!
        if includeIdentity {
            // 猜測：身分/版本也可能走 query，一併帶上（伺服器通常忽略多餘參數）。
            var query = [
                URLQueryItem(name: "deviceId", value: deviceID),
                URLQueryItem(name: "version", value: Self.appVersion),
                URLQueryItem(name: "build", value: String(Self.appBuild)),
            ]
            if let identityID {
                query.append(URLQueryItem(name: "identityId", value: identityID))
            }
            if let identityToken {
                query.append(URLQueryItem(name: "token", value: identityToken))
            }
            components.queryItems = query
        }
        var req = URLRequest(url: components.url!)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        // 猜測 header：原版無 User-Agent / 版本 header 字串，
        // 但 426 訊息明言「身分或版本未通過驗證」，故把已知版本帶上。
        let os = ProcessInfo.processInfo.operatingSystemVersion
        req.setValue("FreeWayMobile/\(Self.appVersion) (build \(Self.appBuild); iPhone; iOS \(os.majorVersion).\(os.minorVersion))",
                     forHTTPHeaderField: "User-Agent")
        req.setValue(Self.appVersion, forHTTPHeaderField: "X-App-Version")
        req.setValue(String(Self.appBuild), forHTTPHeaderField: "X-App-Build")
        if includeIdentity {
            req.setValue(deviceID, forHTTPHeaderField: "X-Device-Id")
            if let identityID {
                req.setValue(identityID, forHTTPHeaderField: "X-Identity-Id")
            }
            if let identityToken {
                req.setValue(identityToken, forHTTPHeaderField: "X-Identity-Token")
                req.setValue("Bearer \(identityToken)",
                             forHTTPHeaderField: "Authorization")
            }
        }
        if let jsonBody {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var body = jsonBody
            if includeIdentity {
                // 猜測：身分欄位也可能放 body；不覆蓋呼叫端已給的值。
                if body["deviceId"] == nil { body["deviceId"] = deviceID }
                if body["version"] == nil { body["version"] = Self.appVersion }
                if body["build"] == nil { body["build"] = Self.appBuild }
                if let identityID, body["identityId"] == nil {
                    body["identityId"] = identityID
                }
                if let identityToken, body["token"] == nil {
                    body["token"] = identityToken
                }
            }
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let body = String(decoding: data.prefix(200), as: UTF8.self)
            if http.statusCode == 426 || body.contains("ios_mobile_access_denied") {
                throw APIError.accessDenied
            }
            throw APIError.http(http.statusCode, body)
        }
        return data
    }

    // 寬鬆解析：回應可能是陣列，或 {items|rooms|list|data: [...]}。
    private func parseList(_ data: Data) throws -> [[String: Any]] {
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            throw APIError.decoding
        }
        if let array = object as? [[String: Any]] { return array }
        if let dict = object as? [String: Any] {
            for key in ["items", "rooms", "list", "data", "mushrooms", "posts"] {
                if let array = dict[key] as? [[String: Any]] { return array }
            }
        }
        throw APIError.decoding
    }

    private func string(_ dict: [String: Any], _ keys: [String]) -> String {
        for key in keys {
            if let value = dict[key] as? String, !value.isEmpty { return value }
            if let value = dict[key] as? NSNumber { return value.stringValue }
        }
        return ""
    }

    private func int(_ dict: [String: Any], _ keys: [String]) -> Int {
        for key in keys {
            if let value = dict[key] as? NSNumber { return value.intValue }
        }
        return 0
    }

    // MARK: - 團體

    func fetchGroupRooms() async throws -> [GroupRoom] {
        let data = try await request(path: "/api/ios-mobile/group/list")
        return try parseList(data).map { dict in
            GroupRoom(
                id: string(dict, ["id", "roomId", "code"]),
                name: string(dict, ["name", "title"]),
                memberCount: int(dict, ["memberCount", "members", "count"]),
                hostStatus: string(dict, ["hostStatus", "status"]))
        }
    }

    func createGroupRoom(name: String, password: String?) async throws {
        var body: [String: Any] = ["name": name]
        if let password, !password.isEmpty { body["password"] = password }
        _ = try await request(path: "/api/ios-mobile/group/",
                              method: "POST", jsonBody: body)
    }

    func joinGroupRoom(code: String, password: String?) async throws {
        var body: [String: Any] = ["code": code]
        if let password, !password.isEmpty { body["password"] = password }
        _ = try await request(path: "/api/ios-mobile/group/",
                              method: "POST", jsonBody: body)
    }

    // MARK: - 社群（啾遊／啾菇）

    func fetchCommunity() async throws -> [CommunityMushroom] {
        let data = try await request(path: "/api/ios-mobile/community")
        return try parseList(data).map { dict in
            var point: CoordinatePoint?
            if let lat = (dict["lat"] as? NSNumber)?.doubleValue
                ?? (dict["latitude"] as? NSNumber)?.doubleValue,
               let lng = (dict["lng"] as? NSNumber)?.doubleValue
                ?? (dict["longitude"] as? NSNumber)?.doubleValue {
                point = CoordinatePoint(latitude: lat, longitude: lng)
            }
            let rawID = string(dict, ["id", "code"])
            return CommunityMushroom(
                id: rawID.isEmpty ? UUID().uuidString : rawID,
                title: string(dict, ["title", "name", "type"]),
                place: string(dict, ["place", "location", "address"]),
                remainingText: string(dict, ["remaining", "remainingText", "expiresIn"]),
                category: string(dict, ["category", "kind", "type"]),
                point: point,
                publisher: string(dict, ["publisher", "sharer", "author"]),
                loadCount: int(dict, ["loadCount", "loads", "loadedCount"]),
                nodeCount: int(dict, ["nodeCount", "nodes", "pointsCount"]),
                durationText: durationText(dict),
                bloomTimeText: bloomTimeText(dict),
                code: string(dict, ["code", "phantomCode", "id"]))
        }
    }

    // duration 可能是「2 小時 30 分」文字，或分鐘數（數字）。
    private func durationText(_ dict: [String: Any]) -> String {
        let text = string(dict, ["durationText"])
        if !text.isEmpty { return text }
        if let minutes = (dict["duration"] as? NSNumber)?.intValue, minutes > 0 {
            let hours = minutes / 60
            let rest = minutes % 60
            if hours > 0 && rest > 0 { return "\(hours) 小時 \(rest) 分" }
            if hours > 0 { return "\(hours) 小時" }
            return "\(rest) 分"
        }
        return string(dict, ["duration"])
    }

    // bloomTime/bloomAt/flowerTime 可能是「HH:mm」、ISO8601 字串，
    // 或 epoch 秒/毫秒；一律正規化成台灣時間「HH:mm」，無法解析回空字串。
    private func bloomTimeText(_ dict: [String: Any]) -> String {
        for key in ["bloomTime", "bloomAt", "flowerTime"] {
            guard let value = dict[key] else { continue }
            if let number = value as? NSNumber {
                var seconds = number.doubleValue
                if seconds > 10_000_000_000 { seconds /= 1000 } // 毫秒
                if seconds > 0 {
                    return Self.taipeiTimeFormatter.string(
                        from: Date(timeIntervalSince1970: seconds))
                }
            }
            if let text = value as? String, !text.isEmpty {
                if text.range(of: #"^\d{1,2}:\d{2}"#,
                              options: .regularExpression) != nil {
                    return String(text.prefix(5))
                }
                if let date = ISO8601DateFormatter().date(from: text) {
                    return Self.taipeiTimeFormatter.string(from: date)
                }
            }
        }
        return ""
    }

    private static let taipeiTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Taipei")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    func publishCommunity(title: String, place: String,
                          point: CoordinatePoint?,
                          category: String = "",
                          sharerID: String = "",
                          bloomTime: String = "") async throws {
        var body: [String: Any] = ["title": title, "place": place]
        if let point {
            body["lat"] = point.latitude
            body["lng"] = point.longitude
        }
        if !category.isEmpty { body["category"] = category }
        if !sharerID.isEmpty {
            body["sharerID"] = sharerID
            body["publisher"] = sharerID
        }
        if !bloomTime.isEmpty { body["bloomTime"] = bloomTime }
        _ = try await request(path: "/api/ios-mobile/community",
                              method: "POST", jsonBody: body)
    }

    // MARK: - 路線分享

    func fetchSharedRoute(code: String) async throws -> [CoordinatePoint] {
        let data = try await request(path: "/api/ios-mobile/route/\(code)")
        guard let object = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any] else { throw APIError.decoding }
        return Self.parsePoints(object)
    }

    func shareRoute(name: String, points: [CoordinatePoint]) async throws -> String {
        let body: [String: Any] = [
            "name": name,
            "points": points.map { [$0.latitude, $0.longitude] },
        ]
        let data = try await request(path: "/api/ios-mobile/route/share",
                                     method: "POST", jsonBody: body)
        guard let object = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any] else { throw APIError.decoding }
        return string(object, ["code", "id", "url"])
    }

    static func parsePoints(_ dict: [String: Any]) -> [CoordinatePoint] {
        if let pairs = dict["points"] as? [[NSNumber]] {
            return pairs.compactMap { pair in
                guard pair.count >= 2 else { return nil }
                return CoordinatePoint(latitude: pair[0].doubleValue,
                                       longitude: pair[1].doubleValue)
            }
        }
        if let items = dict["points"] as? [[String: Any]] {
            return items.compactMap { item in
                guard let lat = (item["lat"] as? NSNumber)?.doubleValue
                        ?? (item["latitude"] as? NSNumber)?.doubleValue,
                      let lng = (item["lng"] as? NSNumber)?.doubleValue
                        ?? (item["longitude"] as? NSNumber)?.doubleValue
                else { return nil }
                return CoordinatePoint(latitude: lat, longitude: lng)
            }
        }
        return []
    }
}
