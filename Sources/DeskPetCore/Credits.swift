import AppKit
import SwiftUI

struct CreditsView: View {
    let paragraphs: [String]

    init() throws {
        guard let url = Bundle.main.url(forResource:"NOTICE",withExtension:"md") else {
            throw ExtensionError("找不到随应用附带的素材署名。")
        }
        paragraphs = try String(contentsOf:url,encoding:.utf8)
            .components(separatedBy:"\n\n")
            .map { $0.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:"\n",with:" ") }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                ForEach(paragraphs.indices,id:\.self) { index in
                    let text = paragraphs[index]
                    if text.hasPrefix("# ") || text == "MIT License" {
                        Text(text.hasPrefix("# ") ? String(text.dropFirst(2)) : text)
                            .font(.headline).foregroundStyle(Color(nsColor:ChatPalette.ink))
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        Text((try? AttributedString(markdown:text,options:.init(interpretedSyntax:.inlineOnly))) ?? AttributedString(text))
                            .fixedSize(horizontal:false,vertical:true)
                    }
                }
            }.frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
            .padding(16).background(Color(nsColor:ChatPalette.rice),in:RoundedRectangle(cornerRadius:12))
            .padding(14)
        }
    }
}

extension DeskPet {
    @objc func credits() {
        do {
            if creditsPanel == nil {
                creditsPanel = try PetInfoPanel(title:"素材署名",heading:"素材署名",content:CreditsView())
            }
            NSApp.activate(ignoringOtherApps:true)
            creditsPanel?.makeKeyAndOrderFront(nil)
        } catch { PetToast.shared.show(error.localizedDescription, isError: true) }
    }
}
