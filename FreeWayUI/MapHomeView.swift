import SwiftUI
import UIKit
import MapKit

// 依使用者提供的原版截圖重建主畫面（版面不改），按鈕接上 RouteEngine。
struct MapHomeView: View {
    @EnvironmentObject private var deepLink: DeepLinkHandler
    @EnvironmentObject private var appState: AppState
    @Binding var showSettings: Bool
    @State private var camera: MapCameraPosition = .automatic
    @State private var cardExpanded = true
    @State private var searchText = ""
    @State private var showJumpSettings = false
    @State private var showSaveRoute = false
    @State private var saveName = ""
    private let teal = Color(red: 0, green: 0.45, blue: 0.62)

    private var engine: RouteEngine { appState.engine }

    var body: some View {
        ZStack(alignment: .bottom) {
            Map(position: $camera) {
                if engine.points.count > 1 {
                    MapPolyline(coordinates: engine.points.map(\.coordinate))
                        .stroke(teal, lineWidth: 3)
                }
                ForEach(Array(engine.points.enumerated()), id: \.element.id) { index, point in
                    Marker(index == 0 ? "起點" : "\(index + 1)",
                           systemImage: index == engine.currentIndex
                               ? "location.fill" : "mappin",
                           coordinate: point.coordinate)
                        .tint(index == engine.currentIndex ? .orange : teal)
                }
                if let current = engine.currentPosition {
                    Annotation("目前位置", coordinate: current.coordinate) {
                        Image(systemName: "location.north.circle.fill")
                            .font(.title2).foregroundStyle(.blue)
                            .background(Circle().fill(.white))
                    }
                }
                UserAnnotation()
            }
            .ignoresSafeArea()
            .onChange(of: engine.points.count) { _, _ in
                guard let first = engine.points.first else { return }
                camera = .region(MKCoordinateRegion(
                    center: first.coordinate,
                    latitudinalMeters: 1500, longitudinalMeters: 1500))
            }
            VStack(spacing: 10) {
                searchBar
                statusRow
                modeRow
                Spacer()
                HStack {
                    Button { appState.restoreGPS() } label: {
                        Label("恢復 GPS", systemImage: "location.north.fill")
                            .font(.subheadline.bold()).foregroundStyle(.orange)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().stroke(.orange))
                    }
                    Spacer()
                    Button { engine.removeLastPoint() } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .frame(width: 48, height: 48)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                }
                .padding(.trailing, 76)
                infoCard
            }
            .padding(.horizontal, 12)
        }
        .sheet(isPresented: $showJumpSettings) {
            NavigationStack { JumpSettingsView() }
        }
        .alert("儲存路線", isPresented: $showSaveRoute) {
            TextField("路線名稱", text: $saveName)
            Button("儲存") { appState.saveCurrentRoute(name: saveName) }
            Button("取消", role: .cancel) { }
        }
    }

    private var searchBar: some View {
        HStack {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("地點、地址或緯度, 經度", text: $searchText)
                    .submitLabel(.search)
                    .onSubmit { performSearch() }
                Spacer()
            }
            .padding(12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill").foregroundStyle(teal)
                    .frame(width: 48, height: 48)
                    .background(.ultraThinMaterial, in: Circle())
            }
        }
    }

    private func performSearch() {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        if let point = CoordinateParser.parseSingle(query) {
            appState.loadPoints([point], name: "搜尋座標", mode: .single)
            camera = .region(MKCoordinateRegion(
                center: point.coordinate,
                latitudinalMeters: 1000, longitudinalMeters: 1000))
            return
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        Task {
            if let response = try? await MKLocalSearch(request: request).start(),
               let item = response.mapItems.first {
                let coordinate = item.placemark.coordinate
                let point = CoordinatePoint(latitude: coordinate.latitude,
                                            longitude: coordinate.longitude,
                                            name: item.name)
                appState.loadPoints([point], name: item.name ?? query,
                                    mode: .single)
                camera = .region(MKCoordinateRegion(
                    center: coordinate,
                    latitudinalMeters: 1000, longitudinalMeters: 1000))
            } else {
                appState.statusMessage = "找不到「\(query)」"
            }
        }
    }

    private var statusRow: some View {
        HStack(spacing: 16) {
            Label(engine.isRunning ? "路線執行中"
                    : (engine.state == .paused ? "路線已暫停" : appState.simulator.stateText),
                  systemImage: "circle.fill")
                .font(.subheadline.bold()).foregroundStyle(teal)
            Label("Wi-Fi", systemImage: "wifi").font(.subheadline)
            Text("當地 \(Self.dateFormatter.string(from: Date()))")
                .font(.subheadline)
            Spacer()
            VStack(alignment: .trailing, spacing: 0) {
                Image(systemName: "location.north.circle.fill").foregroundStyle(.blue)
                Text(Self.timeFormatter.string(from: Date())).font(.headline)
            }
        }
        .padding(.trailing, 64)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM/dd HH:mm"
        return f
    }()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private var modeRow: some View {
        HStack(spacing: 4) {
            ForEach(RouteMode.allCases, id: \.self) { m in
                Button(m.rawValue) { selectMode(m) }
                    .font(.subheadline.bold())
                    .foregroundStyle(engine.mode == m ? .primary : .secondary)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(engine.mode == m ? Color.gray.opacity(0.35) : .clear,
                                in: Capsule())
            }
            Spacer()
        }
        .padding(.trailing, 64)
    }

    private func selectMode(_ mode: RouteMode) {
        engine.mode = mode
        if mode == .concentric, let center = engine.currentPosition
            ?? engine.points.first {
            engine.loadConcentric(center: center)
        }
        if mode == .schedule {
            appState.statusMessage = appState.store.schedules.isEmpty
                ? "尚未設定排程，請到資料夾新增。"
                : "排程已啟用（\(appState.store.schedules.count) 筆）"
        }
    }

    private var infoCard: some View {
        VStack(spacing: 12) {
            Button {
                withAnimation { cardExpanded.toggle() }
            } label: {
                Label(cardExpanded ? "收合資訊卡" : "展開資訊卡",
                      systemImage: cardExpanded ? "chevron.down" : "chevron.up")
                    .font(.subheadline.bold()).foregroundStyle(teal)
            }
            if cardExpanded {
                HStack {
                    Text("\(engine.mode.rawValue)・\(engine.pointCount) 點 ▾")
                        .font(.headline)
                    Text(appState.statusMessage ?? engine.progressText)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button { engine.clear() } label: {
                        Image(systemName: "trash.fill").foregroundStyle(.red)
                            .frame(width: 44, height: 36)
                            .background(Color.red.opacity(0.15), in: Capsule())
                    }
                    Menu {
                        Button("儲存到資料夾", systemImage: "folder.badge.plus") {
                            saveName = engine.routeName
                            showSaveRoute = true
                        }
                        Button("複製座標", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string =
                                CoordinateParser.format(engine.points)
                        }
                        Button("連線定位服務", systemImage: "antenna.radiowaves.left.and.right") {
                            Task { await appState.simulator.connect() }
                        }
                    } label: {
                        Image(systemName: "ellipsis").foregroundStyle(teal)
                            .frame(width: 44, height: 36)
                            .background(.quaternary, in: Capsule())
                    }
                }
                .padding(.trailing, 64)
                HStack(spacing: 10) {
                    Text("\(Int(engine.speedKmh))…").foregroundStyle(teal).font(.headline)
                    Button { engine.speedKmh -= 5 } label: {
                        Image(systemName: "minus").frame(width: 64, height: 44)
                            .background(Color.teal.opacity(0.15), in: Capsule())
                    }
                    Button { engine.speedKmh += 5 } label: {
                        Image(systemName: "plus").frame(width: 64, height: 44)
                            .background(Color.teal.opacity(0.15), in: Capsule())
                    }
                    Spacer()
                    Button("跳躍設定・\(Int(engine.jumpRadiusMeters)) m ›") {
                        showJumpSettings = true
                    }
                        .font(.subheadline.bold()).foregroundStyle(teal)
                }
                .padding(.trailing, 64)
                HStack {
                    Button("上一點") { engine.previousPoint() }
                        .foregroundStyle(.secondary)
                    Button { engine.togglePlayPause() } label: {
                        Label(engine.isRunning ? "暫停路線" : "開始路線",
                              systemImage: engine.isRunning ? "pause.fill" : "play.fill")
                            .font(.headline).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 16)
                            .background(teal, in: Capsule())
                    }
                    .disabled(engine.points.isEmpty)
                    Button("下一點") { engine.nextPoint() }.foregroundStyle(teal)
                }
                .padding(.trailing, 64)
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
        .padding(.bottom, 8)
    }
}
