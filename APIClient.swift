import Foundation
import CryptoKit
import Security

// 原版伺服器 API client。
// 端點：https://mushgo-control.coco394.workers.dev/api/ios-mobile/...
//
// 身分協定（2026-12-20 由原版 IPA 反組譯 PhantomClient.request /
// register / readOrRegisterIdentity / fingerprint 確認，並 curl 實測）：
//   - 每個請求固定 headers（缺了就回 426 ios_mobile_access_denied，
//     已實測：無 headers 打 capabilities = 426）：
//       Content-Type: application/json
//       X-App-Product: IOS_MOBILE
//       X-App-Version: 1.0.0-ios.2   （協定版號，不是 App 版號 1.2.1）
//       X-App-Build: <CFBundleVersion>（原版 161）
//     有身分時再加 X-Device-ID / X-Device-Token。
//     原版不送自訂 User-Agent / Authorization。
//   - capabilities 實測 200：{ok,product:"IOS_MOBILE",
//     version:"1.0.0-ios.2",licenseProtocol:1,cryptoVersion:2,
//     enabled:true,directImportOnly:true,shareProtocol:1,
//     communityProtocol:1,shareSettingsProtocol:2,groupProtocol:1}
//   - 身分建立：本機產生 32-byte 隨機 seed（Keychain service
//     app.freeway.mobile.cloud-identity-v1、account "seed"），
//     fingerprint = hex(SHA256("freeway-ios-mobile:" + seed))，
//     POST /api/ios-mobile/register body {"fingerprint": ...}，
//     回應 {ok, product:"IOS_MOBILE", deviceId:"IM-<32 hex>",
//     deviceToken:"<48 hex>"}（原版以 regex 驗證這三項）。
//     Identity{deviceID, token} JSON 存 Keychain account "identity"，
//     並設 UserDefaults fwCloudIdentityEstablished。
//   - 受保護端點無身分實測回 401 ios_mobile_access_denied（非 426）；
//     426 是 headers/版本不對。license 與身分是兩回事：register
//     不需付費授權，license/status 回 LicenseReceipt
//     {product,ok,deviceId,status,allowed,activatedAt,expiresAt,
//     serverTime,leaseUntil,displayId} 決定定位等授權功能。
//   - 啾遊列表：GET /api/ios-mobile/community/feed?kind=<kind>
//     （kind: mushroom/pure/postcard/flower；分頁 before/lastId），
//     回應 {items:[...], hasMore, serverTime}；item 欄位含 code、
//     name/title、publisherName、region、kind/subtype、createdAt、
//     expiresAt/validUntil。GET /community 本身實測 404。
//   - 團體列表：GET /api/ios-mobile/group/list?scope=all（+cursor）。
//   - 分享者 profile（2026-12-21 反組譯 community() 呼叫點確認）：
//     community(path, body) = /api/ios-mobile/community + path；
//     讀取 GET /community/profile、建立/更名 POST /community/profile
//     body {"nickname": 名稱}（CommunityProfileView.load/save）。
//     只存本地名稱不算建立，蘑菇 feed 會回 409「請先建立分享者 ID」。
//   - 團種加入/建立：POST /api/ios-mobile/group/join、/group/create
//     body 含 roomId/password（反組譯小字串確認）。
// ⚠️ register/community 的 POST/帶身分回應未能在本機 curl 驗證
// （沙箱 POST 核准逾時，見交付回報）；格式依反組譯還原，
// 需實機驗證。伺服器回錯誤時 UI 如實顯示，不假裝成功。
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
            return "手機版身分或版本未通過驗證（伺服器拒絕），請重新整理再試。"
        case .http(let code, let body):
            // 顯示伺服器 message 欄位（如 409 原因），不丟 raw JSON。
            if let data = body.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data)
                   as? [String: Any],
               let message = obj["message"] as? String, !message.isEmpty {
                return "伺服器回應 \(code)：\(message)"
            }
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

    // MARK: - 雲端身分（register，格式見檔頭註解）

    private struct Identity: Codable {
        var deviceID: String
        var token: String
    }

    private static let keychainService = "app.freeway.mobile.cloud-identity-v1"

    private var cachedIdentity: Identity?
    private var identityTask: Task<Identity?, Never>?

    // 原版固定 headers；X-App-Build 讀實際 CFBundleVersion。
    static var appHeaders: [String: String] {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion")
            as? String ?? String(appBuild)
        return [
            "Content-Type": "application/json",
            "X-App-Product": "IOS_MOBILE",
            "X-App-Version": "1.0.0-ios.2",
            "X-App-Build": build,
        ]
    }

    // 給 PhantomClient 共用：確保身分後回傳完整 headers。
    func authorizedHeaders() async -> [String: String] {
        var headers = Self.appHeaders
        if let identity = await ensureIdentity() {
            headers["X-Device-ID"] = identity.deviceID
            headers["X-Device-Token"] = identity.token
        }
        return headers
    }

    private func ensureIdentity(forceRegister: Bool = false) async -> Identity? {
        if !forceRegister, let cachedIdentity { return cachedIdentity }
        if !forceRegister, let stored = Self.loadIdentity() {
            cachedIdentity = stored
            return stored
        }
        if let identityTask, !forceRegister {
            return await identityTask.value
        }
        let task = Task<Identity?, Never> { [weak self] in
            guard let self else { return nil }
            let registered = try? await self.register()
            if let registered {
                self.cachedIdentity = registered
                Self.saveIdentity(registered)
                UserDefaults.standard.set(
                    true, forKey: "fwCloudIdentityEstablished")
            }
            return registered
        }
        identityTask = task
        let result = await task.value
        identityTask = nil
        return result
    }

    // POST /register {"fingerprint": hex(SHA256("freeway-ios-mobile:"+seed))}
    private func register() async throws -> Identity {
        let seed = Self.loadOrCreateSeed()
        var material = Data("freeway-ios-mobile:".utf8)
        material.append(seed)
        let fingerprint = SHA256.hash(data: material)
            .map { String(format: "%02x", $0) }.joined()
        let data = try await rawRequest(
            path: "/api/ios-mobile/register", method: "POST",
            jsonBody: ["fingerprint": fingerprint], identity: nil)
        guard let object = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              (object["ok"] as? Bool) == true,
              (object["product"] as? String) == "IOS_MOBILE",
              let deviceID = object["deviceId"] as? String,
              let token = object["deviceToken"] as? String,
              deviceID.range(of: #"^IM-[a-f0-9]{32}$"#,
                             options: .regularExpression) != nil,
              token.range(of: #"^[a-f0-9]{48}$"#,
                          options: .regularExpression) != nil
        else { throw APIError.decoding }
        return Identity(deviceID: deviceID, token: token)
    }

    // MARK: Keychain（service/account 沿用原版）

    private static func keychainRead(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item)
                == errSecSuccess else { return nil }
        return item as? Data
    }

    private static func keychainWrite(account: String, data: Data) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String]
            = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    private static func loadIdentity() -> Identity? {
        guard let data = keychainRead(account: "identity") else { return nil }
        return try? JSONDecoder().decode(Identity.self, from: data)
    }

    private static func saveIdentity(_ identity: Identity) {
        if let data = try? JSONEncoder().encode(identity) {
            keychainWrite(account: "identity", data: data)
        }
    }

    private static func loadOrCreateSeed() -> Data {
        if let seed = keychainRead(account: "seed"), seed.count == 32 {
            return seed
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let seed = Data(bytes)
        keychainWrite(account: "seed", data: seed)
        return seed
    }

    // MARK: - 請求核心

    private func request(path: String, method: String = "GET",
                         jsonBody: [String: Any]? = nil) async throws -> Data {
        let identity = await ensureIdentity()
        do {
            return try await rawRequest(path: path, method: method,
                                        jsonBody: jsonBody,
                                        identity: identity)
        } catch APIError.accessDenied {
            // 身分被拒（401/426）：以同一 seed 重新 register 後重試一次。
            cachedIdentity = nil
            let refreshed = await ensureIdentity(forceRegister: true)
            return try await rawRequest(path: path, method: method,
                                        jsonBody: jsonBody,
                                        identity: refreshed)
        }
    }

    private func rawRequest(path: String, method: String,
                            jsonBody: [String: Any]?,
                            identity: Identity?) async throws -> Data {
        guard let url = URL(string: baseURL.absoluteString + path) else {
            throw APIError.decoding
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        for (field, value) in Self.appHeaders {
            req.setValue(value, forHTTPHeaderField: field)
        }
        if let identity, !identity.deviceID.isEmpty {
            req.setValue(identity.deviceID, forHTTPHeaderField: "X-Device-ID")
            req.setValue(identity.token, forHTTPHeaderField: "X-Device-Token")
        }
        if let jsonBody {
            req.httpBody = try? JSONSerialization.data(withJSONObject: jsonBody)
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
            if http.statusCode == 426 || http.statusCode == 401
                || body.contains("ios_mobile_access_denied") {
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
        let data = try await request(path: "/api/ios-mobile/group/list?scope=all")
        return try parseList(data).map { dict in
            GroupRoom(
                id: string(dict, ["id", "roomId", "code"]),
                name: string(dict, ["name", "title"]),
                memberCount: int(dict, ["memberCount", "members", "count"]),
                hostStatus: string(dict, ["hostStatus", "status"]))
        }
    }

    // 團種：分享到啾遊自取的團體種花房間（原版 /group/list?，kind=group）。
    func fetchGroupCards() async throws -> [CommunityMushroom] {
        let rooms = try await fetchGroupRooms()
        return rooms.map { room in
            CommunityMushroom(
                id: room.id.isEmpty ? UUID().uuidString : room.id,
                title: room.name.isEmpty ? "團種房間" : room.name,
                place: room.hostStatus,
                remainingText: "",
                category: "團種",
                point: nil,
                publisher: "",
                loadCount: room.memberCount,
                nodeCount: 0,
                durationText: "",
                bloomTimeText: "",
                code: "")
        }
    }

    func createGroupRoom(name: String, password: String?) async throws {
        var body: [String: Any] = ["title": name, "name": name]
        if let password, !password.isEmpty { body["password"] = password }
        _ = try await request(path: "/api/ios-mobile/group/create",
                              method: "POST", jsonBody: body)
    }

    // 原版 POST /group/join，body 欄位 roomId（+password）。
    func joinGroupRoom(code: String, password: String?) async throws {
        var body: [String: Any] = ["roomId": code]
        if let password, !password.isEmpty { body["password"] = password }
        _ = try await request(path: "/api/ios-mobile/group/join",
                              method: "POST", jsonBody: body)
    }

    // MARK: - 分享者 profile（伺服器建立，見檔頭註解）

    // GET /community/profile；回傳伺服器已建立的 nickname，尚未建立回 nil。
    func fetchCommunityProfile() async throws -> String? {
        let data = try await request(path: "/api/ios-mobile/community/profile")
        guard let object = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any] else { return nil }
        let nickname = string(object, ["nickname", "name"])
        if !nickname.isEmpty { return nickname }
        if let profile = object["profile"] as? [String: Any] {
            let nested = string(profile, ["nickname", "name"])
            if !nested.isEmpty { return nested }
        }
        return nil
    }

    // POST /community/profile {"nickname": ...}；回傳伺服器確認的名稱。
    @discardableResult
    func saveCommunityProfile(nickname: String) async throws -> String {
        let data = try await request(
            path: "/api/ios-mobile/community/profile",
            method: "POST", jsonBody: ["nickname": nickname])
        if let object = try? JSONSerialization.jsonObject(with: data)
            as? [String: Any] {
            let confirmed = string(object, ["nickname", "name"])
            if !confirmed.isEmpty { return confirmed }
            if let profile = object["profile"] as? [String: Any] {
                let nested = string(profile, ["nickname", "name"])
                if !nested.isEmpty { return nested }
            }
        }
        return nickname
    }

    // MARK: - 社群（啾遊／啾菇）

    // kind: mushroom（蘑菇）/ pure（純點）/ postcard（美片）/ flower（採果）；團種=group 房間
    func fetchCommunity(kind: String = "mushroom") async throws -> [CommunityMushroom] {
        let data = try await request(
            path: "/api/ios-mobile/community/feed?kind=\(kind)")
        return try parseList(data).map { dict in
            var point: CoordinatePoint?
            if let lat = (dict["lat"] as? NSNumber)?.doubleValue
                ?? (dict["latitude"] as? NSNumber)?.doubleValue,
               let lng = (dict["lng"] as? NSNumber)?.doubleValue
                ?? (dict["longitude"] as? NSNumber)?.doubleValue {
                point = CoordinatePoint(latitude: lat, longitude: lng)
            } else if let points = Self.parsePoints(dict).first {
                point = points
            }
            let rawID = string(dict, ["id", "code"])
            return CommunityMushroom(
                id: rawID.isEmpty ? UUID().uuidString : rawID,
                title: string(dict, ["title", "name", "type"]),
                place: string(dict, ["place", "location", "address", "region"]),
                remainingText: string(dict, ["remaining", "remainingText", "expiresIn"]),
                category: string(dict, ["subtype", "category", "kind", "type"]),
                point: point,
                publisher: string(dict, ["publisherName", "publisher", "sharer", "author"]),
                loadCount: int(dict, ["loadCount", "loads", "loadedCount"]),
                nodeCount: int(dict, ["pointCount", "nodeCount", "nodes", "pointsCount"]),
                durationText: durationText(dict),
                bloomTimeText: bloomTimeText(dict),
                // 原版 loadPhantom：item["id"] 非空用 id，否則用 item["code"]，
                // 再交給 loadCommunityPhantom（POST community/phantom-load），
                // 不是 GET /phantom/<id>（那是幻影連結代碼，會 404）。
                code: string(dict, ["id", "code"]))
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
