import AppKit
import CoreText

extension NSFont {
    @MainActor static let deskPetUI = NSFont.systemFont(ofSize: NSFont.systemFontSize)

    @MainActor static let speechBubbleText: NSFont = {
        if let url = Bundle.main.url(forResource: "上首软糖体", withExtension: "ttf", subdirectory: "Fonts") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        let fallback = ["Yuanti SC", "YouYuan", "Comic Sans MS", "PingFang SC", "Microsoft YaHei"]
            .map { NSFontDescriptor(fontAttributes: [.family: $0]) }
        let descriptor = NSFontDescriptor(fontAttributes: [.name: "SSRuanTangTi", .cascadeList: fallback])
        return NSFont(descriptor: descriptor, size: 16) ?? .systemFont(ofSize: 16)
    }()
}
