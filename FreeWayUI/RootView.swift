import SwiftUI

// 原版主畫面：右側直式分頁列（地圖／資料夾／啾遊／幻影），設定在右上角齒輪。
struct RootView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var deepLink: DeepLinkHandler
    @State private var showSettings = false
    @State private var showOffsetModeChoice = false
    private let tabs = [("地圖", "map.fill"), ("資料夾", "folder"),
                        ("啾遊", "person.2"), ("幻影", "eye.slash")]

    // 資料夾／啾遊改 modal sheet 呈現，讓兩頁的「關閉」dismiss 有效
    // （原本 inline 切換，dismiss 沒有可關的呈現層）。呈現狀態仍由
    // selectedTab 驅動：點右側分頁設 1／2 跳 sheet；關閉、下拉或
    // 載入路線把 selectedTab 設回 0 都會收起 sheet 回到地圖。
    private enum RootSheet: Identifiable {
        case library
        case community
        var id: Int { self == .library ? 1 : 2 }
    }

    private var rootSheetBinding: Binding<RootSheet?> {
        Binding(
            get: {
                switch appState.selectedTab {
                case 1: return .library
                case 2: return .community
                default: return nil
                }
            },
            set: { sheet in
                if sheet == nil, appState.selectedTab == 1
                    || appState.selectedTab == 2 {
                    appState.selectedTab = 0
                }
            })
    }

    // 路徑開始方式「詢問」：引擎已有進度時 start() 設
    // pendingStartChoice，這裡跳出重新開始／接續選擇。
    private var startChoiceBinding: Binding<Bool> {
        Binding(
            get: { appState.engine.pendingStartChoice },
            set: { presented in
                if !presented, appState.engine.pendingStartChoice {
                    appState.engine.cancelPendingStartChoice()
                }
            })
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            // 懸浮資訊 PiP 的 display layer host：放在主畫面後方被
            // 地圖蓋住（16:9 尺寸供 PiP 視窗比例），不改變外觀。
            FloatingPiPHostView(controller: appState.floatingPiP)
                .frame(width: 320, height: 180)
                .allowsHitTesting(false)
            Group {
                switch appState.selectedTab {
                case 3: PhantomView()
                default: MapHomeView(showSettings: $showSettings)
                }
            }
            VStack(spacing: 18) {
                ForEach(Array(tabs.enumerated()), id: \.offset) { i, t in
                    Button { appState.selectedTab = i } label: {
                        VStack(spacing: 2) {
                            Image(systemName: t.1)
                            Text(t.0).font(.caption2)
                        }
                        .foregroundStyle(appState.selectedTab == i ? Color(red: 0, green: 0.45, blue: 0.62) : .secondary)
                    }
                }
            }
            .padding(.vertical, 16).padding(.horizontal, 10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
            .padding(.trailing, 8)
            .offset(y: 120)
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(item: rootSheetBinding) { sheet in
            switch sheet {
            case .library: LibraryView()
            case .community: CommunityView()
            }
        }
        .confirmationDialog("路徑已有進度",
                            isPresented: startChoiceBinding,
                            titleVisibility: .visible) {
            Button("重新開始") { appState.engine.startFromBeginning() }
            Button("接續") { appState.engine.startContinuing() }
            Button("取消", role: .cancel) {
                appState.engine.cancelPendingStartChoice()
            }
        } message: {
            Text("要從頭開始，還是接續目前進度？")
        }
        .onChange(of: deepLink.importGeneration) { _, _ in
            guard !deepLink.importedPoints.isEmpty else { return }
            let points = deepLink.importedPoints.map {
                CoordinatePoint(latitude: $0.lat, longitude: $0.lng)
            }
            let name = deepLink.importedLabel.isEmpty
                ? "偏移路線" : deepLink.importedLabel
            // 偏移網址偵測後動作：每次詢問／一般路徑／跳躍路徑／無動作。
            switch ClipboardSettings.offsetAction {
            case "無動作":
                // 教學：選無動作，官網進來的偏移網址不跳、不跑。
                appState.statusMessage = "偏移網址偵測後動作設為無動作，未載入。"
                return
            case "一般路徑":
                appState.loadPoints(points, name: name, mode: .flower)
            case "跳躍路徑":
                appState.loadPoints(points, name: name, mode: .jump)
            default:
                appState.loadPoints(points, name: name, mode: .jump)
                showOffsetModeChoice = true
            }
            if let message = deepLink.statusMessage {
                appState.statusMessage = message
            }
        }
        .onChange(of: deepLink.statusMessage) { _, message in
            // 偏移讀取失敗也要看得到，不要按了沒反應。
            if let message { appState.statusMessage = message }
        }
        .onChange(of: appState.pendingClipboard) { _, detection in
            // 剪貼簿偵測到偏移網址：直接打開（照原版）。
            if case .offset(let code) = detection {
                appState.pendingClipboard = nil
                deepLink.loadOffsetFromClipboard(code: code)
            }
        }
        .confirmationDialog("偏移網址要怎麼跑？",
                            isPresented: $showOffsetModeChoice,
                            titleVisibility: .visible) {
            Button("一般路徑") { appState.engine.mode = .flower }
            Button("跳躍路徑") { appState.engine.mode = .jump }
            Button("取消", role: .cancel) { }
        }
        .confirmationDialog("偵測到剪貼簿座標",
                            isPresented: clipboardDialogBinding,
                            titleVisibility: .visible) {
            if case .coordinates(let points) = appState.pendingClipboard {
                ForEach(["顯示在地圖", "儲存地標", "加入路徑", "從路徑移除",
                         "繞行一圈", "直接定位", "複製到剪貼簿"], id: \.self) { action in
                    Button(action) {
                        appState.performClipboardAction(
                            action, detection: .coordinates(points))
                        appState.pendingClipboard = nil
                    }
                }
            }
            Button("無動作", role: .cancel) { appState.pendingClipboard = nil }
        } message: {
            if case .coordinates(let points) = appState.pendingClipboard {
                Text("共 \(points.count) 個座標，要怎麼處理？")
            }
        }
    }

    private var clipboardDialogBinding: Binding<Bool> {
        Binding(
            get: {
                if case .coordinates = appState.pendingClipboard { return true }
                return false
            },
            set: { if !$0 { appState.pendingClipboard = nil } })
    }
}

struct PhantomView: View {
    @EnvironmentObject private var appState: AppState
    @State private var importText = ""
    @State private var showImport = false
    @State private var shareMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section("幻影") {
                    Button("導入幻影") { showImport = true }
                    Button("分享幻影路徑") { shareCurrentRoute() }
                        .disabled(appState.engine.points.isEmpty)
                    Button("停止並卸下幻影") {
                        appState.engine.clear()
                        appState.statusMessage = "已卸下幻影"
                    }
                }
                Section {
                    Text("幻影路徑是隱藏座標的連結，座標由伺服器加密提供，匯入時讀取整段訊息或網址。")
                        .font(.caption).foregroundStyle(.secondary)
                    if let shareMessage {
                        Text(shareMessage).font(.caption)
                    }
                    if let status = appState.statusMessage {
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("幻影")
            .sheet(isPresented: $showImport) {
                NavigationStack {
                    Form {
                        Section("貼上整段訊息或幻影網址") {
                            TextEditor(text: $importText)
                                .frame(minHeight: 120)
                        }
                        Button("讀取幻影") {
                            importPhantom()
                            showImport = false
                        }
                        .disabled(importText.isEmpty)
                    }
                    .navigationTitle("導入幻影")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { showImport = false }
                        }
                    }
                }
            }
        }
    }

    private func importPhantom() {
        switch ClipboardMonitor.detect(in: importText) {
        case .phantom(let code):
            appState.handlePhantomCode(code)
            appState.selectedTab = 0
        case .coordinates(let points):
            appState.loadPoints(points, name: "導入座標")
        default:
            // 也接受直接貼代碼。
            let code = importText.trimmingCharacters(in: .whitespacesAndNewlines)
            if code.range(of: #"^[A-Za-z0-9]{1,32}$"#,
                          options: .regularExpression) != nil {
                appState.handlePhantomCode(code)
                appState.selectedTab = 0
            } else {
                appState.statusMessage = "讀不到幻影連結，請貼上整段訊息或網址。"
            }
        }
        importText = ""
    }

    private func shareCurrentRoute() {
        let points = appState.engine.points
        let name = appState.engine.routeName.isEmpty
            ? "幻影路徑" : appState.engine.routeName
        let flower = appState.engine.mode == .flower
        shareMessage = "正在建立幻影分享…"
        Task {
            do {
                let code = try await PhantomClient.shared.sharePhantom(
                    name: name, points: points, flower: flower)
                shareMessage = "幻影連結：https://autocool.coco394.workers.dev/p/\(code)"
            } catch {
                shareMessage = error.localizedDescription
            }
        }
    }
}
