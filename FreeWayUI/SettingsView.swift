import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @State private var importFile = false

    var body: some View {
        NavigationStack {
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
                Section("手機與進階") {
                    LabeledContent("定位模擬狀態",
                                   value: appState.simulator.stateText)
                    Button("連線定位服務") {
                        Task { await appState.simulator.connect() }
                    }
                    Text("連線前請先開啟 LocalDevVPN 並連線（免費簽名無法內建 tunnel，需外部 App 把連線繞回本機），並確認已開啟開發者模式。")
                        .font(.caption).foregroundStyle(.secondary)
                    if let error = appState.simulator.lastErrorMessage {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                    NavigationLink("座標接收") { ClipboardReceiveView() }
                    NavigationLink("診斷") { DiagnosticView() }
                }
                Section("路線設定") {
                    NavigationLink("種花路線設定") { FlowerSettingsView() }
                    NavigationLink("跳躍路徑設定") { JumpSettingsView() }
                    NavigationLink("同心圓設定") { ConcentricSettingsView() }
                }
                Section("資料") {
                    LabeledContent("已儲存路線",
                                   value: "\(appState.store.routes.count) 條")
                    LabeledContent("地標",
                                   value: "\(appState.store.landmarks.count) 個")
                    Text("雲端備份需原版帳號／授權協定，尚未還原；資料目前只存在本機。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("關於") {
                    LabeledContent("版本", value: "1.2.1 (161) iOS 18 重製")
                }
            }
            .navigationTitle("設定")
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

struct FlowerSettingsView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Form {
            Section("種花") {
                Stepper("循環次數：\(appState.engine.flowerLoops == 0 ? "無限" : "\(appState.engine.flowerLoops)")",
                        value: appState.engineBinding(\.flowerLoops), in: 0...999)
                LabeledContent("速度",
                               value: "\(Int(appState.engine.speedKmh)) km/h")
                Slider(value: appState.engineBinding(\.speedKmh), in: 1...60, step: 1)
                Text("花點間直線移動；0 次為無限循環。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("種花路線設定")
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

struct ConcentricSettingsView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Form {
            Section("同心圓") {
                LabeledContent("半徑",
                               value: "\(Int(appState.engine.concentricRadiusMeters)) 公尺")
                Slider(value: appState.engineBinding(\.concentricRadiusMeters),
                       in: 20...1000, step: 10)
                Stepper("圈數：\(appState.engine.concentricRings)",
                        value: appState.engineBinding(\.concentricRings), in: 1...20)
                Button("以目前位置產生同心圓") {
                    if let center = appState.engine.currentPosition
                        ?? appState.engine.points.first {
                        appState.engine.loadConcentric(center: center)
                        appState.selectedTab = 0
                    } else {
                        appState.statusMessage = "請先載入一個座標作為中心。"
                    }
                }
            }
        }
        .navigationTitle("同心圓設定")
    }
}

// 巢狀 ObservableObject 屬性的 Binding（$appState.engine.x 無法直接用）。
extension AppState {
    func engineBinding<Value>(_ keyPath: ReferenceWritableKeyPath<RouteEngine, Value>) -> Binding<Value> {
        Binding(get: { self.engine[keyPath: keyPath] },
                set: { self.engine[keyPath: keyPath] = $0 })
    }
}
