import SwiftUI
import AVFoundation

// 團體種花：房間列表接原版 API（欄位為寬鬆解碼，待實測）；
// 語音需 WebRTC（原版內含 WebRTC.framework）+ 團體 socket
// wss://mushgo-control.coco394.workers.dev/api/group/socket 的
// 信令協定，無法從字串還原完整握手；此處保留介面與麥克風權限流程，
// 不假裝已加入語音。
struct GroupView: View {
    @EnvironmentObject private var appState: AppState
    @State private var rooms: [GroupRoom] = []
    @State private var loadError: String?
    @State private var isLoading = false
    @State private var showCreate = false
    @State private var showJoin = false
    @State private var roomName = ""
    @State private var roomCode = ""
    @State private var roomPassword = ""
    @State private var voiceMessage = "尚未加入語音"

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { showCreate = true } label: {
                        Label("建立團體房間", systemImage: "plus.circle.fill")
                    }
                    Button { showJoin = true } label: {
                        Label("輸入密碼加入", systemImage: "lock.circle")
                    }
                }
                Section("共用房間列表") {
                    if isLoading {
                        ProgressView("載入中…")
                    } else if let loadError {
                        Text(loadError).font(.caption).foregroundStyle(.red)
                        Button("重新載入") { Task { await loadRooms() } }
                    } else if rooms.isEmpty {
                        Text("目前沒有公開房間。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(rooms) { room in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(room.name.isEmpty ? "未命名房間" : room.name)
                                Text(room.hostStatus.isEmpty
                                     ? "等待房主位置" : room.hostStatus)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Label("\(room.memberCount)", systemImage: "person.2")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Section("語音") {
                    Label(voiceMessage, systemImage: "mic.slash")
                        .foregroundStyle(.secondary)
                    Button("加入語音") { requestVoice() }
                }
            }
            .navigationTitle("團體種花")
            .refreshable { await loadRooms() }
            .task { await loadRooms() }
            .alert("建立團體房間", isPresented: $showCreate) {
                TextField("房間名稱", text: $roomName)
                SecureField("密碼（可留空）", text: $roomPassword)
                Button("建立") { createRoom() }
                Button("取消", role: .cancel) { }
            }
            .alert("輸入密碼加入", isPresented: $showJoin) {
                TextField("房間代碼", text: $roomCode)
                SecureField("密碼", text: $roomPassword)
                Button("加入") { joinRoom() }
                Button("取消", role: .cancel) { }
            }
        }
    }

    private func loadRooms() async {
        isLoading = true
        defer { isLoading = false }
        do {
            rooms = try await APIClient.shared.fetchGroupRooms()
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func createRoom() {
        Task {
            do {
                try await APIClient.shared.createGroupRoom(
                    name: roomName, password: roomPassword)
                appState.statusMessage = "已建立團體房間"
                await loadRooms()
            } catch {
                loadError = error.localizedDescription
            }
        }
    }

    private func joinRoom() {
        Task {
            do {
                try await APIClient.shared.joinGroupRoom(
                    code: roomCode, password: roomPassword)
                appState.statusMessage = "已加入團體房間"
                await loadRooms()
            } catch {
                loadError = error.localizedDescription
            }
        }
    }

    private func requestVoice() {
        AVAudioApplication.requestRecordPermission { granted in
            Task { @MainActor in
                voiceMessage = granted
                    ? "麥克風已授權；WebRTC 語音信令協定待還原，尚未真正加入語音。"
                    : "麥克風未授權，無法加入語音。"
            }
        }
    }
}
