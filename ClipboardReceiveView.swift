import SwiftUI
import UIKit

// 座標接收（依原版截圖）：剪貼簿偵測與幻影／偏移連結處理。
// 幻影連結格式必須與原版一致，否則隱藏座標讀不出來：
//   https://autocool.coco394.workers.dev/p/<code>
//   https://mushgo-control.coco394.workers.dev/p/<code>
//   https://autocoolapp.com/o/<code>   （偏移）
enum PhantomLink {
    static let phantomPattern =
        #"(?i)https?://(?:autocool|mushgo-control)\.coco394\.workers\.dev/p/([A-Za-z0-9]{1,32})(?![A-Za-z0-9])"#
    static let routePattern =
        #"(?i)https?://(?:autocool|mushgo-control)\.coco394\.workers\.dev/r/([A-Za-z0-9]{1,32})(?![A-Za-z0-9])"#
    static let offsetPattern =
        #"(?i)https?://(?:www\.)?autocoolapp\.com/o/([A-Za-z0-9]{1,32})(?![A-Za-z0-9])"#
}

// 由「設定與連線」子頁 push 進來，不再自帶 NavigationStack。
struct ClipboardReceiveView: View {
    @AppStorage("clipboard.detect") private var detect = true
    @AppStorage("clipboard.action") private var action = "每次詢問"
    @AppStorage("clipboard.offsetAction") private var offsetAction = "每次詢問"
    private let actions = ["每次詢問", "顯示在地圖", "儲存地標", "加入路徑",
                           "從路徑移除", "繞行一圈", "直接定位", "複製到剪貼簿", "無動作"]

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $detect) {
                    VStack(alignment: .leading) {
                        Text("剪貼簿座標偵測").bold()
                        Text("切回飛躍時，偵測新複製的座標。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("剪貼簿偵測後動作").bold()
                    Text("一個或整串座標都會跳；偏移、幻影、路徑分享網址直接打開（「偏移網址偵測後動作」選無動作就不理）。")
                        .font(.caption).foregroundStyle(.secondary)
                    Picker("", selection: $action) {
                        ForEach(actions, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.menu)
                }
                Button("到 iPhone 設定允許貼上") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Text("iPhone 讀別的 App 複製的內容會先問「允許貼上」；到 iPhone「設定 → App → FreeWay → 從其他 App 貼上」選「允許」就不會再問。飛躍自己複製的不算。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("偏移網址偵測後動作") {
                Picker("", selection: $offsetAction) {
                    ForEach(["每次詢問", "一般路徑", "跳躍路徑", "無動作"], id: \.self) {
                        Text($0).tag($0)
                    }
                }
                .pickerStyle(.segmented)
                Text("點偏移網址後怎麼跑。複製偏移網址後切回飛躍、在「導入幻影」貼上，或在官網按「開啟 FreeWay」，都照這個設定走。選「無動作」：官網進來的偏移網址不跳、不跑（有帶幻影的照跑幻影）；複製的偏移、幻影、路徑分享網址都不理。自己在「導入幻影」貼上的照「每次詢問」。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("座標接收")
        .navigationBarTitleDisplayMode(.inline)
    }
}
