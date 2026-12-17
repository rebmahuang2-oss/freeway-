import SwiftUI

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

struct ClipboardReceiveView: View {
    @AppStorage("clipboard.detect") private var detect = true
    @AppStorage("clipboard.action") private var action = "每次詢問"
    @AppStorage("clipboard.offsetAction") private var offsetAction = "每次詢問"
    private let actions = ["每次詢問", "顯示在地圖", "儲存地標", "加入路徑",
                           "從路徑移除", "繞行一圈", "直接定位", "複製到剪貼簿", "無動作"]

    var body: some View {
        NavigationStack {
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
                        Text("一個或整串座標都會跳；偏移網址、幻影網址直接打開。")
                            .font(.caption).foregroundStyle(.secondary)
                        Picker("", selection: $action) {
                            ForEach(actions, id: \.self) { Text($0).tag($0) }
                        }
                        .pickerStyle(.menu)
                    }
                    Text("iPhone 讀別的 App 複製的內容會先問「允許貼上」；到 iPhone「設定 → App → FreeWay → 從其他 App 貼上」選「允許」就不會再問。飛躍自己複製的不算。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("偏移網址偵測後動作") {
                    Picker("", selection: $offsetAction) {
                        ForEach(["每次詢問", "一般路徑", "跳躍路徑"], id: \.self) {
                            Text($0).tag($0)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text("點偏移網址後怎麼跑；選跳躍就直接載入跳躍路徑，不用另外設定，按開始才會動。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("iPhone 目前在「導入幻影」貼上整段訊息或網址時讀取；點網址直接開飛躍要等官網另外配合。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("座標接收")
        }
    }
}
