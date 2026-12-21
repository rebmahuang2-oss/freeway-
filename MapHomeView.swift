import SwiftUI
import UIKit
import MapKit

// 依使用者提供的原版截圖重建主畫面（版面不改），按鈕接上 RouteEngine。
// 單點模式照原版截圖：底部不是路線資訊卡，而是「原始定位／恢復 GPS」
// 膠囊＋座標卡（座標文字、複製座標、整寬藍色「定位到此」）；
// 其他模式維持路線資訊卡。狀態列是三個分開的小膠囊，無右側大時間。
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
    // 單點模式地圖選取位置（藍色圖釘）；點地圖更新，按「定位到此」
    // 才送進 LocationSimulator。搜尋／載入單一座標時同步過來。
    @State private var selectedPoint: CoordinatePoint?
    private let teal = Color(red: 0, green: 0.45, blue: 0.62)
    private let brightBlue = Color(red: 0, green: 0.55, blue: 0.85)

    private var engine: RouteEngine { appState.engine }
    private var isSingle: Bool { engine.mode == .single }

    var body: some View {
        ZStack(alignment: .bottom) {
            mapLayer
            overlayLayer
        }
        .sheet(isPresented: $showJumpSettings) {
            NavigationStack { JumpSettingsView() }
        }
        .sheet(isPresented: $showFlowerSettings) {
            NavigationStack { FlowerSettingsView() }
        }
        .alert("定位失敗", isPresented: locationAlertPresented) {
            Button("知道了", role: .cancel) { }
            Link("取得 LocalDevVPN",
                 destination: URL(string:
                    "https://apps.apple.com/search?term=LocalDevVPN")!)
        } message: {
            Text(appState.locationAlert ?? "")
        }
        .alert("儲存路線", isPresented: $showSaveRoute) {
            TextField("路線名稱", text: $saveName)
            Button("儲存") { appState.saveCurrentRoute(name: saveName) }
            Button("取消", role: .cancel) { }
        }
    }

    private var locationAlertPresented: Binding<Bool> {
        Binding(
            get: { appState.locationAlert != nil },
            set: { if !$0 { appState.locationAlert = nil } })
    }

    // MARK: - 地圖層（拆出避免 body type-check 逾時）

    private var mapLayer: some View {
        MapReader { proxy in
            Map(position: $camera) { mapContent }
                .ignoresSafeArea()
                .onTapGesture { location in
                    handleMapTap(location, proxy: proxy)
                }
        }
        .onChange(of: engine.points.count) { _, _ in
            handlePointsChanged()
        }
        .onChange(of: engine.mode) { _, mode in
            // 切回單點：已有載入座標就以它為選取位置，
            // 沒有就保留上次點選的位置。
            if mode == .single, let first = engine.points.first {
                selectedPoint = first
            }
        }
        .onAppear {
            if selectedPoint == nil {
                selectedPoint = engine.points.first
            }
        }
    }

    private func handleMapTap(_ location: CGPoint, proxy: MapProxy) {
        guard isSingle,
              let coordinate = proxy.convert(location, from: .local)
        else { return }
        selectedPoint = CoordinatePoint(
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            name: "地圖選取位置")
        appState.statusMessage = nil
    }

    private func handlePointsChanged() {
        guard let first = engine.points.first else { return }
        if isSingle { selectedPoint = first }
        camera = .region(MKCoordinateRegion(
            center: first.coordinate,
            latitudinalMeters: 1500, longitudinalMeters: 1500))
    }

    @MapContentBuilder
    private var mapContent: some MapContent {
        routeContent
        selectedPinContent
        currentPositionContent
        userAnnotationContent
    }

    @MapContentBuilder
    private var routeContent: some MapContent {
        if !isSingle, engine.points.count > 1 {
            MapPolyline(coordinates: engine.points.map(\.coordinate))
                .stroke(teal, lineWidth: 3)
        }
        if !isSingle {
            ForEach(Array(engine.points.enumerated()),
                    id: \.element.id) { index, point in
                Marker(markerTitle(index: index),
                       systemImage: markerImage(index: index),
                       coordinate: point.coordinate)
                    .tint(markerTint(index: index))
            }
        }
    }

    private func markerTitle(index: Int) -> String {
        index == 0 ? "起點" : "\(index + 1)"
    }

    private func markerImage(index: Int) -> String {
        index == engine.currentIndex ? "location.fill" : "mappin"
    }

    private func markerTint(index: Int) -> Color {
        index == engine.currentIndex ? .orange : teal
    }

    // 單點：藍色圖釘標「地圖選取位置」（原版截圖）。
    @MapContentBuilder
    private var selectedPinContent: some MapContent {
        if isSingle, let selectedPoint {
            Annotation("地圖選取位置", coordinate: selectedPoint.coordinate,
                       anchor: .bottom) {
                selectedPinView
            }
        }
    }

    private var selectedPinView: some View {
        VStack(spacing: 2) {
            ZStack {
                Circle().fill(brightBlue)
                    .frame(width: 34, height: 34)
                    .overlay(Circle().stroke(.white, lineWidth: 2))
                Image(systemName: "mappin")
                    .font(.footnote.bold())
                    .foregroundStyle(.white)
            }
            Text("地圖選取位置")
                .font(.caption2.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.45), in: Capsule())
                .singleLine()
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    // 目前位置：橘色箭頭（原版截圖）。
    @MapContentBuilder
    private var currentPositionContent: some MapContent {
        if let current = engine.currentPosition {
            Annotation("目前位置", coordinate: current.coordinate, anchor: .center) {
                currentPositionView
            }
        }
    }

    private var currentPositionView: some View {
        ZStack {
            Circle().fill(.orange)
                .frame(width: 36, height: 36)
                .overlay(Circle().stroke(.white, lineWidth: 2.5))
            Image(systemName: "location.north.fill")
                .font(.footnote.bold())
                .foregroundStyle(.white)
        }
    }

    // 模擬中系統定位就是模擬座標，藍點會與橘色箭頭重疊，
    // 只在未模擬時顯示真實 GPS 藍點。
    @MapContentBuilder
    private var userAnnotationContent: some MapContent {
        if !appState.simulator.isSimulating {
            UserAnnotation()
        }
    }

    // MARK: - 覆蓋層（搜尋／狀態／模式／底部）

    private var overlayLayer: some View {
        VStack(spacing: 10) {
            searchBar
            statusRow
            modeRow
            Spacer()
            bottomArea
        }
        .padding(.horizontal, 12)
    }

    @ViewBuilder
    private var bottomArea: some View {
        if isSingle {
            singleBottomArea
        } else {
            routeBottomArea
        }
    }

    private var routeBottomArea: some View {
        VStack(spacing: 10) {
            HStack {
                restoreGPSButton
                Spacer()
                removeLastPointButton
            }
            .padding(.trailing, 76)
            infoCard
        }
    }

    private var removeLastPointButton: some View {
        Button { engine.removeLastPoint() } label: {
            Image(systemName: "arrow.uturn.backward")
                .frame(width: 48, height: 48)
                .background(.ultraThinMaterial, in: Circle())
        }
    }

    // MARK: - 單點模式底部（原版截圖）

    private var singleBottomArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 左下：原始定位小膠囊（青字深底），其下恢復 GPS 橘色膠囊。
            Button {
                // 回到真實 GPS 位置看地圖（不改選取座標、不送模擬）。
                camera = .userLocation(fallback: .automatic)
            } label: {
                Label("原始定位", systemImage: "location.circle")
                    .font(.subheadline.bold())
                    .foregroundStyle(Color(red: 0.2, green: 0.75, blue: 0.9))
                    .singleLine()
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Color.black.opacity(0.55), in: Capsule())
            }
            restoreGPSButton
            singlePointCard
        }
    }

    private var restoreGPSButton: some View {
        Button { appState.restoreGPS() } label: {
            Label("恢復 GPS", systemImage: "location.north.fill")
                .font(.subheadline.bold()).foregroundStyle(.orange)
                .singleLine().fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color.black.opacity(0.55), in: Capsule())
                .overlay(Capsule().stroke(.orange))
        }
    }

    // 深色卡片：座標文字＋右側複製座標，下方整寬藍色「➤ 定位到此」。
    // 座標列在卡片頂部，會被右側直式分頁下緣掃到，trailing 避讓；
    // 定位按鈕在分頁下方，整寬不避讓（照原版整寬）。
    private var singlePointCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                if let selectedPoint {
                    Text(String(format: "%.6f, %.6f",
                                selectedPoint.latitude,
                                selectedPoint.longitude))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                        .singleLine(scale: 0.7)
                        .layoutPriority(1)
                } else {
                    Text("輕點地圖選取位置")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                        .singleLine()
                        .layoutPriority(1)
                }
                Spacer(minLength: 4)
                Button {
                    guard let selectedPoint else { return }
                    UIPasteboard.general.string =
                        CoordinateParser.format([selectedPoint])
                    appState.statusMessage = "已複製座標"
                } label: {
                    Label("複製座標", systemImage: "doc.on.doc")
                        .font(.subheadline.bold())
                        .foregroundStyle(Color(red: 0.2, green: 0.75,
                                               blue: 0.9))
                        .singleLine()
                        .fixedSize(horizontal: true, vertical: false)
                }
                .disabled(selectedPoint == nil)
                .layoutPriority(2)
            }
            .padding(.trailing, 52)
            if let status = appState.statusMessage {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button { locateToSelectedPoint() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "paperplane.fill")
                    Text("定位到此")
                }
                .font(.headline).foregroundStyle(.white)
                .singleLine()
                .frame(maxWidth: .infinity).padding(.vertical, 15)
                .background(brightBlue,
                            in: RoundedRectangle(cornerRadius: 14))
            }
            .disabled(selectedPoint == nil)
            .opacity(selectedPoint == nil ? 0.5 : 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color(red: 0.08, green: 0.12, blue: 0.16).opacity(0.92),
                    in: RoundedRectangle(cornerRadius: 20))
        .padding(.bottom, 8)
    }

    // 定位到此：座標送 LocationSimulator；未連線先連線（connect 會
    // 補送 lastSentPoint），成功才把引擎目前位置移到該點（橘色箭頭），
    // 失敗如實顯示錯誤，不假裝已定位。
    private func locateToSelectedPoint() {
        guard let point = selectedPoint else { return }
        let coordinateText = String(format: "%.6f, %.6f",
                                    point.latitude, point.longitude)
        appState.statusMessage = "正在定位到 \(coordinateText)…"
        Task {
            if let error = await appState.simulator.ensureSimulating(
                point: point) {
                // 完整錯誤跳 alert，不只塞在小字狀態列被截斷忽略。
                appState.statusMessage = "定位失敗"
                appState.locationAlert = error
            } else {
                engine.load(points: [point], name: "地圖選取位置",
                            mode: .single)
                engine.start()
                appState.statusMessage = "已定位到 \(coordinateText)"
            }
        }
    }

    // MARK: - 搜尋列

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
            selectedPoint = point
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
                selectedPoint = point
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

    // MARK: - 狀態列／模式列

    // 原版：三個分開的小膠囊（● 已準備／Wi-Fi / 其他路徑／當地 日期時間），
    // 不是一整塊大膠囊，也沒有右側大時間（與當地時間重複又擠壓截斷）。
    private var statusRow: some View {
        HStack(spacing: 6) {
            statusCapsule {
                HStack(spacing: 5) {
                    Circle().fill(statusDotColor)
                        .frame(width: 8, height: 8)
                    Text(statusCapsuleText)
                        .font(.caption.bold())
                        .foregroundStyle(statusDotColor)
                        .singleLine(scale: 0.65)
                }
            }
            statusCapsule {
                Label("Wi-Fi / 其他路徑", systemImage: "wifi")
                    .font(.caption)
                    .foregroundStyle(.white)
                    .singleLine(scale: 0.65)
            }
            statusCapsule {
                Text("當地 \(Self.dateFormatter.string(from: Date()))")
                    .font(.caption)
                    .foregroundStyle(.white)
                    .singleLine(scale: 0.65)
            }
            Spacer(minLength: 0)
        }
    }

    private func statusCapsule<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.5), in: Capsule())
            .layoutPriority(1)
    }

    private var statusCapsuleText: String {
        if engine.isRunning { return "路線執行中" }
        if engine.state == .paused { return "路線已暫停" }
        switch appState.simulator.state {
        case .paired: return "已準備"
        case .simulating: return "模擬中"
        case .connecting: return "連線中"
        case .unpaired: return "未配對"
        case .unavailable: return "連線失敗"
        }
    }

    private var statusDotColor: Color {
        if engine.isRunning { return .green }
        if engine.state == .paused { return .orange }
        switch appState.simulator.state {
        case .paired, .simulating: return Color(red: 0.2, green: 0.75,
                                                blue: 0.9)
        case .connecting: return .orange
        case .unpaired: return .gray
        case .unavailable: return .red
        }
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM/dd HH:mm"
        return f
    }()

    // 膠囊分段控制，四個模式（單點／編輯／種花／跳躍）等分寬度，
    // 選中項灰底膠囊。每項 frame(maxWidth: .infinity) 等分，
    // 不用固定水平內距（固定內距總寬超過可用寬度會把文字擠成直排）。
    private var modeRow: some View {
        HStack(spacing: 2) {
            ForEach(RouteMode.allCases, id: \.self) { m in
                Button { selectMode(m) } label: {
                    Text(m.rawValue)
                        .font(.subheadline.bold())
                        .singleLine(scale: 0.7)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(engine.mode == m
                                        ? Color.white.opacity(0.3) : .clear,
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

    // MARK: - 路線資訊卡（編輯／種花／跳躍）

    // 避讓右側直式分頁只加在會被分頁掃到的上半部（標題列 trailing），
    // 下半部（速度列、開始路線列）在分頁下方，用整寬——舊版整卡
    // trailing 84 把速度列壓窄，「跳躍設定・30 m」才被截斷。
    private var infoCard: some View {
        VStack(spacing: 10) {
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
                    Spacer(minLength: 4)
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
                .padding(.trailing, 52)
                // 狀態／進度獨立一行整寬顯示（可換行），不再與標題、
                // 按鈕擠同一行被截成「目前...」。
                Text(appState.statusMessage ?? engine.progressText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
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
                HStack(spacing: 6) {
                    Text("\(Int(engine.speedKmh)) km/h")
                        .foregroundStyle(teal).font(.footnote.bold())
                        .singleLine()
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(2)
                    Button { engine.speedKmh -= 5 } label: {
                        Image(systemName: "minus").frame(width: 40, height: 38)
                            .background(Color.teal.opacity(0.15), in: Capsule())
                    }
                    .layoutPriority(1)
                    Button { engine.speedKmh += 5 } label: {
                        Image(systemName: "plus").frame(width: 40, height: 38)
                            .background(Color.teal.opacity(0.15), in: Capsule())
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 2)
                    // 設定入口文字完整顯示：fixedSize 不截斷，
                    // 寬度不足時先縮字體（singleLine scale）。
                    if engine.mode == .flower {
                        Button { showFlowerSettings = true } label: {
                            Text("種花設定・\(FlowerSettingsView.loadRounds().count) 輪 ›")
                                .singleLine(scale: 0.65)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .font(.footnote.bold()).foregroundStyle(teal)
                        .layoutPriority(2)
                    } else {
                        Button { showJumpSettings = true } label: {
                            Text("跳躍設定・\(Int(engine.jumpRadiusMeters)) m ›")
                                .singleLine(scale: 0.65)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .font(.footnote.bold()).foregroundStyle(teal)
                        .layoutPriority(2)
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
                    Button { appState.togglePlayPause() } label: {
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
        .padding(.horizontal, 14)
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
