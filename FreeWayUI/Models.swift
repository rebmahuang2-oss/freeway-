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
    case concentric = "同心圓"
    case schedule = "排程"
}

struct SavedRoute: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var mode: RouteMode
    var points: [CoordinatePoint]
    var isFavorite: Bool
    var createdAt: Date

    init(id: UUID = UUID(), name: String, mode: RouteMode,
         points: [CoordinatePoint], isFavorite: Bool = false,
         createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.mode = mode
        self.points = points
        self.isFavorite = isFavorite
        self.createdAt = createdAt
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

struct ScheduleEntry: Codable, Identifiable, Equatable {
    var id: UUID
    var routeID: UUID
    var routeName: String
    var startMinutesFromMidnight: Int
    var repeatsDaily: Bool

    init(id: UUID = UUID(), routeID: UUID, routeName: String,
         startMinutesFromMidnight: Int, repeatsDaily: Bool = true) {
        self.id = id
        self.routeID = routeID
        self.routeName = routeName
        self.startMinutesFromMidnight = startMinutesFromMidnight
        self.repeatsDaily = repeatsDaily
    }
}
