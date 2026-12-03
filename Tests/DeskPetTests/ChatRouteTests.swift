import Foundation
import Testing
@testable import DeskPetCore

@Suite("Chat routing")
struct ChatRouteTests {
    @Test func energyAndBalanceRoutes() {
        #expect(ChatRoute.classify(input: "防御龙还有多少能量？", hasAttachments: false) == .energy)
        #expect(ChatRoute.classify(input: "GPT 用量", hasAttachments: false) == .energy)
        #expect(ChatRoute.classify(input: "防御龙还有多少能量？", hasAttachments: true) == .conversation)
        #expect(ChatRoute.classify(input: "防御龙是谁？", hasAttachments: false) == .conversation)

        #expect(ChatRoute.classify(input: "还有多少鲸元券？", hasAttachments: false) == .balance(includeCache: false))
        #expect(ChatRoute.classify(input: ChatRoute.accountQuery, hasAttachments: false) == .balance(includeCache: true))
        #expect(ChatRoute.classify(input: ChatRoute.accountQuery, hasAttachments: true) == .conversation)
        #expect(ChatRoute.classify(input: "鲸元券怎么充值？", hasAttachments: false) == .conversation)
    }

    @Test func summaryIntentDetection() {
        // Explicit video/subtitle mentions always route to the summary, watching or not.
        #expect(ChatRoute.classify(input: "帮我总结一下当前正在看的视频", hasAttachments: false) == .summary)
        #expect(ChatRoute.classify(input: "概括一下字幕", hasAttachments: false) == .summary)
        #expect(ChatRoute.classify(input: "给这个视频写个摘要", hasAttachments: false) == .summary)
        // Bare short forms only while a subtitled video is being watched.
        for bare in ["总结一下", "帮我总结一下", "概括一下", "总结下"] {
            #expect(ChatRoute.classify(input: bare, hasAttachments: false) == .conversation)
            #expect(ChatRoute.classify(input: bare, hasAttachments: false, watchingVideo: true) == .summary)
        }
        #expect(ChatRoute.classify(input: "总结一下这篇文章", hasAttachments: false, watchingVideo: true) == .conversation)
        #expect(ChatRoute.classify(input: "这个视频好看吗", hasAttachments: false, watchingVideo: true) == .conversation)
        // Attachments are answered by the model, never by the subtitle reader.
        #expect(ChatRoute.classify(input: "总结这个视频", hasAttachments: true, watchingVideo: true) == .conversation)
        // The automatic summary of the watched video has no user input.
        #expect(ChatRoute.classify(input: nil, hasAttachments: false, summaryVideo: "/video/BV1?1") == .summary)
        #expect(ChatRoute.classify(input: nil, hasAttachments: false) == .conversation)
    }

    @Test func workingPoseFollowsDesktopToolStatus() {
        // DeepSeek.respond currently formats tool progress inline; keep this literal in sync with DeepSeek.swift.
        #expect(DesktopTool.balance.statusText == "正在查询" + DesktopTool.balance.title + "…")
        #expect(DesktopTool.biliScroll.statusText == "正在刷B 站视频…")
        #expect(DesktopTool.createEvent.statusText == "正在准备创建日历日程…")
        #expect(Set(DesktopTool.allCases.map(\.statusText)).count == DesktopTool.allCases.count)

        #expect(ChatRoute.workingPose(forStatus: "正在查询DeepSeek 余额…") == .archiving)
        #expect(ChatRoute.workingPose(forStatus: DesktopTool.cache.statusText) == .archiving)
        #expect(ChatRoute.workingPose(forStatus: DesktopTool.nearby.statusText) == .paceSearch)
        #expect(ChatRoute.workingPose(forStatus: DesktopTool.biliScroll.statusText) == .paceSearch)
        #expect(ChatRoute.workingPose(forStatus: DesktopTool.biliSchedule.statusText) == .paceSearch)
        #expect(ChatRoute.workingPose(forStatus: DesktopTool.web.statusText) == .busyTyping)
        #expect(ChatRoute.workingPose(forStatus: DesktopTool.codexUsage.statusText) == .busyTyping)
        #expect(ChatRoute.workingPose(forStatus: DesktopTool.createReminder.statusText) == nil)
        for tool in DesktopTool.allCases {
            #expect(ChatRoute.workingPose(forStatus: tool.statusText) == tool.workingPose)
        }

        // Non-tool lines keep the keyword heuristics.
        #expect(ChatRoute.workingPose(forStatus: "正在调用 fetch_page…") == .busyTyping)
        #expect(ChatRoute.workingPose(forStatus: "正在调用 搜索文档…") == .paceSearch)
        #expect(ChatRoute.workingPose(forStatus: "大肥鱼在想…") == nil)
        #expect(ChatRoute.workingPose(forStatus: "正在获取完整答复…") == nil)
    }
}
