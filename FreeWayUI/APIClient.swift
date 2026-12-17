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
struct GroupRoom: Identifiable, Equatable {
    var id: String
    var name: String
    var memberCount: Int
    var hostStatus: String
}

struct CommunityMushroom: Identifiable, Equatable {
    var id: String
    var title: String
    var place: String
    var remainingText: String
    var category: String
    var point: CoordinatePoint?
}

enum APIError: LocalizedError {
    case http(Int, String)
    case decoding
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .http(let code, let body):
            return "伺服器回應 \(code)\(body.isEmpty ? "" : "：\(body)")"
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

    private init() {}

    private func request(path: String, method: String = "GET",
                         jsonBody: [String: Any]? = nil) async throws -> Data {
        var req = URLRequest(url: baseURL.appendingPathComponent(path))
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let jsonBody {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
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
            return CommunityMushroom(
                id: string(dict, ["id", "code"]),
                title: string(dict, ["title", "name", "type"]),
                place: string(dict, ["place", "location", "address"]),
                remainingText: string(dict, ["remaining", "remainingText", "expiresIn"]),
                category: string(dict, ["category", "kind", "type"]),
                point: point)
        }
    }

    func publishCommunity(title: String, place: String,
                          point: CoordinatePoint?) async throws {
        var body: [String: Any] = ["title": title, "place": place]
        if let point {
            body["lat"] = point.latitude
            body["lng"] = point.longitude
        }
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
