import SwiftUI

// 啾遊／啾菇社群：列表接原版 API（欄位寬鬆解碼，待實測），
// 點選有座標的蘑菇可載入地圖。
struct CommunityView: View {
    @EnvironmentObject private var appState: AppState
    @State private var filter = "全部"
    @State private var mushrooms: [CommunityMushroom] = []
    @State private var loadError: String?
    @State private var isLoading = false
    @State private var showPublish = false
    @State private var publishTitle = ""
    @State private var publishPlace = ""
    private let filters = ["全部", "大蘑菇", "元素蘑菇", "水晶", "活動蘑菇"]

    private var filtered: [CommunityMushroom] {
        guard filter != "全部" else { return mushrooms }
        return mushrooms.filter {
            $0.category.contains(filter) || $0.title.contains(filter)
        }
    }

    var body: some View {
        NavigationStack {
            VStack {
                Picker("篩選", selection: $filter) {
                    ForEach(filters, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                List {
                    if isLoading {
                        ProgressView("載入中…")
                    } else if let loadError {
                        Text(loadError).font(.caption).foregroundStyle(.red)
                        Button("重新載入") { Task { await load() } }
                    } else if filtered.isEmpty {
                        Text("目前沒有符合的蘑菇情報。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(filtered) { item in
                        Button { open(item) } label: {
                            HStack {
                                Image(systemName: "leaf.circle.fill")
                                    .foregroundStyle(.pink)
                                VStack(alignment: .leading) {
                                    Text(item.title.isEmpty ? "蘑菇" : item.title)
                                        .foregroundStyle(.primary)
                                    Text(item.place).font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(item.remainingText).font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }
                .refreshable { await load() }
            }
            .navigationTitle("啾菇社群")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showPublish = true } label: {
                        Image(systemName: "square.and.pencil")
                    }
                }
            }
            .task { await load() }
            .alert("發布蘑菇情報", isPresented: $showPublish) {
                TextField("蘑菇種類", text: $publishTitle)
                TextField("地點", text: $publishPlace)
                Button("發布") { publish() }
                Button("取消", role: .cancel) { }
            } message: {
                Text("會附上目前路線位置（若有）。")
            }
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            mushrooms = try await APIClient.shared.fetchCommunity()
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func open(_ item: CommunityMushroom) {
        guard let point = item.point else {
            appState.statusMessage = "這則情報沒有座標。"
            return
        }
        appState.loadPoints([point], name: item.title, mode: .single)
    }

    private func publish() {
        Task {
            do {
                try await APIClient.shared.publishCommunity(
                    title: publishTitle, place: publishPlace,
                    point: appState.engine.currentPosition)
                publishTitle = ""
                publishPlace = ""
                await load()
            } catch {
                loadError = error.localizedDescription
            }
        }
    }
}
