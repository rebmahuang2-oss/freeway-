import Foundation
import CoreLocation

struct CoordinatePoint: Codable, Identifiable, Equatable, Hashable {
    var id: UUID
    var latitude: Double
    var longitude: Double
    var name: String?

    init(id: UUID = UUID(), latitude: Double, longitude: Double, name: String? = nil) {
        self.id = id
        self.latitude = latitude
        self.longitude = longitude
        self.name = name
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var location: CLLocation {
        CLLocation(latitude: latitude, longitude: longitude)
    }

    func distance(to other: CoordinatePoint) -> CLLocationDistance {
        location.distance(from: other.location)
    }
}

enum RouteMode: String, CaseIterable, Codable {
    case single = "單點"
    case edit = "編輯"
    case flower = "種花"
    case jump = "跳躍"
}

struct SavedRoute: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var mode: RouteMode
    var points: [CoordinatePoint]
    var isFavorite: Bool
    var createdAt: Date
    // 教學「我的資料夾」：所屬資料夾、地點名稱、最後使用時間。
    var folderName: String
    var placeName: String
    var lastUsedAt: Date?

    init(id: UUID = UUID(), name: String, mode: RouteMode,
         points: [CoordinatePoint], isFavorite: Bool = false,
         createdAt: Date = Date(), folderName: String = "未分類",
         placeName: String = "", lastUsedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.mode = mode
        self.points = points
        self.isFavorite = isFavorite
        self.createdAt = createdAt
        self.folderName = folderName
        self.placeName = placeName
        self.lastUsedAt = lastUsedAt
    }

    // 舊版 library.json 沒有新欄位，缺欄位給預設值避免整包解碼失敗。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        // 舊版 library.json 可能有已刪除的模式（同心圓／排程），
        // 解不出來時降為編輯模式，不要讓整包路線庫解碼失敗。
        let modeRaw = try c.decodeIfPresent(String.self, forKey: .mode) ?? ""
        mode = RouteMode(rawValue: modeRaw) ?? .edit
        points = try c.decode([CoordinatePoint].self, forKey: .points)
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        folderName = try c.decodeIfPresent(String.self, forKey: .folderName) ?? "未分類"
        placeName = try c.decodeIfPresent(String.self, forKey: .placeName) ?? ""
        lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt)
    }

    var totalDistanceMeters: Double {
        guard points.count > 1 else { return 0 }
        return zip(points, points.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
    }
}

struct Landmark: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var point: CoordinatePoint
    var createdAt: Date

    init(id: UUID = UUID(), name: String, point: CoordinatePoint,
         createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.point = point
        self.createdAt = createdAt
    }
}

// 歷史紀錄（教學「我的資料夾」上方入口）。
struct HistoryEntry: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var pointCount: Int
    var usedAt: Date
    var routeID: UUID?

    init(id: UUID = UUID(), name: String, pointCount: Int,
         usedAt: Date = Date(), routeID: UUID? = nil) {
        self.id = id
        self.name = name
        self.pointCount = pointCount
        self.usedAt = usedAt
        self.routeID = routeID
    }
}
