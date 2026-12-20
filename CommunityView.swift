import SwiftUI

// 啾遊自取：依官方教學畫面對齊（分類／搜尋／我的發布／分享者 ID／卡片列表）。
// 列表接原版 API（欄位寬鬆解碼，協定未驗證，見 APIClient 檔頭註解）；
// 點卡片優先用幻影代碼載入，其次單點座標。
struct CommunityView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @AppStorage("community.sharerID") private var sharerID = ""
    @State private var category = "採果"
    @State private var searchText = ""
    @State private var mineOnly = false
    @State private var items: [CommunityMushroom] = []
    @State private var loadError: String?
    @State private var isLoading = false
    @State private var showPublish = false
    @State private var showEditSharerID = false
    @State private var sharerIDDraft = ""
    @State private var publishTitle = ""
    @State private var publishCategory = "採果"
    @State private var publishBloomTime = ""
    @State private var publishPlace = ""
    private let categories = ["蘑菇", "美片", "採果", "圓種", "純點"]

    // 原版 feed kind：mushroom/pure/postcard/flower（伺服器已依 kind 篩選）。
    private var feedKind: String {
        switch category {
        case "蘑菇": return "mushroom"
        case "美片": return "postcard"
        case "純點": return "pure"
        default: return "flower" // 採果 / 圓種
        }
    }

    private var filtered: [CommunityMushroom] {
        items.filter { item in
            if mineOnly {
                guard !sharerID.isEmpty, item.publisher == sharerID else { return false }
            }
            let query = searchText.trimmingCharacters(in: .whitespaces)
            guard !query.isEmpty else { return true }
            return [item.title, item.category, item.publisher, item.place]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                Picker("分類", selection: $category) {
                    ForEach(categories, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜尋名稱、種類或分享者", text: $searchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 10))

                Toggle("我的發布", isOn: $mineOnly)

                HStack {
                    Button {
                        sharerIDDraft = sharerID
                        showEditSharerID = true
                    } label: {
                        Text("分享者 ID：\(sharerID.isEmpty ? "尚未建立" : sharerID)")
                            .foregroundStyle(.primary)
                    }
                    Spacer()
                    Button { Task { await load() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("重新整理")
                }

                Button {
                    publishCategory = category
                    showPublish = true
                } label: {
                    HStack {
                        Image(systemName: "plus")
                        Text("發布")
                        Spacer()
                    }
                    .font(.headline)
                }

                cardList
            }
            .padding(.horizontal)
            .navigationTitle("啾遊自取")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        appState.statusMessage = "目前沒有新通知。"
                    } label: {
                        Image(systemName: "bell")
                    }
                    .accessibilityLabel("通知")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("關閉") { dismiss() }
                }
            }
            .task { await load() }
            .onChange(of: category) { Task { await load() } }
            .alert("分享者 ID", isPresented: $showEditSharerID) {
                TextField("輸入分享者 ID", text: $sharerIDDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("儲存") {
                    sharerID = sharerIDDraft
                        .trimmingCharacters(in: .whitespaces)
                }
                Button("取消", role: .cancel) { }
            } message: {
                Text("用來篩選「我的發布」，發布時也會附上。")
            }
            .sheet(isPresented: $showPublish) { publishSheet }
        }
    }

    private var cardList: some View {
        List {
            if isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("載入啾遊分享中…").foregroundStyle(.secondary)
                }
                .listRowSeparator(.hidden)
            } else if let loadError {
                VStack(alignment: .leading, spacing: 8) {
                    // loadError 為友善文字（APIError 已轉換，不含 raw JSON）。
                    Text("啾遊載入失敗：\(loadError)")
                        .font(.caption).foregroundStyle(.red)
                    Button("重新載入") { Task { await load() } }
                }
                .listRowSeparator(.hidden)
            } else if filtered.isEmpty {
                Text(emptyMessage)
                    .font(.caption).foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
            }
            ForEach(filtered) { item in
                Button { open(item) } label: { card(item) }
                    .buttonStyle(.plain)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 5, leading: 0,
                                              bottom: 5, trailing: 0))
            }
        }
        .listStyle(.plain)
        .refreshable { await load() }
    }

    private var emptyMessage: String {
        if mineOnly && sharerID.isEmpty {
            return "尚未建立分享者 ID，點上方「分享者 ID」先設定，才能看我的發布。"
        }
        if mineOnly { return "你還沒有發布過啾遊分享。" }
        return "目前沒有符合的啾遊分享。"
    }

    private func card(_ item: CommunityMushroom) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Text(item.title.isEmpty ? "啾遊分享" : item.title)
                    .font(.headline)
                    .foregroundStyle(.teal)
                Spacer()
                if !item.bloomTimeText.isEmpty {
                    Text("開花 \(item.bloomTimeText)（台灣時間）")
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .foregroundStyle(.orange)
                }
            }
            Text("發布者：\(item.publisher.isEmpty ? "未知" : item.publisher)")
                .font(.subheadline)
            Text("載入人數：\(item.loadCount)")
                .font(.subheadline)
            let detail = detailLine(item)
            if !detail.isEmpty {
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            if !item.place.isEmpty {
                Text(item.place).font(.caption).foregroundStyle(.secondary)
            }
            if !item.remainingText.isEmpty {
                Text(item.remainingText).font(.caption).foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 14))
    }

    private func detailLine(_ item: CommunityMushroom) -> String {
        var parts: [String] = []
        if item.nodeCount > 0 { parts.append("\(item.nodeCount) 個節點") }
        if !item.durationText.isEmpty { parts.append(item.durationText) }
        return parts.joined(separator: "・")
    }

    private var publishSheet: some View {
        NavigationStack {
            Form {
                Section("發布啾遊分享") {
                    TextField("名稱", text: $publishTitle)
                    Picker("分類", selection: $publishCategory) {
                        ForEach(categories, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("開花時間（例 14:30）", text: $publishBloomTime)
                        .keyboardType(.numbersAndPunctuation)
                    TextField("地點", text: $publishPlace)
                }
                Section {
                    Text("會附上目前路線位置（若有）與分享者 ID。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("發布")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showPublish = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("發布") { publish() }
                        .disabled(publishTitle
                            .trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            items = try await APIClient.shared.fetchCommunity(kind: feedKind)
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func open(_ item: CommunityMushroom) {
        if !item.code.isEmpty {
            appState.handlePhantomCode(item.code)
        } else if let point = item.point {
            appState.loadPoints([point],
                                name: item.title.isEmpty ? "啾遊分享" : item.title,
                                mode: .single)
        } else {
            appState.statusMessage = "這則啾遊分享沒有可載入的幻影代碼或座標。"
        }
    }

    private func publish() {
        showPublish = false
        Task {
            do {
                try await APIClient.shared.publishCommunity(
                    title: publishTitle, place: publishPlace,
                    point: appState.engine.currentPosition,
                    category: publishCategory, sharerID: sharerID,
                    bloomTime: publishBloomTime
                        .trimmingCharacters(in: .whitespaces))
                publishTitle = ""
                publishBloomTime = ""
                publishPlace = ""
                await load()
            } catch {
                loadError = error.localizedDescription
            }
        }
    }
}
