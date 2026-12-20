import Foundation
import UIKit

// 剪貼簿座標偵測（照原版座標接收設定）：
// 切回飛躍時偵測新複製的座標；偏移網址、幻影網址直接打開。
enum ClipboardDetection: Equatable {
    case coordinates([CoordinatePoint])
    case offset(String)
    case phantom(String)
    case route(String)
}

enum ClipboardSettings {
    static var detectEnabled: Bool {
        UserDefaults.standard.object(forKey: "clipboard.detect") as? Bool ?? true
    }
    static var action: String {
        UserDefaults.standard.string(forKey: "clipboard.action") ?? "每次詢問"
    }
    static var offsetAction: String {
        UserDefaults.standard.string(forKey: "clipboard.offsetAction") ?? "每次詢問"
    }
}

final class ClipboardMonitor {
    static let shared = ClipboardMonitor()
    private var lastChangeCount: Int

    private init() {
        lastChangeCount = UIPasteboard.general.changeCount
    }

    // 回前景時呼叫；只有剪貼簿內容變新才偵測，避免重複跳。
    // 注意：讀取其他 App 複製的內容會觸發 iOS「允許貼上」詢問，
    // 與原版行為相同（設定裡有說明）。
    func detectNewContent() -> ClipboardDetection? {
        guard ClipboardSettings.detectEnabled else { return nil }
        let pasteboard = UIPasteboard.general
        guard pasteboard.changeCount != lastChangeCount else { return nil }
        lastChangeCount = pasteboard.changeCount
        guard pasteboard.hasStrings, let text = pasteboard.string,
              !text.isEmpty else { return nil }
        return Self.detect(in: text)
    }

    static func detect(in text: String) -> ClipboardDetection? {
        if let code = firstCapture(PhantomLink.phantomPattern, in: text) {
            return .phantom(code)
        }
        if let code = firstCapture(PhantomLink.offsetPattern, in: text) {
            return .offset(code)
        }
        if let code = firstCapture(PhantomLink.routePattern, in: text) {
            return .route(code)
        }
        let points = CoordinateParser.parse(text)
        if !points.isEmpty { return .coordinates(points) }
        return nil
    }

    private static func firstCapture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let capture = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[capture])
    }
}
