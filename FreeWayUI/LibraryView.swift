import SwiftUI
import UIKit

// 資料夾／路線庫：本地儲存的路線、地標與排程。
struct LibraryView: View {
    @EnvironmentObject private var appState: AppState
    @State private var search = ""
    @State private var importMode: RouteMode?
    @State private var importText = ""
    @State private var importName = ""
    @State private var showScheduleEditor = false

    private var filteredRoutes: [SavedRoute] {
        let routes = appState.store.routes
        guard !search.isEmpty else { return routes }
        return routes.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            List {
                if !appState.store.favorites.isEmpty {
                    Section("我的最愛") {
                        ForEach(appState.store.favorites) { route in
                            routeRow(route)
                        }
                    }
                }
                Section("路線") {
                    if filteredRoutes.isEmpty {
                        Text("尚無路線。用右上角 + 貼上座標匯入，或在地圖載入後儲存。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(filteredRoutes) { route in
                        routeRow(route)
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            appState.store.deleteRoute(id: filteredRoutes[index].id)
                        }
                    }
                }
                Section("地標") {
                    ForEach(appState.store.landmarks) { landmark in
                        Button {
                            appState.loadPoints([landmark.point],
                                                name: landmark.name,
                                                mode: .single)
                        } label: {
                            Label(landmark.name, systemImage: "mappin.circle")
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            appState.store.deleteLandmark(
                                id: appState.store.landmarks[index].id)
                        }
                    }
                }
                Section("排程") {
                    ForEach(appState.store.schedules) { entry in
                        HStack {
                            Text(String(format: "%02d:%02d",
                                        entry.startMinutesFromMidnight / 60,
                                        entry.startMinutesFromMidnight % 60))
                                .font(.headline)
                            Text(entry.routeName)
                            Spacer()
                            if entry.repeatsDaily {
                                Text("每天").font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            appState.store.deleteSchedule(
                                id: appState.store.schedules[index].id)
                        }
                    }
                    Button("新增排程", systemImage: "clock.badge.plus") {
                        showScheduleEditor = true
                    }
                    .disabled(appState.store.routes.isEmpty)
                }
            }
            .navigationTitle("路線庫")
            .searchable(text: $search, prompt: "搜尋路線或地標")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("導入跳躍路徑", systemImage: "square.and.arrow.down") {
                            importMode = .jump
                        }
                        Button("導入種花路徑", systemImage: "leaf") {
                            importMode = .flower
                        }
                        Button("貼上座標", systemImage: "doc.on.clipboard") {
                            importText = UIPasteboard.general.string ?? ""
                            importMode = .edit
                        }
                    } label: { Image(systemName: "plus") }
                }
            }
            .sheet(item: $importMode) { mode in
                importSheet(mode: mode)
            }
            .sheet(isPresented: $showScheduleEditor) {
                ScheduleEditorView()
            }
        }
    }

    private func routeRow(_ route: SavedRoute) -> some View {
        HStack {
            Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                .foregroundStyle(.blue)
            VStack(alignment: .leading) {
                Text(route.name)
                Text("\(route.mode.rawValue)・\(route.points.count) 點 · 約 \(String(format: "%.1f", route.totalDistanceMeters / 1000)) 公里")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                appState.store.toggleFavorite(id: route.id)
            } label: {
                Image(systemName: route.isFavorite ? "star.fill" : "star")
                    .foregroundStyle(.orange)
            }
            .buttonStyle(.plain)
            Button { appState.loadRoute(route) } label: {
                Image(systemName: "play.circle")
            }
            .buttonStyle(.plain)
        }
        .contentShape(Rectangle())
        .onTapGesture { appState.loadRoute(route) }
    }

    private func importSheet(mode: RouteMode) -> some View {
        NavigationStack {
            Form {
                Section("路線名稱") {
                    TextField("未命名路線", text: $importName)
                }
                Section("座標（每行一組：緯度,經度）") {
                    TextEditor(text: $importText).frame(minHeight: 160)
                    let count = CoordinateParser.parse(importText).count
                    Text("偵測到 \(count) 個座標")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("匯入並載入") {
                    let points = CoordinateParser.parse(importText)
                    guard !points.isEmpty else { return }
                    let name = importName.isEmpty ? "匯入路線" : importName
                    appState.store.addRoute(name: name, mode: mode,
                                            points: points)
                    appState.loadPoints(points, name: name, mode: mode)
                    importText = ""
                    importName = ""
                    importMode = nil
                }
                .disabled(CoordinateParser.parse(importText).isEmpty)
            }
            .navigationTitle("導入\(mode.rawValue)路徑")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { importMode = nil }
                }
            }
        }
    }
}

extension RouteMode: Identifiable {
    public var id: String { rawValue }
}

struct ScheduleEditorView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var selectedRouteID: UUID?
    @State private var startTime = Date()
    @State private var repeatsDaily = true

    var body: some View {
        NavigationStack {
            Form {
                Picker("路線", selection: $selectedRouteID) {
                    ForEach(appState.store.routes) { route in
                        Text(route.name).tag(Optional(route.id))
                    }
                }
                DatePicker("開始時間", selection: $startTime,
                           displayedComponents: .hourAndMinute)
                Toggle("每天重複", isOn: $repeatsDaily)
                Button("新增排程") {
                    guard let id = selectedRouteID ?? appState.store.routes.first?.id,
                          let route = appState.store.route(id: id) else { return }
                    let components = Calendar.current.dateComponents(
                        [.hour, .minute], from: startTime)
                    let minutes = (components.hour ?? 0) * 60
                        + (components.minute ?? 0)
                    appState.store.addSchedule(ScheduleEntry(
                        routeID: route.id, routeName: route.name,
                        startMinutesFromMidnight: minutes,
                        repeatsDaily: repeatsDaily))
                    dismiss()
                }
            }
            .navigationTitle("新增排程")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
