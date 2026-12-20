import Foundation
import Combine

// 深層連結（與原版一致）：
//   freeway-mobile://offset/<code>   偏移路線
//   freeway-mobile://phantom/<code>  幻影路徑（隱藏座標，伺服器加密提供）
//   freeway-mobile://route/<code>    路線分享
// 網頁「開啟 FreeWay」按鈕跳轉的就是這個格式，重製版必須註冊同一 scheme，
// 按下去的結果才會跟原版一樣：開 App 並自動載入路線。
//
// 偏移讀取方式照原版 OffsetLink.lookupURL / parse：
//   GET https://autocoolapp.com/api/offset-share/<code>/ac
// 回傳 JSON：{"kind":"offset","label":"...","points":[[lat,lng],...],
//            "flowers":30,"safe":60,"acPhantom":"...","expiresAt":<ms>}
// 注意：座標不在 autocoolapp.com/o/<code> 網頁裡，抓網頁是讀不到的。
@MainActor
final class DeepLinkHandler: ObservableObject {
    @Published var importedPoints: [(lat: Double, lng: Double)] = []
    // 每次成功載入 +1；RootView 觀察它而非點數（同點數的新路線也要載入）。
    @Published var importGeneration = 0
    @Published var statusMessage: String?
    @Published var importedLabel: String = ""
    @Published var importedFlowers: Int?
    @Published var importedSafeMeters: Int?
    // 偏移回應附帶的幻影代碼，之後接幻影讀取時使用，先保留不要丟掉。
    @Published var acPhantomCode: String?
    // 幻影／路線代碼交給 AppState 處理（PhantomClient / APIClient）。
    var onPhantomCode: ((String) -> Void)?
    var onRouteCode: ((String) -> Void)?

    func handle(_ url: URL) {
        guard url.scheme == "freeway-mobile" else { return }
        let kind = url.host ?? ""
        let code = url.pathComponents.dropFirst().first ?? ""
        guard !code.isEmpty else { return }
        switch kind {
        case "offset":
            Task { await loadOffset(code: code) }
        case "phantom":
            statusMessage = "正在讀取幻影路徑…"
            onPhantomCode?(code)
        case "route":
            statusMessage = "正在讀取分享路線…"
            onRouteCode?(code)
        default:
            break
        }
    }

    private struct OffsetShareResponse: Decodable {
        let kind: String?
        let label: String?
        let points: [[Double]]
        let flowers: Int?
        let safe: Int?
        let acPhantom: String?
        let expiresAt: Double? // milliseconds since 1970
    }

    // 剪貼簿偵測到偏移網址時也走同一條讀取流程。
    func loadOffsetFromClipboard(code: String) {
        Task { await loadOffset(code: code) }
    }

    // 偏移連結：照原版向 api/offset-share/<code>/ac 取得 JSON 座標並載入。
    private func loadOffset(code: String) async {
        statusMessage = "正在讀取偏移網址…"
        guard code.range(of: #"^[-_A-Za-z0-9]{1,64}$"#,
                         options: .regularExpression) != nil,
              let url = URL(string:
                "https://autocoolapp.com/api/offset-share/\(code)/ac")
        else {
            statusMessage = "偏移網址已過期或讀不到"
            return
        }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse,
                  http.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                statusMessage = "偏移網址讀不到（HTTP \(code)），可能已過期"
                return
            }
            let share = try JSONDecoder().decode(OffsetShareResponse.self,
                                                 from: data)
            if let expiresAt = share.expiresAt,
               Date(timeIntervalSince1970: expiresAt / 1000) < Date() {
                statusMessage = "偏移網址已過期或讀不到"
                return
            }
            let points = share.points.compactMap { pair
                -> (lat: Double, lng: Double)? in
                guard pair.count >= 2,
                      abs(pair[0]) <= 90, abs(pair[1]) <= 180 else { return nil }
                return (pair[0], pair[1])
            }
            guard !points.isEmpty else {
                statusMessage = "偏移網址已過期或讀不到"
                return
            }
            importedPoints = points
            importGeneration += 1
            importedLabel = share.label ?? ""
            importedFlowers = share.flowers
            importedSafeMeters = share.safe
            acPhantomCode = share.acPhantom
            statusMessage = "已載入 \(points.count) 個偏移座標"
        } catch {
            statusMessage = "偏移網址讀取失敗：\(error.localizedDescription)"
        }
    }
}
