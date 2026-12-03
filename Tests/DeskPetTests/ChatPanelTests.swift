import AppKit
import Testing
@testable import DeskPetCore

@Suite("Chat panel")
@MainActor
struct ChatPanelTests {
    @Test func fontScaleStepsClampsAndReportsChanges() throws {
        let panel = ChatPanel()
        panel.append("你", "hello")
        panel.append("大肥鱼", "# 标题\n正文 body")
        var reported: [CGFloat] = []
        panel.fontScaleChanged = { reported.append($0) }
        #expect(panel.scaledMessageFont == ChatPanel.messageFont)

        let plus = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                                 windowNumber: panel.windowNumber, context: nil, characters: "=",
                                                 charactersIgnoringModifiers: "=", isARepeat: false, keyCode: 24))
        #expect(panel.performKeyEquivalent(with: plus))
        #expect(abs(panel.chatFontScale - 1.1) < 0.001 && reported.count == 1)
        #expect(panel.scaledMessageFont.pointSize > ChatPanel.messageFont.pointSize)
        #expect(panel.input.font!.pointSize > NSFont.systemFontSize)
        #expect(panel.messageLabels.allSatisfy { $0.font == panel.scaledMessageFont })

        for _ in 0..<10 { panel.stepFontScale(1) }
        #expect(panel.chatFontScale == ChatPanel.fontScaleRange.upperBound)
        panel.stepFontScale(0)
        #expect(panel.chatFontScale == 1 && panel.input.font == .deskPetUI && reported.last == 1)

        // Restoring a saved value applies it without echoing it back to the persistence hook.
        let count = reported.count
        panel.chatFontScale = 0.5
        #expect(panel.chatFontScale == ChatPanel.fontScaleRange.lowerBound && reported.count == count)
        #expect(panel.messageLabels.allSatisfy { $0.font!.pointSize < ChatPanel.messageFont.pointSize })
    }

    @Test func hidingIsImmediateEvenWithFade() {
        let panel = ChatPanel()
        panel.setFrameOrigin(CGPoint(x: -20000, y: -20000)) // keep the test window off screen
        panel.makeKeyAndOrderFront(nil)
        #expect(panel.isVisible)
        panel.orderOut(nil)
        #expect(!panel.isVisible)
        panel.makeKeyAndOrderFront(nil)
        #expect(panel.isVisible)
        panel.orderOut(nil)
    }

    @Test func revealReplyScrollsOrAppends() {
        let panel = ChatPanel()
        panel.append("大肥鱼", "已有的总结")
        panel.revealReply("已有的总结")
        #expect(panel.messageLabels.count == 1)
        panel.revealReply("只在气泡里出现过的长提醒")
        #expect(panel.messageLabels.map(\.sourceText) == ["已有的总结", "只在气泡里出现过的长提醒"])
    }
}
