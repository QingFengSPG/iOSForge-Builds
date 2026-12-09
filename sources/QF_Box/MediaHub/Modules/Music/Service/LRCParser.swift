import Foundation

struct LyricLine: Identifiable, Equatable, Sendable {
    let id: Int
    let time: TimeInterval
    let text: String
}

enum LRCParser {
    private static let timestampRegex = try! NSRegularExpression(
        pattern: #"\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]"#
    )
    private static let offsetRegex = try! NSRegularExpression(
        pattern: #"\[offset:([+-]?\d+)\]"#,
        options: [.caseInsensitive]
    )

    /// 解析标准 LRC 文本（支持单行多时间戳与 [offset:ms] 标签）
    static func parse(_ rawLRC: String) -> [LyricLine] {
        guard !rawLRC.isEmpty else { return [] }

        var offsetSeconds: TimeInterval = 0
        var parsedItems: [(time: TimeInterval, text: String)] = []

        let rawLines = rawLRC.components(separatedBy: .newlines)
        for line in rawLines {
            let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedLine.isEmpty else { continue }

            let nsLine = trimmedLine as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)

            if let offsetMatch = offsetRegex.firstMatch(in: trimmedLine, range: fullRange),
               offsetMatch.numberOfRanges > 1 {
                let msString = nsLine.substring(with: offsetMatch.range(at: 1))
                if let ms = Double(msString) {
                    offsetSeconds = ms / 1000.0
                }
                continue
            }

            let matches = timestampRegex.matches(in: trimmedLine, range: fullRange)
            guard !matches.isEmpty else { continue }

            // 剔除所有时间标签后保留纯歌词正文
            let lyricText = timestampRegex
                .stringByReplacingMatches(in: trimmedLine, range: fullRange, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            guard !lyricText.isEmpty else { continue }

            for match in matches {
                guard match.numberOfRanges >= 3 else { continue }
                let minStr = nsLine.substring(with: match.range(at: 1))
                let secStr = nsLine.substring(with: match.range(at: 2))
                guard let minutes = Double(minStr), let seconds = Double(secStr) else { continue }

                var fraction: Double = 0
                if match.range(at: 3).location != NSNotFound {
                    let fracStr = nsLine.substring(with: match.range(at: 3))
                    if let fracVal = Double(fracStr) {
                        fraction = fracVal / pow(10.0, Double(fracStr.count))
                    }
                }

                let adjustedTime = max(0, minutes * 60.0 + seconds + fraction - offsetSeconds)
                parsedItems.append((time: adjustedTime, text: lyricText))
            }
        }

        let sorted = parsedItems.sorted { $0.time < $1.time }
        return sorted.enumerated().map { index, item in
            LyricLine(id: index, time: item.time, text: item.text)
        }
    }

    /// 二分查找当前时间对应的高亮歌词行下标
    static func activeLineIndex(at currentTime: TimeInterval, in lines: [LyricLine]) -> Int? {
        guard !lines.isEmpty else { return nil }

        let targetTime = currentTime + 0.05
        if targetTime < lines[0].time {
            return nil
        }

        var low = 0
        var high = lines.count - 1
        var result = 0

        while low <= high {
            let mid = low + (high - low) / 2
            if lines[mid].time <= targetTime {
                result = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }

        return result
    }
}
