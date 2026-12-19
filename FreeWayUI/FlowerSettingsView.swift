import SwiftUI

// 種花路線設定：每一輪的走法、半徑、圈數與等待時間。
// 以 JSON 存入 @AppStorage("flower.roundsJSON")；套用時輪數同步到
// engine.flowerLoops。注意：引擎目前只讀 flowerLoops（總輪數），
// 每輪的半徑／等待等細項尚未接進 RouteEngine，屬介面與儲存還原。
struct FlowerRound: Codable, Identifiable {
    var id: UUID
    var style: String              // 走法：繞圈／直線
    var radiusMeters: Double       // 半徑（公尺）
    var laps: Double               // 圈數
    var waitBeforeSeconds: Int     // 離開前等待（秒）
    var waitAfterSeconds: Int      // 到點後等待（秒）

    init(id: UUID = UUID(), style: String = "繞圈",
         radiusMeters: Double = 28, laps: Double = 1,
         waitBeforeSeconds: Int = 1, waitAfterSeconds: Int = 3) {
        self.id = id
        self.style = style
        self.radiusMeters = radiusMeters
        self.laps = laps
        self.waitBeforeSeconds = waitBeforeSeconds
        self.waitAfterSeconds = waitAfterSeconds
    }
}

struct FlowerSettingsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @AppStorage("flower.roundsJSON") private var roundsJSON = ""
    @State private var rounds: [FlowerRound] = FlowerSettingsView.loadRounds()

    private let styles = ["繞圈", "直線"]

    var body: some View {
        NavigationStack {
            Form {
                ForEach($rounds) { $round in
                    let index = rounds.firstIndex(where: { $0.id == round.id }) ?? 0
                    Section("第 \(index + 1) 輪") {
                        Picker("走法", selection: $round.style) {
                            ForEach(styles, id: \.self) { style in
                                Text(style).tag(style)
                            }
                        }
                        Stepper("半徑：\(Int(round.radiusMeters.rounded())) m",
                                value: $round.radiusMeters,
                                in: 5...100, step: 1)
                        Stepper("圈數：\(lapsText(round.laps))",
                                value: $round.laps,
                                in: 0.05...10, step: 0.05)
                        Stepper("離開前等待：\(round.waitBeforeSeconds) 秒",
                                value: $round.waitBeforeSeconds, in: 0...300)
                        Stepper("到點後等待：\(round.waitAfterSeconds) 秒",
                                value: $round.waitAfterSeconds, in: 0...300)
                        Text("半徑 5～100 m，圈數 0.05～10，等待 0～300 秒。")
                            .font(.caption).foregroundStyle(.secondary)
                        if rounds.count > 1 {
                            Button("刪除此輪", role: .destructive) {
                                rounds.removeAll { $0.id == round.id }
                            }
                        }
                    }
                }
                Section {
                    Button {
                        rounds.append(FlowerRound())
                    } label: {
                        Text("＋ 新增一輪").frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle("種花路線設定")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(true)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("套用設定") { apply() }
                }
            }
        }
    }

    private func lapsText(_ laps: Double) -> String {
        if laps == laps.rounded() {
            return String(Int(laps))
        }
        return String(format: "%.2f", laps)
    }

    private func apply() {
        let clamped = rounds.map { round -> FlowerRound in
            var copy = round
            copy.radiusMeters = min(max(copy.radiusMeters, 5), 100)
            copy.laps = min(max(copy.laps, 0.05), 10)
            copy.waitBeforeSeconds = min(max(copy.waitBeforeSeconds, 0), 300)
            copy.waitAfterSeconds = min(max(copy.waitAfterSeconds, 0), 300)
            if !styles.contains(copy.style) { copy.style = "繞圈" }
            return copy
        }
        if let data = try? JSONEncoder().encode(clamped),
           let json = String(data: data, encoding: .utf8) {
            roundsJSON = json
        }
        appState.engine.flowerLoops = clamped.count
        appState.statusMessage = "種花設定已套用（\(clamped.count) 輪）"
        dismiss()
    }

    // 供主畫面顯示輪數／讀取設定。無存檔或解碼失敗時回傳預設一輪。
    static func loadRounds() -> [FlowerRound] {
        guard let json = UserDefaults.standard.string(
                forKey: "flower.roundsJSON"),
              let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(
                [FlowerRound].self, from: data),
              !decoded.isEmpty else {
            return [FlowerRound()]
        }
        return decoded
    }
}
