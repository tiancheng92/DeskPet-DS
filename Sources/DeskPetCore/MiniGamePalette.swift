import AppKit

/// Colors for the Core Graphics mini games.
///
/// - `HUD` (title / score / tool pills, hint pill, pause card) reuses `ChatPalette` so the games
///   match the chat window and speech bubble.
/// - Board colors are light/dark pairs; they resolve against the view's appearance while drawing.
/// - Sprite colors (whale, rice, crabs, chopsticks, discs…) are fixed illustration colors that look
///   the same in both appearances.
enum MiniGamePalette {
    static func rgb(_ hex: Int, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    static func pair(light: Int, dark: Int) -> NSColor {
        DeskPetTheme.Palette.pair(light: light, dark: dark)
    }

    enum HUD {
        static let fill = ChatPalette.balloonPaper
        static let text = ChatPalette.balloonText
        static let border = ChatPalette.ink
        static let toolsFill = ChatPalette.paper
        static let resumeFill = ChatPalette.sky
        static let shadow = pair(light: 0x91AAD0, dark: 0x344E70)
        static let hover = pair(light: 0xDDE8FB, dark: 0x304B6B)
        /// Drop shadow under the pause / result card.
        static let cardShadow = rgb(0x98BBE4)
    }

    /// Shared sprite colors (outline and lace trim are used by every illustration).
    enum Sprite {
        static let outline = rgb(0x374E7D)
        static let lace = rgb(0xFFF8E7)
        static let ribbonLeft = rgb(0x4E77B4)
        static let ribbonRight = rgb(0x7396CD)
        static let ribbonKnot = rgb(0xCDE4FA)
        static let riceBowl = rgb(0xA8CEF0)
        static let riceFoot = rgb(0xAEC6E8)
        static let riceGrainShade = rgb(0xE7CFA9)
        static let whaleTail = rgb(0x44D8CB)
        static let whaleBody = rgb(0x4CE2CF)
        static let whaleBelly = rgb(0xF0FFF2)
        static let whaleBlush = rgb(0xE5B1BC)
        static let whaleFin = rgb(0x198B8D)
    }

    enum Shore {
        static let sand = rgb(0xA3BDE3)
        static let sandDot = rgb(0xDCE8FA)
        static let pipe = rgb(0x92BEDF)
        static let pipeHighlight = rgb(0xCDE4EF)
        static let pipeCap = rgb(0xDCEAF5)
        static let dockPost = rgb(0xB4B9D7)
        static let dockDeck = rgb(0xB6CFE8)
        static let riceBlock = rgb(0xF8D899)
        static let brick = rgb(0xD1C6E4)
        static let flagPole = rgb(0xC7D4EC)
        static let checkpointReached = rgb(0xE77753)
        static let checkpointWaiting = rgb(0xF8EBBD)
        static let goalFlag = rgb(0xE67651)
        static let landingShadow = rgb(0x405175, alpha: 0.6)
        static let crabClaw = rgb(0xCE6952)
        static let crabLeg = rgb(0xA25144)
        static let crabEyeStalk = rgb(0x874F49)
        static let crabShell = rgb(0xDC7960)
        static let crabEye = rgb(0x362F39)
    }

    enum Snake {
        static let seaRim = rgb(0xACCFE3)
        static let tileDark = rgb(0x253C58)
        static let tileLight = rgb(0x2B4460)
        static let foodBowl = rgb(0xFF994A)
    }

    /// Frame stroke shared by the tic-tac-toe and reversi boards.
    static let boardStroke = pair(light: 0x354978, dark: 0x7BA4D8)
    /// "Last move" marker on reversi and gomoku.
    static let lastMove = rgb(0xE6924A)

    enum Tic {
        static let frameFill = pair(light: 0x8C9DC5, dark: 0x24364E)
        static let frameShadow = pair(light: 0x7886AD, dark: 0x111C2B)
        static let innerRim = pair(light: 0xCFDEF6, dark: 0x3C587C)
        static let cellWin = pair(light: 0xFFE097, dark: 0x5C4B24)
        static let cellHighlight = pair(light: 0xFFEDB9, dark: 0x354D6D)
        static let cellOdd = pair(light: 0xF3ECDF, dark: 0x1E2E42)
        static let cellEven = pair(light: 0xFFF7E3, dark: 0x243850)
        static let hintStroke = pair(light: 0xBB7B42, dark: 0xF0B86C)
        static let chopstickTip = rgb(0xE5ADA4)
        static let chopstickBand = rgb(0xFFF0D1)
        static let chopstickBandShade = rgb(0xD8947A)
        static let chopstickWood = rgb(0xF2C69C)
        static let chopstickOutline = rgb(0x81564E)
        static let ringOutline = rgb(0x354978)
        static let ringWater = rgb(0x7EA5D6)
        static let ringBow = rgb(0x6B88BB)
    }

    enum Reversi {
        static let frameFill = pair(light: 0x7E96B8, dark: 0x22344A)
        static let frameShadow = pair(light: 0x354978, dark: 0x101A28)
        static let scallop = pair(light: 0xFFF7E4, dark: 0x3F5B7F)
        static let rim = pair(light: 0xB7CDEF, dark: 0x48698F)
        static let cell = pair(light: 0xA8C4D5, dark: 0x264458)
        static let cellHighlight = pair(light: 0xFFDDA0, dark: 0x564829)
        static let legalDot = [rgb(0xFFF8E9), rgb(0x50769B)]
        static let legalDotBorder = rgb(0x355675)
        static let lastMoveStroke = rgb(0x824F33)
        static let bow = rgb(0x5578A9)
        static let bowKnot = rgb(0xCCE3F5)
    }

    enum Gomoku {
        static let frameFill = pair(light: 0xD8B784, dark: 0x423325)
        static let frameStroke = pair(light: 0x354978, dark: 0x9B8266)
        static let frameShadow = pair(light: 0x354978, dark: 0x16110C)
        static let rim = pair(light: 0xEFD9B2, dark: 0x6B543D)
        static let cell = pair(light: 0xE8CDA0, dark: 0x523F2E)
        static let cellWin = pair(light: 0xFFD27A, dark: 0x7B5C26)
        static let cellHighlight = pair(light: 0xFFE5A8, dark: 0x674E34)
        static let starPoint = pair(light: 0x9B794A, dark: 0xC2A37C)
    }

    enum Flight {
        static let frameFill = pair(light: 0xEAF3FF, dark: 0x1D2C40)
        static let frameShadow = pair(light: 0x91AAD0, dark: 0x0E1622)
        static let field = pair(light: 0xF8FBFF, dark: 0x24354B)
        /// Ring and lane colours by board colour index: blue (player), mint, coral (whale), butter.
        static let cells = [pair(light: 0x8FC3F2, dark: 0x3C6E9E), pair(light: 0x9EDCC6, dark: 0x3B7A66),
                            pair(light: 0xF4A9A0, dark: 0x9A544D), pair(light: 0xF6D98C, dark: 0x8C7637)]
        static let cellsSoft = [pair(light: 0xD3E8FB, dark: 0x2D4A69), pair(light: 0xD6F1E7, dark: 0x2D5649),
                                pair(light: 0xFBDCD7, dark: 0x6A3D39), pair(light: 0xFBEFC9, dark: 0x5E5129)]
        static let goal = pair(light: 0xFFF4D6, dark: 0x5B4E2E)
        static let player = rgb(0x4F8FD8)
        static let whale = rgb(0xEC7F74)
        static let selectable = rgb(0xFFD25C)
        static let hint = rgb(0x6CD39A)
        static let dieFace = NSColor.white
        static let diePip = rgb(0x374E7D)
        static let dieHover = pair(light: 0xDDE8FB, dark: 0x304B6B)
    }

    enum Disc {
        static let shadow = rgb(0x436C6B, alpha: 0.45)
        static let black = [rgb(0x52617A), rgb(0x182436)]
        static let blackBorder = rgb(0x152030)
        static let white = [NSColor.white, rgb(0xFFF8E0), rgb(0xD8D3C2)]
        static let whiteBorder = rgb(0x748589)
    }
}
