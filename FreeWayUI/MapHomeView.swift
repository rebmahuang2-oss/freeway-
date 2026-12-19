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
    @State private var showFlowerSettings = false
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
                            .singleLine().fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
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
        .sheet(isPresented: $showFlowerSettings) {
            NavigationStack { FlowerSettingsView() }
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
                    .lineLimit(1)
                    .onSubmit { performSearch() }
            }
            .padding(12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill").foregroundStyle(teal)
                    .frame(width: 48, height: 48)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .layoutPriority(1)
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

    // 原版：一整塊膠囊狀半透明深色底，文字橫排不換行。
    // 右側直式分頁在畫面中下段，頂部狀態列不需要 trailing 避讓
    // （舊版 trailing 64 把可用寬度壓掉，文字才被擠成直排）。
    private var statusRow: some View {
        HStack(spacing: 10) {
            Label(engine.isRunning ? "路線執行中"
                    : (engine.state == .paused ? "路線已暫停" : appState.simulator.stateText),
                  systemImage: "circle.fill")
                .font(.footnote.bold())
                .singleLine()
                .layoutPriority(3)
            Label("Wi-Fi", systemImage: "wifi")
                .font(.footnote)
                .singleLine()
                .layoutPriority(2)
            Text("當地 \(Self.dateFormatter.string(from: Date()))")
                .font(.footnote)
                .singleLine(scale: 0.7)
                .layoutPriority(1)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 0) {
                Image(systemName: "location.north.circle.fill")
                    .foregroundStyle(.cyan)
                Text(Self.timeFormatter.string(from: Date()))
                    .font(.subheadline.bold())
                    .singleLine()
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(3)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(Color.black.opacity(0.45), in: Capsule())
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

    // 膠囊分段控制，四個模式（單點／編輯／種花／跳躍）等分寬度，
    // 選中項有膠囊底。每項 frame(maxWidth: .infinity) 等分，
    // 不用固定水平內距（固定內距總寬超過可用寬度會把文字擠成直排）。
    private var modeRow: some View {
        HStack(spacing: 2) {
            ForEach(RouteMode.allCases, id: \.self) { m in
                Button { selectMode(m) } label: {
                    Text(m.rawValue)
                        .font(.footnote.bold())
                        .singleLine(scale: 0.7)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(engine.mode == m
                                        ? Color.white.opacity(0.28) : .clear,
                                    in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(engine.mode == m
                                     ? .white : .white.opacity(0.65))
            }
        }
        .padding(4)
        .background(Color.black.opacity(0.45), in: Capsule())
    }

    private func selectMode(_ mode: RouteMode) {
        engine.mode = mode
    }

    private var infoCard: some View {
        VStack(spacing: 12) {
            Button {
                withAnimation { cardExpanded.toggle() }
            } label: {
                Label(cardExpanded ? "收合資訊卡" : "展開資訊卡",
                      systemImage: cardExpanded ? "chevron.down" : "chevron.up")
                    .font(.subheadline.bold()).foregroundStyle(teal)
                    .singleLine()
                    .fixedSize(horizontal: true, vertical: false)
            }
            if cardExpanded {
                HStack(spacing: 8) {
                    Text("\(engine.mode.rawValue)・\(engine.pointCount) 點 ▾")
                        .font(.subheadline.bold())
                        .singleLine()
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(2)
                    // 狀態訊息可長可短：佔剩餘寬度、單行截斷，
                    // 優先級最低，先被壓縮，不擠壓標題與按鈕。
                    Text(appState.statusMessage ?? engine.progressText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .layoutPriority(0)
                    Button { engine.clear() } label: {
                        Image(systemName: "trash.fill").foregroundStyle(.red)
                            .frame(width: 40, height: 34)
                            .background(Color.red.opacity(0.15), in: Capsule())
                    }
                    .layoutPriority(1)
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
                            .frame(width: 40, height: 34)
                            .background(.quaternary, in: Capsule())
                    }
                    .layoutPriority(1)
                }
                if engine.mode == .flower {
                    // 教學種花控制卡：輪次開始時間＋輕點地圖加入第一點。
                    // 輪次多時橫向捲動，不把文字擠成直排。
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(FlowerSettingsView.loadRounds().enumerated()),
                                    id: \.element.id) { index, _ in
                                Text("第 \(index + 1) 輪開始時間 \(engine.flowerRoundStartText(index: index))")
                                    .font(.caption.bold()).foregroundStyle(.orange)
                                    .singleLine()
                                    .fixedSize(horizontal: true, vertical: false)
                                if index == 0 {
                                    Text("|").foregroundStyle(.secondary)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                        }
                    }
                    if engine.points.isEmpty {
                        Text("輕點地圖加入第一點")
                            .font(.caption).foregroundStyle(.secondary)
                            .singleLine()
                    }
                }
                if engine.mode == .single, let point = engine.points.first {
                    // 教學單點卡：座標＋複製座標＋定位到此。
                    HStack(spacing: 8) {
                        Text(String(format: "%.6f, %.6f",
                                    point.latitude, point.longitude))
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .singleLine(scale: 0.7)
                            .layoutPriority(1)
                        Spacer(minLength: 4)
                        Button {
                            UIPasteboard.general.string =
                                CoordinateParser.format([point])
                            appState.statusMessage = "已複製座標"
                        } label: {
                            Label("複製座標", systemImage: "doc.on.doc")
                                .font(.footnote.bold()).foregroundStyle(teal)
                                .singleLine()
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .layoutPriority(2)
                    }
                    Button {
                        engine.togglePlayPause()
                    } label: {
                        Label("定位到此", systemImage: "location.north.fill")
                            .font(.headline).foregroundStyle(.white)
                            .singleLine()
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(teal, in: Capsule())
                    }
                }
                HStack(spacing: 8) {
                    Text("\(Int(engine.speedKmh)) km/h")
                        .foregroundStyle(teal).font(.subheadline.bold())
                        .singleLine()
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(2)
                    Button { engine.speedKmh -= 5 } label: {
                        Image(systemName: "minus").frame(width: 44, height: 40)
                            .background(Color.teal.opacity(0.15), in: Capsule())
                    }
                    .layoutPriority(1)
                    Button { engine.speedKmh += 5 } label: {
                        Image(systemName: "plus").frame(width: 44, height: 40)
                            .background(Color.teal.opacity(0.15), in: Capsule())
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 4)
                    if engine.mode == .flower {
                        Button { showFlowerSettings = true } label: {
                            Text("種花設定・\(FlowerSettingsView.loadRounds().count) 輪 ›")
                                .singleLine(scale: 0.7)
                        }
                        .font(.footnote.bold()).foregroundStyle(teal)
                        .layoutPriority(1)
                    } else {
                        Button { showJumpSettings = true } label: {
                            Text("跳躍設定・\(Int(engine.jumpRadiusMeters)) m ›")
                                .singleLine(scale: 0.7)
                        }
                        .font(.footnote.bold()).foregroundStyle(teal)
                        .layoutPriority(1)
                    }
                }
                HStack(spacing: 8) {
                    Button { engine.previousPoint() } label: {
                        Text("上一點")
                            .singleLine()
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .layoutPriority(2)
                    Button { engine.togglePlayPause() } label: {
                        Label(engine.isRunning ? "暫停路線" : "開始路線",
                              systemImage: engine.isRunning ? "pause.fill" : "play.fill")
                            .font(.headline).foregroundStyle(.white)
                            .singleLine(scale: 0.8)
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(teal, in: Capsule())
                    }
                    .disabled(engine.points.isEmpty)
                    Button { engine.nextPoint() } label: {
                        Text("下一點")
                            .singleLine()
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .font(.subheadline)
                    .foregroundStyle(teal)
                    .layoutPriority(2)
                }
            }
        }
        // 內容 trailing 84 避開右側直式分頁（寬約 76pt，靠右）；
        // 卡片底延伸到分頁下方沒關係，文字與按鈕不被遮住。
        .padding(.leading, 14)
        .padding(.trailing, 84)
        .padding(.vertical, 14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
        .padding(.bottom, 8)
    }
}

private extension View {
    /// 主畫面文字一律單行：寬度不足時先縮小字體，不換行擠成直排。
    func singleLine(scale: CGFloat = 0.75) -> some View {
        lineLimit(1).minimumScaleFactor(scale)
    }
}
