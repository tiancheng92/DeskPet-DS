import AppKit
import Testing
@testable import DeskPetCore

@Suite("Speech bubble")
@MainActor
struct SpeechBubbleTests {
    @Test func growsThenTruncatesWithEllipsis() {
        let bubble = SpeechBubble()
        let desktop = CGSize(width: 1440, height: 900)
        let short = bubble.fit("短句", within: desktop)
        #expect(!bubble.isTruncated)
        // Text that used to be cut at 124 pt now fits completely.
        let medium = bubble.fit(String(repeating: "一段比较长的视频总结，", count: 14), within: desktop)
        #expect(!bubble.isTruncated && medium.height > short.height && medium.height > 124 + 34)
        let long = bubble.fit(String(repeating: "非常非常长的提醒内容。", count: 80), within: desktop)
        #expect(bubble.isTruncated && long.height <= SpeechBubble.maxTextHeight + 34)
        // A short desktop truncates earlier.
        _ = bubble.fit(String(repeating: "一段比较长的视频总结，", count: 14), within: CGSize(width: 320, height: 120))
        #expect(bubble.isTruncated)
    }
}
