import SwiftUI
import UIKit

// 分享幻影路徑。
// 注意：分享欄位協定未驗證——目前實際送出的只有名稱、座標與是否種花
// （PhantomClient.sharePhantom），本頁其他設定（花種、啾遊名稱、開花時間、
// 速度、循環、偏移等）僅為介面還原，尚未確認原版伺服器是否接受這些欄位，
// 不要假設接收者端會套用。
struct SharePhantomView: View {
    let route: SavedRoute

    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @AppStorage("community.sharerID") private var sharerID = ""

    @State private var phantomLinkEnabled = true
    @State private var offsetLinkEnabled = true
    @State private var showFolderName = false
    @State private var shareToCommunity = true
    @State private var flowerKind = "不加花"
    @State private var communityName = ""
    @State private var bloomTime = ""
    @State private var timeDisplay = "不顯示"
    @State private var initialSpeedKmh = 19
    @State private var moveMode = "跳躍收果"
    @State private var cycleMode = "持續循環"

    @State private var offsetDistanceMeters = 55
    @State private var offsetShortestRoute = true
    @State private var showOffsetSettings = false

    @State private var isGenerating = false
    @State private var generatedLink: String?
    @State private var errorMessage: String?

    private let flowerKinds = ["不加花", "白色花", "紅色花", "黃色花", "藍色花"]
    private let timeDisplayOptions = ["第一圈", "第二圈", "不顯示"]
    private let moveModes = ["跳躍收果", "一般路徑", "種花路徑"]
    private let cycleModes = ["持續循環", "跑完停止"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(route.name).font(.headline)
                        Text("\(route.points.count) 個節點")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("分享者 ID：\(sharerID.isEmpty ? "尚未建立" : sharerID)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section {
                    Toggle("幻影連結", isOn: $phantomLinkEnabled)
                    Toggle("產生偏移座標網址", isOn: $offsetLinkEnabled)
                    Text("偏移：離點 \(offsetDistanceMeters) 公尺・\(offsetShortestRoute ? "最短路線" : "一般路線")")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("分享設定") {
                    Toggle("顯示資料夾名稱", isOn: $showFolderName)
                    Toggle("分享至啾遊自取", isOn: $shareToCommunity)
                    Picker("花種", selection: $flowerKind) {
                        ForEach(flowerKinds, id: \.self) { kind in
                            Text(kind).tag(kind)
                        }
                    }
                    LabeledContent("啾遊名稱") {
                        TextField("輸入啾遊名稱（1～20 字）", text: $communityName)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("開花時間") {
                        TextField("例如 20:40", text: $bloomTime)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numbersAndPunctuation)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("時間：")
                        Picker("時間", selection: $timeDisplay) {
                            ForEach(timeDisplayOptions, id: \.self) { option in
                                Text(option).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        Text("台灣時間；沒有種花紀錄時可以自己填，按不顯示就不寫進分享文字。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Stepper("初始速度：\(initialSpeedKmh) km/h",
                            value: $initialSpeedKmh, in: 1...60)
                    Picker("路徑移動方式", selection: $moveMode) {
                        ForEach(moveModes, id: \.self) { mode in
                            Text(mode).tag(mode)
                        }
                    }
                    Picker("循環方式", selection: $cycleMode) {
                        ForEach(cycleModes, id: \.self) { mode in
                            Text(mode).tag(mode)
                        }
                    }
                    LabeledContent("連結有效期限", value: "1 小時（鎖定）")
                }

                Section {
                    Text("接收者跟隨你的設定，不能調整速度、查看座標、另存或匯出。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("「顯示資料夾名稱」只管分享文字；載入的人一律看得到名稱。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("確認產生後，路線加密上傳並發布至啾遊採果列表。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Button {
                        generateLink()
                    } label: {
                        HStack {
                            Spacer()
                            if isGenerating {
                                ProgressView()
                            }
                            Text("產生分享連結")
                            Spacer()
                        }
                    }
                    .disabled(isGenerating)
                    Button("偏移座標設定") {
                        showOffsetSettings = true
                    }
                    if let generatedLink {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(generatedLink)
                                .font(.caption)
                                .textSelection(.enabled)
                            Button("複製連結", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = generatedLink
                                appState.statusMessage = "已複製分享連結"
                            }
                        }
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("分享幻影路徑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("關閉") { dismiss() }
                }
            }
            .sheet(isPresented: $showOffsetSettings) {
                OffsetSettingsView(distanceMeters: $offsetDistanceMeters,
                                   shortestRoute: $offsetShortestRoute)
            }
        }
    }

    private func generateLink() {
        let trimmedName = communityName.trimmingCharacters(in: .whitespaces)
        let name = trimmedName.isEmpty ? route.name : trimmedName
        let flower = flowerKind != "不加花"
        isGenerating = true
        generatedLink = nil
        errorMessage = nil
        Task {
            do {
                let code = try await PhantomClient.shared.sharePhantom(
                    name: name, points: route.points, flower: flower)
                generatedLink =
                    "https://autocool.coco394.workers.dev/p/\(code)"
            } catch {
                errorMessage = error.localizedDescription
            }
            isGenerating = false
        }
    }
}

// 偏移座標設定。
private struct OffsetSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var distanceMeters: Int
    @Binding var shortestRoute: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper("離點距離：\(distanceMeters) 公尺",
                            value: $distanceMeters, in: 0...500, step: 5)
                    Toggle("最短路線", isOn: $shortestRoute)
                } footer: {
                    Text("偏移座標會把每個點往外移開設定的距離；開啟最短路線時，偏移後的路徑會盡量縮短總長度。")
                }
            }
            .navigationTitle("偏移座標設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
