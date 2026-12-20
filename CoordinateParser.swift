import Foundation

// 解析使用者貼上的座標文字：每行一組「緯度,經度」（也接受空白分隔、
// 全形逗號、括號與前後雜訊文字）。偏移網頁的版本清單就是這種格式。
enum CoordinateParser {
    private static let pattern =
        #"(-?\d{1,2}(?:\.\d+)?)\s*[,，\s]\s*(-?\d{1,3}(?:\.\d+)?)"#

    static func parse(_ text: String) -> [CoordinatePoint] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var result: [CoordinatePoint] = []
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let range = NSRange(trimmed.startIndex..., in: trimmed)
            guard let match = regex.firstMatch(in: trimmed, range: range),
                  let r1 = Range(match.range(at: 1), in: trimmed),
                  let r2 = Range(match.range(at: 2), in: trimmed),
                  let lat = Double(trimmed[r1]),
                  let lng = Double(trimmed[r2]),
                  abs(lat) <= 90, abs(lng) <= 180,
                  // 避免把一般數字（例如日期、金額）誤判成座標：
                  // 要求至少一邊帶小數點。
                  trimmed[r1].contains(".") || trimmed[r2].contains(".")
            else { continue }
            result.append(CoordinatePoint(latitude: lat, longitude: lng))
        }
        return result
    }

    static func parseSingle(_ text: String) -> CoordinatePoint? {
        parse(text).first
    }

    static func format(_ points: [CoordinatePoint]) -> String {
        points.map { String(format: "%.6f,%.6f", $0.latitude, $0.longitude) }
            .joined(separator: "\n")
    }
}
