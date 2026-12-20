import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import UIKit

// 設定與連線（依官方教學畫面）：第一層只放 LocalDevVPN、背景維持與子頁清單，
// 細項分別進 路徑與提醒／懸浮與小提示／座標接收／備份、日誌與更新／手機與連線。
struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @AppStorage("settings.backgroundKeepAlive") private var backgroundKeepAlive = true

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Link(destination: URL(string: "https://apps.apple.com/search?term=LocalDevVPN")!) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("取得 LocalDevVPN")
                                    .foregroundStyle(.primary)
                                Text("連線定位服務前，先開啟 LocalDevVPN 並連線")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right.square")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    Toggle("背景維持（路線與終點）", isOn: $backgroundKeepAlive)
                        .onChange(of: backgroundKeepAlive) { _, _ in
                            appState.applyBackgroundKeepAliveSetting()
                        }
                    NavigationLink {
                        BackgroundGuideView()
                    } label: {
                        Text("背景使用引導")
                    }
                    LabeledContent("背景活動",
                                   value: appState.simulator
                                       .isBackgroundKeeperActive
                                       ? "已建立" : "未建立")
                } header: {
                    Text("背景維持")
                } footer: {
                    Text("開關會記住，下次不用重開。開啟且路線執行中或定位模擬中時建立背景活動；恢復 GPS 會結束這次背景活動，iOS 也可能中止活動。關閉時切到背景，路線可能被系統暫停。")
                }

                Section {
                    NavigationLink {
                        RouteReminderSettingsView()
                    } label: {
                        SettingsMenuRow(title: "路徑與提醒",
                                        subtitle: "執行中編輯・開始方式・提醒・斷線通知・倒數")
                    }
                    NavigationLink {
                        FloatingSettingsView()
                    } label: {
                        SettingsMenuRow(title: "懸浮與小提示",
                                        subtitle: "自動開懸浮")
                    }
                    NavigationLink {
                        ClipboardReceiveView()
                    } label: {
                        SettingsMenuRow(title: "座標接收",
                                        subtitle: "剪貼簿座標・偏移網址")
                    }
                    NavigationLink {
                        BackupLogUpdateView()
                    } label: {
                        SettingsMenuRow(title: "備份、日誌與更新",
                                        subtitle: "雲端備份・診斷日誌・檢查更新")
                    }
                    NavigationLink {
                        PhoneConnectionSettingsView()
                    } label: {
                        SettingsMenuRow(title: "手機與連線",
                                        subtitle: "授權・配對・簽證提醒")
                    }
                }
            }
            .navigationTitle("設定與連線")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("關閉") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    appState.restoreGPS()
                } label: {
                    Text("原始定位・恢復 GPS")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 4)
                .background(.bar)
            }
        }
    }
}

// 子頁清單列：標題 + 副標（chevron 由 List 的 NavigationLink 自動顯示）。
private struct SettingsMenuRow: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

// 背景使用引導：背景維持的使用順序與限制。
private struct BackgroundGuideView: View {
    var body: some View {
        List {
            Section("使用順序") {
                Label("先開啟 LocalDevVPN 並連線", systemImage: "1.circle")
                Label("在「手機與連線」匯入 Remote pairing 檔並連線定位服務",
                      systemImage: "2.circle")
                Label("回到設定第一層，開啟「背景維持（路線與終點）」",
                      systemImage: "3.circle")
                Label("開始路線後即可切換其他 App，路線會在背景繼續",
                      systemImage: "4.circle")
            }
            Section {
                Text("開關會記住，下次不用重開。恢復 GPS 會結束這次背景活動，iOS 也可能中止活動；不要從多工畫面強制關閉飛躍，強制關閉後背景路線與監測都會停止。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("背景使用引導")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// 路徑與提醒：執行中編輯、路徑開始方式、斷線通知。
private struct RouteReminderSettingsView: View {
    @AppStorage("route.editWhileRunning") private var editWhileRunning = false
    @AppStorage("route.startMode") private var startMode = "詢問"
    @AppStorage("notify.disconnect") private var notifyOnDisconnect = true
    @State private var authStatus: UNAuthorizationStatus = .notDetermined

    private var authExplanation: String {
        switch authStatus {
        case .authorized, .provisional, .ephemeral:
            return "系統已允許通知；實際橫幅與聲音依 iPhone 通知及專注模式設定。"
        case .denied:
            return "系統尚未允許通知；請到 iPhone 設定允許飛躍通知，斷線提醒才會出現。"
        default:
            return "尚未決定通知權限；按下方按鈕啟用後，斷線時才會提醒。"
        }
    }

    var body: some View {
        Form {
            Section {
                Toggle("執行中可編輯路徑", isOn: $editWhileRunning)
            } header: {
                Text("路徑編輯")
            } footer: {
                Text("開啟時，一般／種花／跳躍路徑執行中或暫停中可點地圖加點；關閉後，執行中點地圖不會加點。")
            }

            Section {
                Picker("路徑開始方式", selection: $startMode) {
                    ForEach(["詢問", "重新開始", "接續"], id: \.self) {
                        Text($0).tag($0)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("路徑開始方式")
            } footer: {
                Text("路徑已有進度時按開始怎麼處理：詢問是每次問要重新開始還是接續；重新開始是從頭跑；接續是從上次進度繼續。")
            }

            Section {
                Toggle("連線中斷時通知", isOn: $notifyOnDisconnect)
                    .onChange(of: notifyOnDisconnect) { _, enabled in
                        if enabled {
                            Task {
                                _ = try? await UNUserNotificationCenter
                                    .current().requestAuthorization(
                                        options: [.alert, .sound, .badge])
                                await refreshAuthStatus()
                            }
                        }
                    }
                Text(authExplanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("啟用 / 檢查通知權限") {
                    Task {
                        _ = try? await UNUserNotificationCenter.current()
                            .requestAuthorization(options: [.alert, .sound, .badge])
                        await refreshAuthStatus()
                    }
                }
                Button("開啟 iPhone 通知設定") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            } header: {
                Text("斷線通知")
            } footer: {
                Text("定位通道確認中斷時提醒一次，不會重複提醒；App 被強制關閉後無法監測，也不會發出通知。")
            }
        }
        .navigationTitle("路徑與提醒")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refreshAuthStatus() }
    }

    private func refreshAuthStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authStatus = settings.authorizationStatus
    }
}

// 懸浮與小提示：懸浮資訊開關（畫中畫實作見 FloatingInfoPiP.swift，
// AppState 依引擎狀態啟用／收起；這裡切換立即生效）。
private struct FloatingSettingsView: View {
    @EnvironmentObject private var appState: AppState
    @AppStorage("floating.enabled") private var floatingEnabled = true

    var body: some View {
        Form {
            Section {
                Toggle("懸浮資訊", isOn: $floatingEnabled)
                    .onChange(of: floatingEnabled) { _, _ in
                        appState.applyFloatingSetting()
                    }
            } header: {
                Text("懸浮資訊")
            } footer: {
                Text("開啟後，路徑開始執行才會在滑出飛躍或切換其他 App 時顯示懸浮資訊（模式／輪次／目前點／剩餘時間）；暫停、停止／完成或清除路徑後收起，回到飛躍即收起，設定會記住。請允許 iPhone 設定 → 一般 → 畫中畫 → 自動開始畫中畫。懸浮只顯示資訊；路徑背景執行仍使用設定第一層的「背景維持」。")
            }
        }
        .navigationTitle("懸浮與小提示")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// 備份、日誌與更新：雲端備份狀態、診斷日誌、檢查更新。
private struct BackupLogUpdateView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        List {
            Section {
                LabeledContent("已儲存路線",
                               value: "\(appState.store.routes.count) 條")
                LabeledContent("地標",
                               value: "\(appState.store.landmarks.count) 個")
            } header: {
                Text("雲端備份")
            } footer: {
                Text("雲端備份需原版帳號協定，尚未還原；資料目前只存在本機。")
            }

            Section("診斷日誌") {
                NavigationLink("診斷日誌") { DiagnosticView() }
            }

            Section {
                LabeledContent("版本", value: "1.2.1 (161) iOS 18 重製")
            } header: {
                Text("檢查更新")
            } footer: {
                Text("更新檢查尚未還原；新版需重新編譯安裝。")
            }
        }
        .navigationTitle("備份、日誌與更新")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// 手機與連線：配對檔案匯入、定位模擬狀態與連線、路線設定入口。
private struct PhoneConnectionSettingsView: View {
    @EnvironmentObject private var appState: AppState
    @State private var importFile = false

    var body: some View {
        List {
            Section("配對檔案") {
                if appState.pairing.hasPairing {
                    Label("已保存配對資料\(appState.pairing.pairingIdentifier.map { "：\($0)" } ?? "")",
                          systemImage: "checkmark.circle")
                    if let date = appState.pairing.importedAt {
                        LabeledContent("匯入時間",
                                       value: date.formatted(
                                           date: .abbreviated,
                                           time: .shortened))
                    }
                    Button("刪除配對檔案", role: .destructive) {
                        appState.pairing.deletePairing()
                        appState.simulator.refreshPairingState()
                    }
                } else {
                    Label("尚未匯入配對檔案", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                }
                Button(appState.pairing.hasPairing
                       ? "重新匯入配對檔案" : "匯入配對檔案") {
                    importFile = true
                }
                if let error = appState.pairing.lastErrorMessage {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                Text("手動匯入需使用自己的 Remote pairing 檔；SideStore 配對檔不適用。新配對確認後才儲存，失敗會保留原配對。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("定位模擬") {
                LabeledContent("定位模擬狀態",
                               value: appState.simulator.stateText)
                Button("連線定位服務") {
                    Task { await appState.simulator.connect() }
                }
                Text("連線前請先開啟 LocalDevVPN App 按 Connect（免費簽名無法內建 tunnel，需外部 App 把連線繞回本機），並確認已開啟開發者模式。沒開 LocalDevVPN，定位一定不會變。")
                    .font(.caption).foregroundStyle(.secondary)
                Link("取得 LocalDevVPN",
                     destination: URL(string:
                        "https://apps.apple.com/search?term=LocalDevVPN")!)
                if let error = appState.simulator.lastErrorMessage {
                    Text(error).font(.caption).foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
            Section("連線診斷") {
                LabeledContent("配對檔",
                               value: appState.pairing.hasPairing
                                   ? "已匯入" : "未匯入")
                LabeledContent("定位服務狀態",
                               value: appState.simulator.stateText)
                if appState.simulator.diagnosticLog.isEmpty {
                    Text("尚未連線過。按上方「連線定位服務」後，這裡會逐步顯示：配對檔、LocalDevVPN、配對驗證／tunnel／定位服務、送出座標。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(appState.simulator.diagnosticLog
                        .enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                    Button("複製診斷紀錄") {
                        UIPasteboard.general.string =
                            appState.simulator.diagnosticLog
                                .joined(separator: "\n")
                    }
                }
            }
            Section("路線設定") {
                NavigationLink("種花路線設定") { FlowerSettingsView() }
                NavigationLink("跳躍路徑設定") { JumpSettingsView() }
            }
        }
        .navigationTitle("手機與連線")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $importFile,
                      allowedContentTypes: [.propertyList, .data]) { result in
            switch result {
            case .success(let url):
                if appState.pairing.importPairingFile(from: url) {
                    appState.simulator.refreshPairingState()
                    appState.statusMessage = "配對檔案已匯入"
                }
            case .failure(let error):
                appState.pairing.lastErrorMessage = error.localizedDescription
            }
        }
    }
}

struct DiagnosticView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        List {
            LabeledContent("配對檔案",
                           value: appState.pairing.hasPairing ? "已匯入" : "未匯入")
            LabeledContent("定位模擬", value: appState.simulator.stateText)
            LabeledContent("目前模式", value: appState.engine.mode.rawValue)
            LabeledContent("路線點數", value: "\(appState.engine.pointCount)")
            LabeledContent("播放狀態",
                           value: String(describing: appState.engine.state))
            if let point = appState.engine.currentPosition {
                LabeledContent("目前座標",
                               value: String(format: "%.6f, %.6f",
                                             point.latitude, point.longitude))
            }
            Section {
                Text("定位模擬後端已接上（idevice remote pairing + tunnel + 開發者定位服務）；需先開 LocalDevVPN 並匯入 Remote pairing 檔，連線後座標才會送到系統定位。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("診斷")
    }
}

struct JumpSettingsView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Form {
            Section("跳躍") {
                Stepper("移動前等待：\(appState.engine.jumpWaitBeforeSeconds) 秒",
                        value: appState.engineBinding(\.jumpWaitBeforeSeconds), in: 0...300)
                Stepper("到點後等待：\(appState.engine.jumpWaitAfterSeconds) 秒",
                        value: appState.engineBinding(\.jumpWaitAfterSeconds), in: 0...300)
                LabeledContent("跳躍半徑",
                               value: "\(Int(appState.engine.jumpRadiusMeters)) 公尺")
                Slider(value: appState.engineBinding(\.jumpRadiusMeters),
                       in: 0...200, step: 5)
                Toggle("反序（從最後一點開始走）",
                       isOn: appState.engineBinding(\.jumpReverse))
            }
        }
        .navigationTitle("跳躍路徑設定")
    }
}

// 巢狀 ObservableObject 屬性的 Binding（$appState.engine.x 無法直接用）。
extension AppState {
    func engineBinding<Value>(_ keyPath: ReferenceWritableKeyPath<RouteEngine, Value>) -> Binding<Value> {
        Binding(get: { self.engine[keyPath: keyPath] },
                set: { self.engine[keyPath: keyPath] = $0 })
    }
}
