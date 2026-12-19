import SwiftUI
import UIKit

// 我的資料夾：本地儲存的路線、地標、歷史紀錄與排程。
struct LibraryView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    private enum Segment: String, CaseIterable {
        case landmark = "地標"
        case route = "路線"
    }

    private enum SortMode: String, CaseIterable {
        case recent = "最近使用"
        case name = "名稱"
    }

    @State private var segment: Segment = .route
    @State private var search = ""
    @State private var sortMode: SortMode = .recent
    @State private var currentFolder = "全部"
    @State private var favoritesOnly = false
    @State private var multiSelect = false
    @State private var selectedIDs: Set<UUID> = []

    @State private var importMode: RouteMode?
    @State private var importText = ""
    @State private var importName = ""
    @State private var shareRoute: SavedRoute?
    @State private var renameTarget: SavedRoute?
    @State private var renameText = ""
    @State private var showSplitFieldAlert = false
    @State private var showEditMode = false
    @State private var showScheduleEditor = false
    @State private var showAddLandmark = false
    @State private var landmarkName = ""
    @State private var landmarkCoordinateText = ""

    private var filteredRoutes: [SavedRoute] {
        var routes = appState.store.routes
        if currentFolder != "全部" {
            routes = routes.filter { $0.folderName == currentFolder }
        }
        if favoritesOnly {
            routes = routes.filter(\.isFavorite)
        }
        let query = search.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            routes = routes.filter { route in
                if route.name.localizedCaseInsensitiveContains(query) { return true }
                if route.placeName.localizedCaseInsensitiveContains(query) { return true }
                if let first = route.points.first {
                    let spaced = String(format: "%.6f, %.6f",
                                        first.latitude, first.longitude)
                    let compact = String(format: "%.6f,%.6f",
                                         first.latitude, first.longitude)
                    if spaced.contains(query) || compact.contains(query) {
                        return true
                    }
                }
                return false
            }
        }
        switch sortMode {
        case .recent:
            routes.sort {
                ($0.lastUsedAt ?? $0.createdAt) > ($1.lastUsedAt ?? $1.createdAt)
            }
        case .name:
            routes.sort {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
        return routes
    }

    private var filteredLandmarks: [Landmark] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return appState.store.landmarks }
        return appState.store.landmarks.filter { landmark in
            if landmark.name.localizedCaseInsensitiveContains(query) { return true }
            let coordinate = String(format: "%.6f, %.6f",
                                    landmark.point.latitude,
                                    landmark.point.longitude)
            return coordinate.contains(query)
        }
    }

    private var renamePresented: Binding<Bool> {
        Binding(get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } })
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        HistoryView()
                    } label: {
                        Label("歷史紀錄", systemImage: "clock")
                    }
                    Picker("", selection: $segment) {
                        ForEach(Segment.allCases, id: \.self) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("搜尋名稱、地區或座標", text: $search)
                            .autocorrectionDisabled()
                        if !search.isEmpty {
                            Button {
                                search = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if segment == .route {
                    Section {
                        NavigationLink {
                            FolderPickerView(currentFolder: $currentFolder)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(.blue)
                                Text(currentFolder)
                            }
                        }
                        actionCard
                        if multiSelect {
                            multiSelectActions
                        } else {
                            Button {
                                importText = ""
                                importName = ""
                                importMode = .edit
                            } label: {
                                Text("＋ 加入路線到「\(currentFolder)」")
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }
                    Section("儲存的路線") {
                        if filteredRoutes.isEmpty {
                            Text("尚無符合的路線。用上方「加入路線」貼上座標匯入。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(filteredRoutes) { route in
                            routeCard(route)
                        }
                    }
                } else {
                    Section {
                        Button {
                            landmarkName = ""
                            landmarkCoordinateText = ""
                            showAddLandmark = true
                        } label: {
                            Text("＋ 加入地標").frame(maxWidth: .infinity)
                        }
                    }
                    Section("儲存的地標") {
                        if filteredLandmarks.isEmpty {
                            Text("尚無地標。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(filteredLandmarks) { landmark in
                            landmarkCard(landmark)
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
            .navigationTitle("我的資料夾")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        ForEach(SortMode.allCases, id: \.self) { mode in
                            Button {
                                sortMode = mode
                            } label: {
                                if sortMode == mode {
                                    Label(mode.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(mode.rawValue)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                    .accessibilityLabel("排序")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("關閉") { dismiss() }
                }
            }
            .sheet(item: $importMode) { mode in
                importSheet(mode: mode)
            }
            .sheet(item: $shareRoute) { route in
                SharePhantomView(route: route)
            }
            .sheet(isPresented: $showEditMode) {
                EditModeView(ids: selectedIDs) {
                    endMultiSelect()
                }
            }
            .sheet(isPresented: $showScheduleEditor) {
                ScheduleEditorView()
            }
            .sheet(isPresented: $showAddLandmark) {
                addLandmarkSheet
            }
            .alert("編輯路線名稱", isPresented: renamePresented) {
                TextField("路線名稱", text: $renameText)
                Button("儲存") {
                    if let target = renameTarget {
                        let name = renameText.trimmingCharacters(
                            in: .whitespaces)
                        if !name.isEmpty {
                            appState.store.renameRoute(id: target.id, name: name)
                        }
                    }
                    renameTarget = nil
                }
                Button("取消", role: .cancel) { renameTarget = nil }
            }
            .alert("分田", isPresented: $showSplitFieldAlert) {
                Button("好", role: .cancel) {}
            } message: {
                Text("分田需原版伺服器功能，尚未還原。")
            }
        }
    }

    // MARK: - 動作卡／多選

    private var actionCard: some View {
        HStack {
            Button {
                if multiSelect {
                    endMultiSelect()
                } else {
                    multiSelect = true
                    selectedIDs = []
                }
            } label: {
                Text(multiSelect ? "取消多選 (\(selectedIDs.count))" : "多選")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.blue)
            Spacer()
            Button {
                favoritesOnly.toggle()
            } label: {
                Text(favoritesOnly ? "★ 我的最愛" : "☆ 我的最愛")
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(favoritesOnly
                                ? Color.orange.opacity(0.2)
                                : Color.secondary.opacity(0.12),
                                in: Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(favoritesOnly ? .orange : .primary)
        }
    }

    private var multiSelectActions: some View {
        HStack(spacing: 14) {
            Button("全選") {
                selectedIDs = Set(filteredRoutes.map(\.id))
            }
            Menu("加入資料夾") {
                folderMenuButtons { folder in
                    appState.store.setFolder(ids: selectedIDs, folder: folder)
                    appState.statusMessage =
                        "已將 \(selectedIDs.count) 條路線加入「\(folder)」"
                    endMultiSelect()
                }
            }
            .disabled(selectedIDs.isEmpty)
            Button("最愛") {
                appState.store.setFavorite(ids: selectedIDs, value: true)
                appState.statusMessage =
                    "已將 \(selectedIDs.count) 條路線加入我的最愛"
                endMultiSelect()
            }
            .disabled(selectedIDs.isEmpty)
            Button("模式") {
                showEditMode = true
            }
            .disabled(selectedIDs.isEmpty)
            Spacer()
            Button("刪除", role: .destructive) {
                appState.store.deleteRoutes(ids: selectedIDs)
                endMultiSelect()
            }
            .foregroundStyle(.red)
            .disabled(selectedIDs.isEmpty)
        }
        .font(.subheadline)
        .buttonStyle(.plain)
    }

    private func endMultiSelect() {
        multiSelect = false
        selectedIDs = []
    }

    @ViewBuilder
    private func folderMenuButtons(action: @escaping (String) -> Void) -> some View {
        Button("未分類") { action("未分類") }
        ForEach(appState.store.folders.filter { $0 != "未分類" && $0 != "全部" },
                id: \.self) { folder in
            Button(folder) { action(folder) }
        }
    }

    // MARK: - 路線卡

    private func routeCard(_ route: SavedRoute) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if multiSelect {
                Image(systemName: selectedIDs.contains(route.id)
                      ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selectedIDs.contains(route.id)
                                     ? .blue : .secondary)
                    .padding(.top, 2)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(route.name).font(.headline)
                    Text(route.mode.rawValue)
                        .font(.caption2)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.15), in: Capsule())
                        .foregroundStyle(.blue)
                }
                if !route.placeName.isEmpty {
                    Text(route.placeName)
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let first = route.points.first {
                    Text(String(format: "首點 %.6f, %.6f",
                                first.latitude, first.longitude))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("\(route.points.count) 個路線點")
                    .font(.caption).foregroundStyle(.secondary)
                Text("使用 \(libraryDateString(route.lastUsedAt ?? route.createdAt))")
                    .font(.caption).foregroundStyle(.secondary)
                routeButtons(route)
                    .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if multiSelect {
                if selectedIDs.contains(route.id) {
                    selectedIDs.remove(route.id)
                } else {
                    selectedIDs.insert(route.id)
                }
            } else {
                appState.loadRoute(route)
            }
        }
    }

    private func routeButtons(_ route: SavedRoute) -> some View {
        HStack(spacing: 22) {
            Button {
                appState.loadRoute(route)
            } label: {
                Image(systemName: "play.circle.fill")
            }
            .accessibilityLabel("播放")
            Menu {
                Button("分享路徑", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string =
                        CoordinateParser.format(route.points)
                    appState.statusMessage = "已複製路線座標到剪貼簿"
                }
                Button("分享幻影連結", systemImage: "link") {
                    shareRoute = route
                }
                Button("複製", systemImage: "plus.square.on.square") {
                    appState.store.duplicateRoute(id: route.id)
                    appState.statusMessage = "已複製「\(route.name)」"
                }
                Button("分田", systemImage: "square.grid.2x2") {
                    showSplitFieldAlert = true
                }
                Button("導入種花路徑", systemImage: "leaf") {
                    appState.loadPoints(route.points, name: route.name,
                                        mode: .flower)
                }
                Button("導入跳躍路徑", systemImage: "arrow.up.forward") {
                    appState.loadPoints(route.points, name: route.name,
                                        mode: .jump)
                }
                Menu("加入資料夾") {
                    folderMenuButtons { folder in
                        appState.store.setFolder(ids: [route.id], folder: folder)
                        appState.statusMessage =
                            "已將「\(route.name)」加入「\(folder)」"
                    }
                }
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .accessibilityLabel("分享")
            Button {
                appState.store.toggleFavorite(id: route.id)
            } label: {
                Image(systemName: route.isFavorite ? "star.fill" : "star")
                    .foregroundStyle(.orange)
            }
            .accessibilityLabel("我的最愛")
            Button {
                renameText = route.name
                renameTarget = route
            } label: {
                Image(systemName: "pencil")
            }
            .accessibilityLabel("編輯")
            Button {
                appState.store.deleteRoute(id: route.id)
                selectedIDs.remove(route.id)
            } label: {
                Image(systemName: "xmark").foregroundStyle(.red)
            }
            .accessibilityLabel("刪除")
        }
        .buttonStyle(.plain)
        .font(.body)
    }

    // MARK: - 地標卡

    private func landmarkCard(_ landmark: Landmark) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "mappin.circle.fill").foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text(landmark.name).font(.headline)
                Text(String(format: "%.6f, %.6f",
                            landmark.point.latitude, landmark.point.longitude))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                appState.loadPoints([landmark.point], name: landmark.name,
                                    mode: .single)
            } label: {
                Image(systemName: "play.circle.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放")
            Button {
                appState.store.deleteLandmark(id: landmark.id)
            } label: {
                Image(systemName: "xmark").foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("刪除")
        }
        .contentShape(Rectangle())
        .onTapGesture {
            appState.loadPoints([landmark.point], name: landmark.name,
                                mode: .single)
        }
    }

    private var addLandmarkSheet: some View {
        NavigationStack {
            Form {
                Section("地標名稱") {
                    TextField("未命名地標", text: $landmarkName)
                }
                Section("座標（緯度,經度）") {
                    TextField("例如 25.033964, 121.564468",
                              text: $landmarkCoordinateText)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                }
                Button("加入地標") {
                    guard let point = CoordinateParser.parseSingle(
                        landmarkCoordinateText) else { return }
                    let name = landmarkName.trimmingCharacters(in: .whitespaces)
                    appState.store.addLandmark(
                        name: name.isEmpty ? "未命名地標" : name, point: point)
                    showAddLandmark = false
                }
                .disabled(CoordinateParser.parseSingle(
                    landmarkCoordinateText) == nil)
            }
            .navigationTitle("加入地標")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showAddLandmark = false }
                }
            }
        }
    }

    // MARK: - 座標匯入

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
                Button("匯入") {
                    let points = CoordinateParser.parse(importText)
                    guard !points.isEmpty else { return }
                    let name = importName.trimmingCharacters(in: .whitespaces)
                    let beforeIDs = Set(appState.store.routes.map(\.id))
                    appState.store.addRoute(
                        name: name.isEmpty ? "匯入路線" : name,
                        mode: mode, points: points)
                    let newIDs = Set(appState.store.routes.map(\.id))
                        .subtracting(beforeIDs)
                    if currentFolder != "全部", !newIDs.isEmpty {
                        appState.store.setFolder(ids: newIDs,
                                                 folder: currentFolder)
                        appState.statusMessage =
                            "已匯入路線到「\(currentFolder)」"
                    } else {
                        appState.statusMessage = "已匯入路線"
                    }
                    importText = ""
                    importName = ""
                    importMode = nil
                }
                .disabled(CoordinateParser.parse(importText).isEmpty)
            }
            .navigationTitle("加入路線到「\(currentFolder)」")
            .navigationBarTitleDisplayMode(.inline)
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

// MARK: - 歷史紀錄

private struct HistoryView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        List {
            if appState.store.history.isEmpty {
                Text("尚無歷史紀錄。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(appState.store.history) { entry in
                let route = entry.routeID.flatMap { appState.store.route(id: $0) }
                Button {
                    if let route {
                        appState.loadRoute(route)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name).foregroundStyle(.primary)
                        Text("\(entry.pointCount) 個點・\(libraryDateString(entry.usedAt))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(route == nil)
                .opacity(route == nil ? 0.5 : 1)
            }
        }
        .navigationTitle("歷史紀錄")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 選擇資料夾

private struct FolderPickerView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Binding var currentFolder: String
    @State private var showAddFolder = false
    @State private var newFolderName = ""

    private var customFolders: [String] {
        appState.store.folders.filter { $0 != "全部" && $0 != "未分類" }
    }

    var body: some View {
        List {
            folderRow("全部")
            folderRow("未分類")
            ForEach(customFolders, id: \.self) { folder in
                folderRow(folder)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            appState.store.deleteFolder(name: folder)
                            if currentFolder == folder {
                                currentFolder = "全部"
                            }
                        } label: {
                            Label("刪除", systemImage: "trash")
                        }
                    }
            }
            Section {
                Button {
                    newFolderName = ""
                    showAddFolder = true
                } label: {
                    Text("新增資料夾").frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle("選擇資料夾（資料夾左滑即可編輯）")
        .navigationBarTitleDisplayMode(.inline)
        .alert("新增資料夾", isPresented: $showAddFolder) {
            TextField("資料夾名稱", text: $newFolderName)
            Button("新增") {
                let name = newFolderName.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty, name != "全部" else { return }
                appState.store.addFolder(name: name)
                currentFolder = name
                dismiss()
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func folderRow(_ folder: String) -> some View {
        Button {
            currentFolder = folder
            dismiss()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "folder.fill").foregroundStyle(.blue)
                Text(folder).foregroundStyle(.primary)
                Spacer()
                if currentFolder == folder {
                    Image(systemName: "checkmark").foregroundStyle(.blue)
                }
            }
        }
    }
}

// MARK: - 編輯模式（多選套用）

private struct EditModeView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let ids: Set<UUID>
    var onDone: () -> Void

    private enum ModeChoice: String, CaseIterable {
        case general = "一般路徑"
        case flower = "種花路徑"
        case jump = "跳躍路徑"

        var routeMode: RouteMode {
            switch self {
            case .general: return .edit
            case .flower: return .flower
            case .jump: return .jump
            }
        }
    }

    @State private var choice: ModeChoice = .general

    var body: some View {
        NavigationStack {
            Form {
                Picker("", selection: $choice) {
                    ForEach(ModeChoice.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                Section {
                    Text("儲存後這 \(ids.count) 條都套用這份設定（各自原本的設定會被蓋掉）。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("按 ▶ 照原本方式載入一般路徑，使用主畫面的速度與模式。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("編輯模式・已選 \(ids.count) 條")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") {
                        appState.store.setMode(ids: ids, mode: choice.routeMode)
                        appState.statusMessage =
                            "已將 \(ids.count) 條路線設為\(choice.rawValue)"
                        onDone()
                        dismiss()
                    }
                    .disabled(ids.isEmpty)
                }
            }
        }
    }
}

// MARK: - 排程編輯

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

// MARK: - 日期格式

private let libraryDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy/MM/dd HH:mm:ss"
    return formatter
}()

private func libraryDateString(_ date: Date) -> String {
    libraryDateFormatter.string(from: date)
}
