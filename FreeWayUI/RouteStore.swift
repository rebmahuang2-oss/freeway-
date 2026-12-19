import Foundation
import Combine

// 資料夾／路線庫：本地儲存於 Application Support/FreeWay/library.json。
@MainActor
final class RouteStore: ObservableObject {
    @Published private(set) var routes: [SavedRoute] = []
    @Published private(set) var landmarks: [Landmark] = []
    @Published private(set) var schedules: [ScheduleEntry] = []
    @Published private(set) var folders: [String] = []
    @Published private(set) var history: [HistoryEntry] = []

    private struct LibraryFile: Codable {
        var routes: [SavedRoute]
        var landmarks: [Landmark]
        var schedules: [ScheduleEntry]
        var folders: [String]?
        var history: [HistoryEntry]?
    }

    private var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first!
        let dir = base.appendingPathComponent("FreeWay", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir,
                                                 withIntermediateDirectories: true)
        return dir.appendingPathComponent("library.json")
    }

    init() { loadFromDisk() }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: fileURL),
              let file = try? JSONDecoder().decode(LibraryFile.self, from: data)
        else { return }
        routes = file.routes
        landmarks = file.landmarks
        schedules = file.schedules
        folders = file.folders ?? []
        history = file.history ?? []
    }

    private func saveToDisk() {
        let file = LibraryFile(routes: routes, landmarks: landmarks,
                               schedules: schedules, folders: folders,
                               history: history)
        guard let data = try? JSONEncoder().encode(file) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    var favorites: [SavedRoute] { routes.filter(\.isFavorite) }

    func addRoute(name: String, mode: RouteMode, points: [CoordinatePoint]) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        routes.insert(SavedRoute(name: trimmed.isEmpty ? "未命名路線" : trimmed,
                                 mode: mode, points: points), at: 0)
        saveToDisk()
    }

    func deleteRoute(id: UUID) {
        routes.removeAll { $0.id == id }
        schedules.removeAll { $0.routeID == id }
        saveToDisk()
    }

    func toggleFavorite(id: UUID) {
        guard let i = routes.firstIndex(where: { $0.id == id }) else { return }
        routes[i].isFavorite.toggle()
        saveToDisk()
    }

    func route(id: UUID) -> SavedRoute? { routes.first { $0.id == id } }

    // 從座標文字匯入（每行「緯度,經度」），回傳匯入點數。
    @discardableResult
    func importRouteText(_ text: String, name: String, mode: RouteMode) -> Int {
        let points = CoordinateParser.parse(text)
        guard !points.isEmpty else { return 0 }
        addRoute(name: name, mode: mode, points: points)
        return points.count
    }

    func addLandmark(name: String, point: CoordinatePoint) {
        landmarks.insert(Landmark(name: name, point: point), at: 0)
        saveToDisk()
    }

    func deleteLandmark(id: UUID) {
        landmarks.removeAll { $0.id == id }
        saveToDisk()
    }

    // MARK: - 資料夾／多選／歷史（教學「我的資料夾」）

    func addFolder(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != "全部", trimmed != "未分類",
              !folders.contains(trimmed) else { return }
        folders.append(trimmed)
        saveToDisk()
    }

    func deleteFolder(name: String) {
        folders.removeAll { $0 == name }
        for i in routes.indices where routes[i].folderName == name {
            routes[i].folderName = "未分類"
        }
        saveToDisk()
    }

    func setFolder(ids: Set<UUID>, folder: String) {
        for i in routes.indices where ids.contains(routes[i].id) {
            routes[i].folderName = folder
        }
        saveToDisk()
    }

    func setMode(ids: Set<UUID>, mode: RouteMode) {
        for i in routes.indices where ids.contains(routes[i].id) {
            routes[i].mode = mode
        }
        saveToDisk()
    }

    func setFavorite(ids: Set<UUID>, value: Bool) {
        for i in routes.indices where ids.contains(routes[i].id) {
            routes[i].isFavorite = value
        }
        saveToDisk()
    }

    func deleteRoutes(ids: Set<UUID>) {
        routes.removeAll { ids.contains($0.id) }
        schedules.removeAll { ids.contains($0.routeID) }
        saveToDisk()
    }

    func duplicateRoute(id: UUID) {
        guard let route = route(id: id) else { return }
        var copy = route
        copy.id = UUID()
        copy.name = route.name + " 複製"
        copy.createdAt = Date()
        copy.lastUsedAt = nil
        routes.insert(copy, at: 0)
        saveToDisk()
    }

    func renameRoute(id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              let i = routes.firstIndex(where: { $0.id == id }) else { return }
        routes[i].name = trimmed
        saveToDisk()
    }

    func markUsed(id: UUID) {
        guard let i = routes.firstIndex(where: { $0.id == id }) else { return }
        routes[i].lastUsedAt = Date()
        history.insert(HistoryEntry(name: routes[i].name,
                                    pointCount: routes[i].points.count,
                                    routeID: id), at: 0)
        history = Array(history.prefix(100))
        saveToDisk()
    }

    func addSchedule(_ entry: ScheduleEntry) {
        schedules.append(entry)
        schedules.sort { $0.startMinutesFromMidnight < $1.startMinutesFromMidnight }
        saveToDisk()
    }

    func deleteSchedule(id: UUID) {
        schedules.removeAll { $0.id == id }
        saveToDisk()
    }
}
