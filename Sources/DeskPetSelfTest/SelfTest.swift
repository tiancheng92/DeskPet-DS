import AppKit
import SpriteKit
import os
@testable import DeskPetCore

private final class Fixture: URLProtocol, @unchecked Sendable {
    struct State: Sendable {
        var firstReply: String?
        var uploadCount = 0
        var status = 200
        var reply = #"{"text":"饭碗在这边。","action":"left"}"#
    }
    static let state = OSAllocatedUnfairLock(initialState: State())
    static let probeTimes = OSAllocatedUnfairLock(initialState: [TimeInterval]())
    static var firstReply: String? {
        get { state.withLock { $0.firstReply } }
        set { state.withLock { $0.firstReply = newValue } }
    }
    static var uploadCount: Int {
        get { state.withLock { $0.uploadCount } }
        set { state.withLock { $0.uploadCount = newValue } }
    }
    static var status: Int {
        get { state.withLock { $0.status } }
        set { state.withLock { $0.status = newValue } }
    }
    static var reply: String {
        get { state.withLock { $0.reply } }
        set { state.withLock { $0.reply = newValue } }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if request.httpMethod == "HEAD" {
            precondition(request.url?.absoluteString == "https://api.deepseek.com/" && request.value(forHTTPHeaderField: "Authorization") == nil)
            let count = Self.probeTimes.withLock { $0.append(ProcessInfo.processInfo.systemUptime); return $0.count }
            if count == 2 {
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            } else {
                let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocolDidFinishLoading(self)
            }
            return
        }

        if request.url?.path == "/user/balance" {
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"12.34","granted_balance":"2.00","topped_up_balance":"10.34"}]}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if request.url?.path == "/files" {
            let count = Self.state.withLock { $0.uploadCount += 1; return $0.uploadCount }
            let status = count == 2 ? 503 : 200
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("{\"id\":\"file-\(count)\"}".utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let snapshot = Self.state.withLock { s -> (Int, String) in
            let text = s.firstReply ?? s.reply
            s.firstReply = nil
            return (s.status, text)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: snapshot.0, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body = ["choices": [["message": ["role": "assistant", "content": snapshot.1]]]]
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: body))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension DeskPet {
    private func testPetInteractions(desktop: CGRect, pip: CGRect) {
        let body = CGRect(x:0,y:0,width:20,height:30)
        let window = CGRect(x:40,y:0,width:80,height:80)
        precondition(WindowEdge.crossed(by:body,moving:CGPoint(x:100,y:0),window:window) == .left)
        precondition(WindowEdge.crossed(by:body.offsetBy(dx:150,dy:0),moving:CGPoint(x:-100,y:0),window:window) == .right)
        precondition(WindowEdge.crossed(by:body.offsetBy(dx:50,dy:110),moving:CGPoint(x:0,y:-100),window:window) == .top)
        precondition(WindowEdge.crossed(by:body.offsetBy(dx:0,dy:110),moving:CGPoint(x:100,y:0),window:window) == nil)

        let screen = NSScreen.screens.first!.frame
        let row: [String:Any] = [kCGWindowOwnerPID as String:pid_t(123),kCGWindowLayer as String:0,
                                 kCGWindowBounds as String:CGRect(origin:.zero,size:screen.size).dictionaryRepresentation]
        precondition(fullScreenDisplay(rows:[row],pid:123,screens:[screen]) == screen)
        precondition(fullScreenDisplay(rows:[row],pid:321,screens:[screen]) == nil)
        var smaller = row
        smaller[kCGWindowBounds as String] = CGRect(x:0,y:24,width:screen.width,height:screen.height-24).dictionaryRepresentation
        precondition(fullScreenDisplay(rows:[smaller],pid:123,screens:[screen]) == nil)
        precondition(fullScreenDisplay(rows:[smaller,row],pid:123,screens:[screen]) == screen)
        let original = pet.panel.frame.origin
        let clock = ProcessInfo.processInfo.systemUptime
        pet.setFullScreen(screen)
        pet.drawCorner(at:clock+2,pointer:CGPoint(x:screen.midX,y:screen.midY))
        let whole = pet.characterFrame, visible = whole.intersection(pet.panel.frame)
        precondition(pet.peeking && abs(pet.panel.frame.minY-screen.minY)<1 && abs(pet.panel.frame.maxX-screen.maxX)<1)
        precondition(visible.width < whole.width*0.5 && abs(visible.maxX-screen.maxX) < 1 && pet.sprite.zRotation == 0 && pet.sprite.xScale > 0)
        let tip = CGPoint(x:screen.maxX-8,y:pet.panel.frame.minY+pet.panel.frame.height*0.50)
        let tuckedX = pet.sprite.position.x, tuckedY = pet.sprite.position.y
        let away = CGPoint(x:screen.midX,y:screen.midY)
        pet.drawCorner(at:clock+2.08,pointer:tip)
        let emerging = pet.sprite.position.x
        pet.drawCorner(at:clock+3.6,pointer:tip)
        let openX = pet.sprite.position.x
        precondition(openX < emerging && emerging < tuckedX && pet.sprite.position.y == tuckedY)
        precondition(abs(pet.characterFrame.maxX-screen.maxX) < 1 && pet.characterFrame.width > visible.width)
        pet.drawCorner(at:clock+3.90,pointer:away)
        pet.drawCorner(at:clock+3.96,pointer:away)
        precondition(pet.sprite.position.x > openX && pet.sprite.position.x < tuckedX)
        pet.drawCorner(at:clock+5.5,pointer:away)
        precondition(abs(pet.sprite.position.x-tuckedX)<1)
        pet.drawCorner(at:clock+5.6,pointer:tip)
        pet.drawCorner(at:clock+7,pointer:tip)
        pet.view.doubleClicked?()
        precondition(chat.isVisible && pet.peeking)
        pet.drawCorner(at:clock+9,pointer:away)
        precondition(abs(pet.sprite.position.x-openX)<1 && pet.sprite.position.y == tuckedY)
        chat.orderOut(nil)
        pet.drawCorner(at:clock+9.05,pointer:tip)
        pet.drawCorner(at:clock+11,pointer:tip)
        precondition(abs(pet.sprite.position.x-tuckedX)<1 && !pet.stroke(now:clock+11))
        pet.setFullScreen(nil,at:clock+11.5)
        let head = pet.characterFrame
        pet.setFullScreen(screen,at:clock+11.5)
        pet.drawCorner(at:clock+11.5,pointer:away)
        precondition(abs(head.minX-pet.characterFrame.minX) < 1 && abs(head.midY-pet.characterFrame.midY) < 1)
        pet.drawCorner(at:clock+12,pointer:away)
        pet.setFullScreen(nil,at:clock+12)
        pet.drawCorner(at:clock+12.42,pointer:.zero)
        precondition(pet.peeking && pet.sprite.position.x < tuckedX && pet.sprite.position.x > openX-35)
        let interruptedX = pet.characterFrame.midX
        pet.setFullScreen(screen,at:clock+12.42)
        pet.drawCorner(at:clock+12.42,pointer:away)
        precondition(abs(pet.characterFrame.midX-interruptedX) < pet.panel.frame.width*0.05)
        pet.setFullScreen(nil,at:clock+13)
        pet.drawCorner(at:clock+15,pointer:.zero)
        precondition(!pet.peeking && abs(pet.panel.frame.minX-original.x)<1 && abs(pet.panel.frame.minY-desktop.minY)<1 && pet.panel.level == .floating)

        let restoreSurface = pet.refreshThrowSurface
        pet.refreshThrowSurface = { [self] in pet.follow(pip,on:desktop,windowLevel:8,automatic:false) }
        let size = pet.panel.frame.size
        let launch = CGPoint(x:pip.minX-size.width/2-150,y:pip.midY-size.height/2)
        pet.panel.setFrameOrigin(launch)
        pet.view.grabbed?(clock)
        for i in 1...8 {
            let t = clock+Double(i)/120
            pet.view.dragged?(CGPoint(x:launch.x+CGFloat(i)*12,y:launch.y),t)
            pet.tick(at:t)
        }
        pet.view.released?(clock+0.07)
        for i in 9...100 { pet.tick(at:clock+Double(i)/120); if pet.perch != nil { break } }
        precondition(pet.perch != nil && pet.panel.level.rawValue == 9, "甩向小窗后应挂到窗沿")
        pet.tick(at:clock+2)
        pet.tick(at:clock+30)
        let scene = pet.view.scene!
        let sceneNodes = scene.children.count
        let beforeStroke = pet.effects.liveEffects.count
        let slide = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,wheel1:0,wheel2:8,wheel3:0)!
        slide.setIntegerValueField(.scrollWheelEventScrollPhase,value:Int64(CGScrollPhase.changed.rawValue))
        slide.setIntegerValueField(.scrollWheelEventMomentumPhase,value:Int64(CGMomentumScrollPhase.continuous.rawValue))
        pet.panel.ignoresMouseEvents = false
        pet.view.scrollWheel(with:NSEvent(cgEvent:slide)!)
        precondition(pet.effects.liveEffects.count == beforeStroke)
        slide.setIntegerValueField(.scrollWheelEventMomentumPhase,value:0)
        pet.view.scrollWheel(with:NSEvent(cgEvent:slide)!)
        pet.view.scrollWheel(with:NSEvent(cgEvent:slide)!)
        precondition(pet.effects.liveEffects.count == beforeStroke+1 && pet.effects.isAnimating && pet.perchedPose)
        // Hearts are Core Animation layers above the character, not SpriteKit nodes.
        precondition(scene.children.count == sceneNodes && pet.panel.contentView?.subviews.last === pet.effects)
        precondition(pet.effects.hitTest(NSPoint(x:pet.effects.bounds.midX,y:pet.effects.bounds.midY)) == nil)
        let heart = pet.effects.liveEffects.last
        let heartShape = heart?.sublayers?.first as? CAShapeLayer
        precondition(heart?.superlayer === pet.effects.layer && heart?.animation(forKey:"effect") != nil && heartShape?.animation(forKey:"effect") != nil)
        precondition(heartShape?.fillColor.flatMap { NSColor(cgColor:$0)?.usingColorSpace(.sRGB)?.blueComponent } ?? 0 > 0.8)
        precondition(pet.stroke(now:clock+30))
        precondition(!pet.stroke(now:clock+30.1) && pet.perchedPose)
        pet.follow(nil,on:.zero)
        pet.tick(at:clock+60)
        pet.tick(at:clock+90)
        pet.tick(at:clock+120)
        pet.refreshThrowSurface = restoreSurface
        pet.panel.setFrameOrigin(original)
        pet.play(.idle)
        print("通过：甩抛左右抓边、越顶落座与错过窗口，趴窗抚摸，全屏右下角露头及退出复位。")
    }

    func selfTest() {
        let creditsItem = menu.indexOfItem(withTitle:"素材署名")
        menu.performActionForItem(at:creditsItem)
        let reader = creditsPanel!
        precondition(reader.isVisible && reader.title == "素材署名")
        menu.performActionForItem(at:creditsItem)
        precondition(creditsPanel === reader)
        reader.close()
        try! testRestoredChat()
        precondition(menu.items.first?.action == #selector(showChat))
        precondition(chat.input.font == NSFont.systemFont(ofSize:NSFont.systemFontSize) && menu.font == NSMenu().font)
        precondition(NSFont.speechBubbleText.fontName == "SSRuanTangTi" && NSFont.speechBubbleText.pointSize == 16)
        try! checkMovieCatalog()
        testMetalFrameNeverKeepsStaleTransform()
        testEffectLayerLifecycle()
        try! testSystemRest()
        try! testAttendance()
        for facingRight in [false, true] {
            var counts: [Activity: Int] = [:]
            for roll: UInt32 in 0..<50_400 {
                counts[Activity.cube.nextDaily(facingRight: facingRight, roll: roll), default: 0] += 1
            }
            precondition(counts[.idle] == nil && counts[.turn] == 2800 && counts.filter { $0.key.travels }.values.reduce(0,+) == 2800)
            precondition(counts[.cube] == nil && counts.keys.allSatisfy { !$0.isEvent })
            precondition((counts[.caption] == nil) == facingRight)
            precondition(counts[.violin] != nil && counts[.rice] != nil && counts[.leaves] != nil)
        }
        precondition(statusItem.button?.image?.isTemplate == true, "菜单栏缺少 DeepSeek 模板图标")
        let primary = PetDisplay.connected[0]
        precondition(pet.area == primary.usable && abs(primary.usable.maxX-pet.panel.frame.maxX-12) < 1)
        precondition(abs(pet.panel.frame.minY-primary.usable.minY-12) < 1)
        precondition(pet.panel.isVisible && pet.area.contains(pet.characterFrame))
        let breathingFrames = pet.idleClip.sampleCount
        for seconds in 30...60 {
            let rest = IdleRest(after:.violin,clipFrames:breathingFrames,clipFPS:pet.idleClip.clipFPS,seconds:seconds)
            // Native frame rate: one idle sample per tick at the clip's own rate, ending on the loop seam.
            let fps = Double(pet.idleClip.clipFPS)
            let ticks = Int((rest.duration * fps).rounded())
            precondition(ticks % breathingFrames == 0 && abs(rest.duration - Double(seconds)) <= Double(breathingFrames) / fps / 2 + 1e-9)
            var previous = -1
            for tick in 0..<ticks {
                let frame = rest.frame(at:(Double(tick)+0.5)/fps)!
                precondition(frame == (previous+1) % breathingFrames)
                previous = frame
            }
            precondition(previous == breathingFrames-1 && rest.frame(at:rest.duration) == nil)
        }
        pet.play(.violin)
        let duration = Double(pet.currentClip.sampleCount) / Double(pet.currentClip.clipFPS)
        pet.tick(at:ProcessInfo.processInfo.systemUptime+duration-0.03)
        precondition(pet.activity == .violin && pet.lastFrame == Clip.count-1)
        pet.tick(at:ProcessInfo.processInfo.systemUptime+11)
        let restStart = ProcessInfo.processInfo.systemUptime
        for second in [1, 15, 29] {
            pet.tick(at:restStart+Double(second))
            precondition(pet.activity == .idle)
        }
        pet.tick(at:restStart+60.6) // longest rest: 6 whole 601-frame loops = 60.1 s
        // An unreachable walk can immediately start a fresh idle clip at frame zero.
        precondition(pet.activity != .idle || pet.lastFrame == 0)
        pet.play(.idle)
        pet.perform(["idle","rice"])
        pet.tick(at:ProcessInfo.processInfo.systemUptime+11)
        precondition(pet.activity == .rice)
        pet.play(.idle)
        print("通过：自主动作后连续呼吸待机 30–60 秒，主动指令与队列动作即时衔接。")
        let desktop = NSScreen.screens.first!.visibleFrame
        let pip = CGRect(x:desktop.midX-150,y:desktop.midY-100,width:300,height:180)
        let oldHome = pet.panel.frame.origin
        bubbleButton.show("短句",in:bubble,near:pet.panel.frame,desktop:desktop)
        let shortHeight = bubble.frame.height
        bubbleButton.show(String(repeating:"一段比较长的视频总结，",count:14),in:bubble,near:pet.panel.frame,desktop:desktop)
        precondition(bubble.frame.height > shortHeight && desktop.contains(bubble.frame))
        let narrowDesktop = CGRect(x:-320,y:80,width:320,height:240)
        for corner in [CGPoint(x:-320,y:80),CGPoint(x:-32,y:288)] {
            bubbleButton.show("桌宠提醒：" + String(repeating:"一段比较长的视频总结，",count:10),in:bubble,
                              near:CGRect(origin:corner,size:CGSize(width:32,height:32)),desktop:narrowDesktop)
            precondition(narrowDesktop.contains(bubble.frame) && bubble.frame.height > shortHeight)
        }
        let row: [String:Any] = [kCGWindowOwnerPID as String:Int32(42), kCGWindowName as String:"画中画",
            kCGWindowLayer as String:3, kCGWindowNumber as String:UInt32(5),
            kCGWindowBounds as String:pip.dictionaryRepresentation]
        precondition(ChromeWatch.frame(in:[row],pids:[7],desktopTop:desktop.maxY) == nil)
        precondition(ChromeWatch.frame(in:[row],pids:[42],desktopTop:desktop.maxY)?.id == 5)
        pet.follow(pip,on:desktop,windowLevel:27)
        precondition(pet.activity == .walk && pet.panel.level.rawValue == 28)
        let approachTime = ProcessInfo.processInfo.systemUptime
        pet.tick(at:approachTime+0.2)
        precondition(abs(pet.panel.frame.minY-oldHome.y)<1)
        pet.tick(at:approachTime+300)
        precondition(pet.activity == .idle && pet.perch != nil && pet.currentClip.texture(sample:pet.currentClip.sample(forPose:48)) === pet.sprite.texture)
        pet.follow(pip.offsetBy(dx:35,dy:0),on:desktop)
        precondition(hypot(pet.panel.frame.minX-pet.perch!.x,pet.panel.frame.minY-pet.perch!.y) < 2)
        let ledge = pet.panel.frame.origin
        showChat()
        pet.follow(nil,on:desktop)
        precondition(pet.panel.level == .floating && pet.perch == nil && pet.activity == .wake && pet.panel.frame.origin == ledge)
        pet.tick(at:ProcessInfo.processInfo.systemUptime+3)
        precondition(pet.activity == .idle && pet.panel.frame.origin == ledge)
        chat.orderOut(nil)
        pet.tick()
        precondition(pet.activity == .walk && pet.panel.frame.origin == ledge)
        let leaving = ProcessInfo.processInfo.systemUptime
        pet.tick(at:leaving+0.25)
        let descent = pet.panel.frame.origin
        precondition(descent != oldHome && descent.y < ledge.y && descent.y > oldHome.y)
        pet.follow(nil,on:desktop)
        pet.tick(at:leaving+300)
        precondition(pet.panel.frame.origin == oldHome && pet.activity == .idle)
        pet.follow(pip,on:desktop)
        let secondClimb = ProcessInfo.processInfo.systemUptime
        for i in 1...2000 {
            pet.tick(at:secondClimb+Double(i)/24)
            if pet.panel.frame.minY > oldHome.y+2 { break }
        }
        let midway = pet.panel.frame.origin
        precondition(midway.y > oldHome.y && pet.activity == .walk)
        pet.follow(nil,on:desktop)
        precondition(pet.perch == nil && pet.panel.frame.origin == midway && midway != oldHome)
        pet.tick(at:ProcessInfo.processInfo.systemUptime+300)
        precondition(pet.panel.frame.origin == oldHome)
        for right in [false,true] {
            let end = CGPoint(x:right ? 360 : -360,y:250)
            let climb = WindowTravel(from:.zero,to:end,size:pet.panel.frame.size,climbing:true,facesRight:right,edgeX:end.x + (right ? -60 : 60),edgeBaseY:75)
            var previous = CGPoint.zero
            var pulled = false
            for step in 0...1000 {
                let sample = climb.sample(Double(step)/60)
                precondition(hypot(sample.point.x-previous.x,sample.point.y-previous.y) < 12)
                precondition(sample.right == right && (0..<Clip.count).contains(Int(sample.pose)))
                if sample.point.y > 75 && sample.point.y < end.y-20 && abs(sample.tilt) > 1 {
                    precondition(abs(sample.point.x-climb.edgeX) < 0.01 && (sample.tilt > 0) == right)
                    precondition(WalkPlayback.stridePoses.contains(Int(sample.pose)))
                    pulled = true
                }
                previous = sample.point
            }
            precondition(pulled && previous == end)
        }
        let stroke = WindowTravel(from:.zero,to:CGPoint(x:30,y:40),size:CGSize(width:192,height:112),
                                  climbing:true,facesRight:true,edgeX:0,edgeBaseY:0)
        precondition(stroke.sample(0.115).point == CGPoint(x:0,y:20))
        precondition(stroke.sample(0.23).point.y == 40 && stroke.sample(0.23).point.x > 0)
        let smooth = WindowTravel(from:.zero,to:CGPoint(x:30,y:200),size:CGSize(width:192,height:112),
                                  climbing:true,facesRight:true,edgeX:0,edgeBaseY:0)
        for i in 1..<4 {
            let beat = Double(i)*0.23
            precondition(smooth.sample(beat+1.0/60).point.y-smooth.sample(beat).point.y > 2)
        }
        precondition(stroke.sample(0.69).done)
        print("通过：双向贴边上游、单次蹬腿 0.23 秒、趴窗跟随、爬窗中断和连续回位。")
        let size = pet.panel.frame.size
        testPetInteractions(desktop:desktop,pip:pip)
        let settings = try! getLibrary()
        for area in [desktop, desktop.offsetBy(dx:-desktop.width,dy:-desktop.height)] {
            for roll in 0..<10 {
                let y = dailyWalkY(in:area,height:size.height,roll:roll,unit:1)
                if roll < 9 { precondition(y+size.height/2 <= area.minY+area.height/3+0.01) }
                else { precondition(abs(y+size.height-area.maxY)<0.01) }
            }
        }
        let idleFrame = pet.idleClip.texture(sample:0)!.cgImage()
        let idleDensityX = CGFloat(idleFrame.width) / pet.displayedCanvasRect.width
        let idleDensityY = CGFloat(idleFrame.height) / pet.displayedCanvasRect.height
        let nativeDensityX = 640 / pet.idleClip.frameInCanvas.width
        let nativeDensityY = 360 / pet.idleClip.frameInCanvas.height
        precondition(idleFrame.width < 640 && idleFrame.height < 360)
        precondition(abs(idleDensityX - nativeDensityX) < 0.01 && abs(idleDensityY - nativeDensityY) < 0.01)
        testDisplays()
        for percent in [50,150,200,100] {
            try! settings.setSize(percent)
            let expectedScale = min(0.72*CGFloat(percent)/100,pet.area.width/Clip.canvas.width,pet.area.height/Clip.canvas.height)
            precondition(abs(pet.panel.frame.width - expectedScale*Clip.canvas.width) < 1)
            precondition(abs(pet.panel.frame.height - expectedScale*Clip.canvas.height) < 1)
            precondition(pet.area.contains(pet.characterFrame))
            let current = pet.panel.frame.size
            let rect = pet.displayedCanvasRect
            let expected = CGRect(x:rect.minX*current.width/Clip.canvas.width, y:rect.minY*current.height/Clip.canvas.height,
                                  width:rect.width*current.width/Clip.canvas.width, height:rect.height*current.height/Clip.canvas.height)
            precondition(abs(pet.sprite.frame.midX-expected.midX)<1 && abs(pet.sprite.frame.midY-expected.midY)<1)
            precondition(abs(pet.sprite.frame.width-expected.width)<1 && abs(pet.sprite.frame.height-expected.height)<1)
            precondition(pet.currentClip.contains(CGPoint(x:current.width/2,y:current.height/2),in:current,frame:0,flipped:true))
            precondition(!pet.currentClip.contains(.zero,in:current,frame:0,flipped:false))
        }
        print("通过：设置即时调整整体尺寸，活动边界和透明命中随尺寸更新。")
        for activity in Activity.allCases where !activity.isSleeping && activity != .wake && activity.file != activity.title {
            pet.play(activity)
            let clip = pet.currentClip
            precondition(pet.activity == activity)
            precondition(pet.panel.frame.size == size)
            // Compare the central body in the neutral opening pose, excluding peripheral effects.
            let bodyRows = (0..<Clip.maskHeight).filter { row in
                (Clip.maskWidth/2-6...Clip.maskWidth/2+6).contains { col in
                    clip.contains(CGPoint(x:CGFloat(col)+0.5,y:CGFloat(Clip.maskHeight-row)-0.5),in:CGSize(width:Clip.maskWidth,height:Clip.maskHeight),frame:0,flipped:false)
                }
            }
            precondition((32...35).contains(bodyRows.count) && (45...46).contains(bodyRows.last ?? -1),
                         "动作首帧的身高或脚底基线偏离：\(activity.title)")

            for frame in [0, 30, 80, 119] {
                precondition(!clip.contains(.zero, in: size, frame: frame, flipped: false))
                if [.idle,.walk,.rice,.nap,.wave,.cube,.snack,.stretch,.tidy,.violin,.mirror,.cat,.tail,.magic,.car,.think].contains(activity) {
                    precondition(clip.contains(CGPoint(x:size.width/2, y:size.height/2), in:size, frame:frame, flipped:false))
                } else {
                    let centerRow = (0..<Clip.maskWidth).map { CGPoint(x:(CGFloat($0)+0.5)*size.width/CGFloat(Clip.maskWidth),y:size.height/2) }
                    precondition(centerRow.contains { clip.contains($0, in:size, frame:frame, flipped:false) })
                }
            }
        }
        let bounds = CGRect(x:0,y:0,width:360,height:200)
        var motion = PointerMotion()
        motion.grab(at:CGPoint(x:80,y:80), now:1)
        motion.drag(to:CGPoint(x:90,y:90), now:1.02)
        motion.drag(to:CGPoint(x:150,y:110), now:1.07)
        _ = motion.step(now:1.08, bounds:[bounds])
        precondition(motion.position.x > 80 && motion.position.x < 150)
        motion.release(now:1.08, width:140)
        precondition(motion.flying && motion.velocity.dx > 0)
        let launch = motion
        var at120Hz = launch
        var at60Hz = launch
        for frame in 1...60 {
            _ = at60Hz.step(now:1.08+Double(frame)/60,bounds:[bounds])
            for half in (2*frame-1)...(2*frame) {
                _ = at120Hz.step(now:1.08+Double(half)/120,bounds:[bounds])
            }
            precondition(hypot(at60Hz.position.x-at120Hz.position.x,at60Hz.position.y-at120Hz.position.y) < 0.1)
        }
        var reversed = false
        for step in 1...1000 {
            _ = motion.step(now:1.08+Double(step)/60, bounds:[bounds])
            precondition(motion.position.x >= 0 && motion.position.x <= bounds.maxX && motion.position.y >= 0)
            if motion.velocity.dx < 0 { reversed = true }
        }
        precondition(reversed && !motion.flying && motion.position.y == bounds.minY)
        motion.grab(at:CGPoint(x:80,y:80), now:30)
        motion.grab(at:CGPoint(x:80,y:80), now:30.15)
        motion.drag(to:CGPoint(x:140,y:80), now:30.18)
        _ = motion.step(now:30.2, bounds:[bounds])
        motion.release(now:31, width:140)
        precondition(motion.flying && motion.velocity.dx < 0)
        motion.grab(at:motion.position, now:32)
        motion.drag(to:CGPoint(x:90,y:90), now:32.05)
        motion.release(now:33, width:140)
        precondition(!motion.active)
        print("通过：弹簧跟手、轻放、甩抛、边界反弹、停稳、二次按住反向弹射。")
        let pointerStart = pet.panel.frame.origin
        pet.view.grabbed?(1)
        pet.view.dragged?(pointerStart,1.01)
        precondition([0,48,60,90,120,144].map(pet.preferredMotionFPS) == [60,48,60,90,120,120])
        pet.view.dragged?(CGPoint(x:pointerStart.x-100,y:pointerStart.y),1.06)
        pet.view.released?(1.06)
        precondition(pet.preferredMotionFPS(screenMaximum:144) == 120)
        for frame in 1...3600 { pet.tick(at: ProcessInfo.processInfo.systemUptime + Double(frame) / 120) }
        precondition(pet.preferredMotionFPS(screenMaximum: 144) == pet.idleClip.clipFPS)
        pet.panel.setFrameOrigin(pointerStart)
        pet.play(.idle)
        let longRun = WalkPlayback(distance:2000,spriteWidth:Clip.canvas.width)
        for tick in 27..<127 {
            let pose = longRun.sample(at:Double(tick)).frame
            precondition(pose == 27+(tick-27)%10, "跑步循环混入了转身或摔倒前的表情")
        }
        for (direction, distance) in [("left", CGFloat(24)), ("right", min(360, pet.area.width-size.width))] {
            let endX = direction == "left" ? pet.area.minX : pet.area.maxX-size.width
            let sign: CGFloat = direction == "left" ? -1 : 1
            pet.panel.setFrameOrigin(CGPoint(x: endX-sign*distance, y: pet.area.minY))
            let start = pet.panel.frame.origin
            pet.play(.walk, direction: direction)
            let clock = ProcessInfo.processInfo.systemUptime
            var previous = start
            var landed = false
            var arrived = false
            var positions = 0
            for update in 0..<(20 * Pet.motionFPS) {
                pet.tick(at:clock + Double(update)/Double(Pet.motionFPS))
                let current = pet.panel.frame.origin
                let frame = pet.lastFrame
                guard frame >= 0 && pet.activity == .walk else { break }
                let delta = (current.x-previous.x)*sign
                precondition(current.y == start.y && (pet.sprite.xScale < 0) == (direction == "right"))
                if (20...52).contains(frame) {
                    precondition(delta >= 0 && delta <= WalkPlayback.speed(for:size.width)/Double(Pet.motionFPS) + 1)
                    if delta > 0 { positions += 1 }
                } else if frame >= 53 {
                    if landed { precondition(current == previous) }
                    arrived = abs(current.x-endX) < 1.1
                    landed = true
                } else { precondition(current == previous) }
                previous = current
                if frame == 119 { break }
            }
            // A fixed distance takes fewer ticks at a faster walk; require at least ~7 incremental steps at 18 poses/s scale.
            let minimumSteps = Int(10 * 18 / WalkPlayback.posesPerSecond)
            precondition(landed, "走路未进入落地姿势")
            precondition(arrived && abs(previous.x-endX) < 1.1, "走路未到达终点：\(previous.x) vs \(endX)")
            precondition(positions > minimumSteps, "走路位移步数过少：\(positions)")
        }
        pet.perform(["left","rice"])
        pet.tick(at:ProcessInfo.processInfo.systemUptime+300)
        precondition(pet.activity == .rice)
        pet.panel.setFrameOrigin(CGPoint(x:pet.area.midX, y:pet.area.minY))
        pet.play(.idle)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [Fixture.self]
        requestSession = URLSession(configuration: cfg)
        pet.view.clicked?()
        precondition(!chat.isVisible && Activity.clicks.contains(pet.reaction!))
        pet.view.grabbed?(ProcessInfo.processInfo.systemUptime)
        pet.view.dragged?(pet.panel.frame.origin, ProcessInfo.processInfo.systemUptime)
        precondition(pet.reaction == .lift)
        pet.view.released?(ProcessInfo.processInfo.systemUptime)
        precondition(pet.reaction == nil && !chat.isVisible)
        pet.play(.walk, direction:"left")
        pet.tick(at:ProcessInfo.processInfo.systemUptime+2)
        let pinned = pet.panel.frame.origin
        showChat()
        precondition(pet.activity == .idle && pet.panel.frame.origin == pinned)
        pet.play(.walk, direction:"right")
        precondition(pet.activity == .idle)
        pet.view.grabbed?(ProcessInfo.processInfo.systemUptime)
        pet.view.dragged?(pet.area.origin, ProcessInfo.processInfo.systemUptime)
        pet.tick(at:ProcessInfo.processInfo.systemUptime+0.05)
        pet.view.released?(ProcessInfo.processInfo.systemUptime)
        precondition(pet.reaction != .lift && pet.panel.frame.origin == pinned)
        pet.perform(["left","rice","right"])
        precondition(pet.activity == .rice && pet.panel.frame.origin == pinned)
        precondition(chat.isVisible && !chat.styleMask.contains(.titled))
        let firstDeadline = chat.lastInputAt + 120
        chat.input.insertText("未发的草稿", replacementRange:NSRange(location:0,length:0))
        let nextDeadline = chat.lastInputAt + 120
        precondition(nextDeadline > firstDeadline)
        chat.input.setSelectedRange(NSRange(location:2,length:0))
        chat.hideIfIdle(at:firstDeadline)
        chat.hideIfIdle(at:nextDeadline-0.01)
        precondition(chat.isVisible)
        chat.hideIfIdle(at:nextDeadline)
        precondition(!chat.isVisible && !pet.positionLocked() && task == nil)
        showChat()
        precondition(chat.isVisible && chat.draft == "未发的草稿" && chat.input.selectedRange().location == 2)
        chat.hideIfIdle(at:nextDeadline)
        precondition(chat.isVisible)
        print("通过：编辑重置 120 秒计时，超时自动收起，重开后保留草稿和光标并重新计时。")
        chat.draft = "还没发出去"
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                      timestamp: 0, windowNumber: chat.windowNumber, context: nil,
                                      characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53)!
        chat.sendEvent(escape)
        precondition(!chat.isVisible && pet.panel.isVisible)
        pet.play(.walk, direction:"right")
        pet.tick(at:ProcessInfo.processInfo.systemUptime+2.2)
        precondition(pet.activity == .walk && pet.panel.frame.minX > pinned.x)
        func mouse(_ type: NSEvent.EventType, clicks: Int, x: CGFloat = 30) -> NSEvent {
            NSEvent.mouseEvent(with:type, location:CGPoint(x:x,y:30), modifierFlags:[],
                               timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:pet.panel.windowNumber,
                               context:nil,eventNumber:0,clickCount:clicks,pressure:1)!
        }
        pet.view.mouseDown(with:mouse(.leftMouseDown,clicks:1))
        pet.view.mouseUp(with:mouse(.leftMouseUp,clicks:1))
        precondition(!chat.isVisible)
        let clickTime = ProcessInfo.processInfo.systemUptime
        pet.tick(at:clickTime+0.09)
        let squashedHeight = pet.displayedCanvasRect.height * pet.panel.frame.height / Clip.canvas.height
        precondition(pet.sprite.yScale < 0.99 && abs(pet.sprite.frame.height-squashedHeight*pet.sprite.yScale)<1)
        pet.tick(at:clickTime+0.3)
        let reactionHeight = pet.displayedCanvasRect.height * pet.panel.frame.height / Clip.canvas.height
        precondition(abs(pet.sprite.frame.height-reactionHeight)<1)
        pet.view.mouseDown(with:mouse(.leftMouseDown,clicks:2))
        pet.view.mouseDragged(with:mouse(.leftMouseDragged,clicks:2,x:60))
        pet.view.mouseUp(with:mouse(.leftMouseUp,clicks:2,x:60))
        precondition(!chat.isVisible)
        pet.view.mouseDown(with:mouse(.leftMouseDown,clicks:2))
        pet.view.mouseUp(with:mouse(.leftMouseUp,clicks:2))
        precondition(chat.isVisible && chat.firstResponder === chat.input)
        pet.tick(at:ProcessInfo.processInfo.systemUptime+0.3)
        let idleHeight = pet.displayedCanvasRect.height * pet.panel.frame.height / Clip.canvas.height
        precondition(abs(pet.sprite.frame.height-idleHeight)<1)
        pet.view.mouseDown(with:mouse(.leftMouseDown,clicks:2))
        pet.view.mouseUp(with:mouse(.leftMouseUp,clicks:2))
        precondition(!chat.isVisible && !pet.positionLocked())
        pet.view.mouseDown(with:mouse(.leftMouseDown,clicks:2))
        pet.view.mouseUp(with:mouse(.leftMouseUp,clicks:2))
        precondition(chat.isVisible && chat.draft == "还没发出去" && chat.firstResponder === chat.input)
        print("通过：双击桌宠打开、收起和重开聊天框，保留草稿和输入焦点。")
        let chatOrigin = pet.panel.frame.origin
        precondition(chat.draft == "还没发出去")
        func pressReturn(_ flags: NSEvent.ModifierFlags) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                         timestamp: 0, windowNumber: chat.windowNumber, context: nil,
                                         characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            chat.input.keyDown(with: event)
        }
        chat.draft = "去左边"
        chat.input.setSelectedRange(NSRange(location: 3, length: 0))
        pressReturn(.shift)
        precondition(chat.draft == "去左边\n" && task == nil)
        chat.input.insertText("再打招呼", replacementRange: chat.input.selectedRange())
        pressReturn([])
        precondition(task != nil && chat.draft.isEmpty)
        precondition(pet.activity == .think)
        afterRequest {
            precondition(self.history.count == 2 && self.pet.activity == .idle && self.pet.panel.frame.origin == chatOrigin)
            print("通过：聊天打开即停步，聊天期间拖拽和行走指令无位移，原地动作可用，Esc 关闭后恢复行走。")
            // The scripted retry checks own the draft after the keyboard interaction tests.
            self.chat.makeFirstResponder(nil)
            Fixture.status = 401
            self.chat.draft = "吃饭"
            self.chat.sendInput()
            self.afterRequest {
                precondition(self.chat.draft == "吃饭" && self.chat.send.isEnabled, "失败后草稿或发送状态异常")
                precondition(self.chat.errorText.stringValue.contains("拒绝了密钥"))
                self.chat.draft = "下一条还没写完"
                Fixture.status = 200
                self.chat.retryMessage()
                self.afterRequest {
                    precondition(self.history.count == 4 && self.chat.draft == "下一条还没写完")
                    precondition(self.failedInput == nil && self.chat.errorText.stringValue.isEmpty)
                    self.chat.orderOut(nil)
                    self.nextGreeting = .distantPast
                    self.tick()
                    self.afterRequest {
                        precondition(self.bubble.isVisible && !self.chat.isVisible && self.ignored == 1)
                        self.togglePause()
                        precondition(!self.bubble.isVisible && self.paused)
                        self.nextGreeting = .distantPast
                        self.tick()
                        precondition(self.task == nil)
                        print("通过：桌宠动作、聊天发送、失败重试、草稿保留、主动搭话和暂停。")
                        self.sleepTest()
                    }
                }
            }
        }
    }
    private func sleepTest() {
        if paused { togglePause() }
        showChat()
        Fixture.reply = #"{"text":"晚安。","actions":["rice","sleep"]}"#
        chat.draft = "吃完饭就去睡觉吧"
        chat.sendInput()
        afterRequest {
            precondition(self.pet.activity == .rice)
            self.pet.tick(at:ProcessInfo.processInfo.systemUptime+11)
            precondition(self.pet.activity == .doze && self.sleepItem.title == "叫醒大肥鱼")
            self.chat.orderOut(nil)
            self.pet.tick(at:ProcessInfo.processInfo.systemUptime+11)
            precondition(self.pet.activity == .sleep)
            let saved = try! self.store!.setting("pet.sleeping")
            precondition(saved == Data([1]))
            let origin = self.pet.panel.frame.origin
            self.pet.tick(at:ProcessInfo.processInfo.systemUptime+300)
            self.nextGreeting = .distantPast
            self.tick()
            precondition(self.task == nil && !self.bubble.isVisible && self.pet.activity == .sleep)
            self.pet.view.grabbed?(ProcessInfo.processInfo.systemUptime)
            self.pet.view.dragged?(self.pet.area.origin,ProcessInfo.processInfo.systemUptime)
            self.pet.view.released?(ProcessInfo.processInfo.systemUptime)
            precondition(self.pet.panel.frame.origin == origin && self.pet.reaction == nil && self.pet.activity == .sleep)
            self.showChat()
            Fixture.reply = #"{"text":"起床啦！","actions":["wake","stretch"]}"#
            self.chat.draft = "大肥鱼，起床啦"
            self.chat.sendInput()
            precondition(self.pet.activity == .sleep)
            self.afterRequest {
                precondition(self.pet.activity == .wake && self.sleepItem.title == "让她睡觉")
                self.pet.tick(at:ProcessInfo.processInfo.systemUptime+11)
                precondition(self.pet.activity == .stretch)
                self.toggleSleep()
                self.pet.view.clicked?()
                precondition(self.pet.activity == .wake)
                let saved = try! self.store!.setting("pet.sleeping")
                precondition(saved == Data([0]))
                self.pet.tick(at:ProcessInfo.processInfo.systemUptime+11)
                precondition(self.pet.activity == .idle)
                print("通过：饭后入睡、睡姿持续五分钟、睡眠免打扰、状态保存、聊天和轻点叫醒。")
                self.chat.orderOut(nil)
                self.pet.caught?()
                precondition(self.task != nil)
                self.afterRequest {
                    precondition(self.bubble.isVisible && self.ignored == 1 && self.pet.activity == .idle)
                    let remaining = self.bubbleDeadline.timeIntervalSinceNow
                    precondition(remaining > 58 && remaining <= 60 && self.pet.positionLocked())
                    let pinned = self.pet.panel.frame.origin
                    self.pet.play(.walk,direction:"right")
                    self.pet.view.grabbed?(10)
                    self.pet.view.dragged?(.zero,10.1)
                    self.pet.view.released?(10.2)
                    self.pet.follow(CGRect(x:100,y:150,width:400,height:200),on:NSScreen.screens.first!.visibleFrame)
                    self.pet.tick(at:ProcessInfo.processInfo.systemUptime+5)
                    precondition(self.pet.panel.frame.origin == pinned && self.pet.perch == nil && self.pet.activity != .walk)
                    self.bubbleDeadline = .distantPast
                    self.tick()
                    precondition(!self.bubble.isVisible && !self.pet.positionLocked())
                    self.pet.play(.walk,direction:pinned.x <= self.pet.area.midX ? "right" : "left")
                    self.pet.tick(at:ProcessInfo.processInfo.systemUptime+2.5)
                    precondition(self.pet.panel.frame.origin != pinned)
                    print("通过：60 秒气泡期限、显示期间锁定位置、超时收起后恢复移动。")
                    self.pet.caught?()
                    precondition(self.task == nil)
                    print("通过：空中接住后搭话，同类事件十分钟内静默。")
                    self.videoFollowUpTest()
                }
            }
        }
    }
    private func testAttendance() throws {
        let db = try ChatStore(path:":memory:")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Fixture.self]
        let session = URLSession(configuration:config)
        let sample = #"{"year":2026,"papers":["fixture"],"days":[{"date":"2026-01-01","isOffDay":true},{"date":"2026-01-04","isOffDay":false}]}"#
        try db.set(Data(sample.utf8),for:"attendance.calendar.2026")
        let reminder = try AttendanceReminder(store:db,session:session)
        let shift = try AttendanceShift(start:"09:00",end:"18:00")
        func day(_ value: String) -> Date { ISO8601DateFormatter().date(from:"2026-01-" + value + "+08:00")! }
        for invalid in ["","24:00","09:60","aa:00","09:0"] {
            precondition((try? AttendanceShift(start:invalid,end:"18:00")) == nil)
        }
        try reminder.configure(shift,now:day("01T08:00:00"))
        reminder.check(now:day("01T18:00:00")) // Thursday holiday
        reminder.check(now:day("03T18:00:00")) // Saturday
        reminder.check(now:day("04T08:49:59"))
        precondition(reminder.state.pending.isEmpty)
        reminder.check(now:day("04T08:50:00")) // Sunday makeup working day
        let morning = reminder.state.pending.first!
        precondition(morning.line != nil && morning.title.contains("上班卡"))
        precondition(!morning.leaving && NSApp.windows.contains { $0.title == "打卡提醒" && $0.level == .screenSaver && $0.isVisible })
        reminder.check(now:day("04T17:59:49"))
        precondition(reminder.state.pending == [morning])
        reminder.check(now:day("04T17:59:50"))
        precondition(reminder.state.pending.map(\.leaving) == [false,true])
        reminder.confirm(morning)
        let evening = reminder.state.pending.first!
        precondition(evening.line != nil && evening.title.contains("下班卡"))
        reminder.confirm(evening)
        let restored = try AttendanceReminder(store:db,session:session)
        restored.check(now:day("04T18:00:00"))
        precondition(restored.state.pending.isEmpty && restored.state.shift == shift)
        restored.check(now:day("05T09:00:00")) // Ordinary Monday
        precondition(restored.state.pending.count == 1)
        let afterRestart = try AttendanceReminder(store:db,session:session)
        precondition(afterRestart.state.pending == restored.state.pending)
        try restored.configure(nil)
        try reminder.configure(nil)
        let overnight = try AttendanceShift(start:"22:00",end:"06:00")
        let punches = AttendanceReminder.punches(for:day("04T12:00:00"),shift:overnight)
        precondition(punches[1].trigger == day("05T05:59:50"))
        print("通过：打卡时间校验、节假日与周末补班、提前 10 分钟与 10 秒、置顶、独立确认、重启恢复与跨夜班次。")
    }

    private func testSystemRest() throws {
        let workspace = NotificationCenter(), lock = NotificationCenter()
        observeSystemRest(workspace:workspace,screenLock:lock)
        let corner = pet.panel.frame.origin
        let initialPreference = try store!.setting("pet.sleeping")
        let from = CGPoint(x:corner.x-90,y:corner.y+54)
        pet.panel.setFrameOrigin(from)
        showChat()
        let draft = chat.draft
        lock.post(name:Self.screenLocked,object:nil)
        precondition(pet.systemResting && pet.activity == .walk)
        let start = ProcessInfo.processInfo.systemUptime
        // 36 walk poses in: still on the way to the corner (2 s at the old 18 poses/s).
        pet.tick(at:start+36/WalkPlayback.posesPerSecond)
        let midway = pet.panel.frame.origin
        precondition(midway.x > from.x && midway.x < corner.x && midway.y < from.y)
        lock.post(name:Self.screenLocked,object:nil)
        pet.perform(["rice"])
        precondition(pet.activity == .walk && pet.panel.frame.origin == midway)
        pet.tick(at:start+30)
        precondition(pet.activity == .doze && hypot(pet.panel.frame.minX-corner.x,pet.panel.frame.minY-corner.y)<1.5)
        pet.tick(at:start+60)
        precondition(pet.activity == .sleep)
        let temporaryPreference = try store!.setting("pet.sleeping")
        precondition(temporaryPreference == initialPreference)

        workspace.post(name:NSWorkspace.screensDidSleepNotification,object:nil)
        workspace.post(name:NSWorkspace.willSleepNotification,object:nil)
        workspace.post(name:NSWorkspace.didWakeNotification,object:nil)
        workspace.post(name:NSWorkspace.screensDidWakeNotification,object:nil)
        precondition(pet.activity == .sleep && pet.systemResting)
        lock.post(name:Self.screenUnlocked,object:nil)
        precondition(pet.activity == .wake && !pet.systemResting && chat.draft == draft)
        pet.tick(at:start+90)
        precondition(pet.activity == .idle)
        chat.orderOut(nil)

        // Direct system sleep can suspend the renderer before it gets another frame.
        pet.panel.setFrameOrigin(from)
        workspace.post(name:NSWorkspace.willSleepNotification,object:nil)
        precondition(pet.activity == .sleep && hypot(pet.panel.frame.minX-corner.x,pet.panel.frame.minY-corner.y)<1.5)
        workspace.post(name:NSWorkspace.didWakeNotification,object:nil)
        precondition(pet.activity == .wake)
        pet.play(.sleep)
        lock.post(name:Self.screenLocked,object:nil)
        lock.post(name:Self.screenUnlocked,object:nil)
        precondition(pet.activity == .sleep && !pet.systemResting)
        pet.play(.wake)
        pet.tick(at:start+120)
        print("通过：锁屏跑回右下角入睡、合盖立即就位、唤醒与解锁去重、保留手动睡眠及聊天草稿。")
    }

    private func testRestoredChat() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:path) }
        func launch(access: Bool = true) throws -> DeskPet {
            let app = DeskPet()
            app.pet = pet
            app.watchItem = NSMenuItem()
            app.subtitlesItem = NSMenuItem()
            let db = try ChatStore(path:path.path)
            app.store = db
            try app.restorePanelPreferences(from:db,hasScreenAccess:{ access })
            app.loadEarlier()
            return app
        }
        let savedSize = CGSize(width:452,height:374)
        do {
            let first = try launch()
            precondition(!first.watch.enabled && first.chat.preferredSize == nil)
            first.chat.setContentSize(savedSize)
            NotificationCenter.default.post(name:NSWindow.didEndLiveResizeNotification,object:first.chat)
            first.applyWatchMode(.pictureInPicture)
            first.toggleSubtitles()
            for i in 1...35 {
                try first.store!.append(Turn(role:"assistant",content:"第"+String(i)+"条测试消息。"),delivered:true)
            }
        }
        do {
            let restored = try launch()
            precondition(restored.watch.enabled && restored.watch.subtitles && restored.subtitlesItem.state == .on)
            precondition(restored.chat.frame.size == savedSize && restored.chat.preferredSize == savedSize)
            restored.showChat()
            restored.chat.contentView?.layoutSubtreeIfNeeded()
            let scroll = restored.chat.scroll
            let rows = scroll.documentView as! NSStackView
            precondition(rows.arrangedSubviews.count == 35 && scroll.documentVisibleRect.contains(rows.arrangedSubviews.last!.frame))
            let last = rows.arrangedSubviews.last!
            precondition(last.subviews.compactMap { $0 as? ReplyVoiceButton }.first?.reply == "第35条测试消息。")
            restored.chat.orderOut(nil)
            restored.toggleSubtitles()
        }
        let denied = try launch(access:false)
        precondition(!denied.watch.enabled && denied.watchItem.state == .off)
        let pictureOnly = try launch()
        precondition(pictureOnly.watch.enabled && !pictureOnly.watch.subtitles &&
                     pictureOnly.watchItem.state == .on && pictureOnly.subtitlesItem.state == .off)
        pictureOnly.toggleWatch()
        let stopped = try launch()
        precondition(stopped.watch.mode == .off && stopped.subtitlesItem.state == .off)
        print("通过：从临时 SQLite 重启恢复聊天框尺寸、首屏最新消息、两项陪看开关和权限撤销状态。")
    }

    private func testDisplays() {
        let primary = PetDisplay.connected[0]
        let w = primary.frame.width, h = primary.frame.height
        let left = PetDisplay(id:UInt32.max, frame:primary.frame.offsetBy(dx:-w,dy:-h/3),
                              usable:primary.usable.offsetBy(dx:-w,dy:-h/3))
        let top = PetDisplay(id:UInt32.max-1, frame:primary.frame.offsetBy(dx:-w*1.3,dy:h*2/3),
                             usable:primary.usable.offsetBy(dx:-w*1.3,dy:h*2/3))
        let screens = [primary,left,top]
        let layout = PetDesktop(displays:screens)
        let original = pet.panel.frame
        let size = original.size
        let bounds = layout.movementBounds(size:size)
        let target = CGPoint(x:top.usable.midX,y:top.usable.midY)
        let route = layout.crossings(from:original.origin,to:target,size:size)!
        precondition(route.count == 4)
        var previous = original.origin
        for stop in route + [target] {
            for step in 0...20 {
                let t = Double(step)/20
                let point = CGPoint(x:previous.x+(stop.x-previous.x)*t,y:previous.y+(stop.y-previous.y)*t)
                let visible = PetDesktop.constrain(point,to:bounds)
                precondition(hypot(visible.x-point.x,visible.y-point.y) < 0.01)
            }
            previous = stop
        }
        let gap = CGPoint(x:primary.usable.midX,y:top.usable.maxY-20)
        precondition(PetDesktop.constrain(gap,to:bounds) != gap)
        var drag = PointerMotion()
        let start = CGPoint(x:primary.usable.minX+10,y:primary.usable.minY+60)
        let end = CGPoint(x:left.usable.maxX-size.width-20,y:start.y)
        drag.grab(at:start,now:0)
        drag.drag(to:end,now:0.01)
        for i in 1...120 { _ = drag.step(now:Double(i)/60,bounds:bounds) }
        precondition(hypot(drag.position.x-end.x,drag.position.y-end.y) < 1)

        pet.resize(displays:screens)
        let pip = CGRect(x:top.usable.midX,y:top.usable.midY,width:300,height:180)
        pet.follow(pip,on:top.usable)
        pet.tick(at:ProcessInfo.processInfo.systemUptime+600)
        precondition(pet.area == top.usable && pet.perch != nil)
        pet.follow(nil,on:.zero)
        pet.tick(at:ProcessInfo.processInfo.systemUptime+10)
        pet.tick(at:ProcessInfo.processInfo.systemUptime+600)
        precondition(pet.panel.frame.origin == original.origin && pet.area == primary.usable)
        pet.panel.setFrameOrigin(target)
        showChat()
        let moved = PetDisplay(id:top.id,frame:top.frame.offsetBy(dx:2*w,dy:0),usable:top.usable.offsetBy(dx:2*w,dy:0))
        pet.resize(displays:[primary,left,moved])
        precondition(abs(pet.panel.frame.minX-target.x-2*w) < 1 && pet.area == moved.usable)
        pet.resize(displays:[primary])
        precondition(primary.usable.contains(pet.characterFrame) && chat.isVisible)
        chat.orderOut(nil)
        pet.resize()
        pet.panel.setFrameOrigin(original.origin)
        print("通过：错位三屏、左右和上下接缝、跨屏拖拽与陪看、显示器重排和聊天期间拔屏。")
    }

    private func videoFollowUpTest() {
        let fenced = Reply.parse("```json\n{\"text\":\"正在看。\",\"actions\":{}}\n```")
        precondition(fenced?.text == "正在看。" && fenced?.sequence == [])
        showChat()
        let summary = "视频总结 · 作者用一本正经的报告给朋友庆生。"
        receive(Reply(text:summary,action:nil,actions:nil),input:nil,event:true,summary:"/video/test/?1")
        let question = "所以这个视频到底在说什么啊"
        let answer = "他是在用写报告的口吻祝朋友生日快乐。"
        Fixture.firstReply = #"{"actions":[]}"#
        Fixture.reply = answer
        chat.draft = question
        chat.sendInput()
        afterRequest {
            let lastTurns = self.history.suffix(3).map(\.content)
            precondition(lastTurns == [summary,question,answer])
            precondition(self.failedInput == nil && self.chat.errorText.stringValue.isEmpty)
            let saved = try! self.store!.page(limit:3,deliveredOnly:true)
            precondition(saved.map { $0.turn.content } == lastTurns)
            print("通过：总结后追问、缺正文自动恢复、纯文字回答、聊天与数据库各保留一条。")
            self.perchBubbleTest()
        }
    }
    private func perchBubbleTest() {
        chat.orderOut(nil)
        watch.nextPoll = .distantFuture // Feed the simulated window directly while the normal UI timer runs.
        let desktop = pet.panel.screen!.visibleFrame
        let pip = CGRect(x:desktop.midX-150,y:desktop.midY,width:300,height:180)
        pet.follow(pip,on:desktop)
        receive(Reply(text:"看到这里了。",action:nil,actions:nil),input:nil,event:true,summary:"/fixture/perch")
        precondition(pet.activity == .walk && !bubble.isVisible)
        pet.tick(at:ProcessInfo.processInfo.systemUptime+600)
        tick()
        let watchClip = pet.currentClip
        func checkPose() {
            precondition(pet.perchedPose && pet.reaction == nil && pet.activity == .idle)
            precondition((36...60).contains(pet.lastFrame) && pet.displayedClip === watchClip && watchClip.texture(sample: pet.displayedSample) === pet.sprite.texture)
        }
        checkPose()
        precondition(bubble.isVisible && bubbleButton.title == "看到这里了。")
        pet.view.clicked?()
        bubbleButton.performClick(nil)
        checkPose()
        precondition(!bubble.isVisible && !chat.isVisible && bubbleDeadline == .distantFuture)
        let saved = try! store!.videoSummary("/fixture/perch")
        precondition(saved == "看到这里了。")
        showChat()
        Fixture.reply = #"{"text":"我趴着看呢。","actions":["right","rice"]}"#
        chat.draft = "看到哪儿了？"
        chat.sendInput()
        checkPose()
        chat.orderOut(nil)
        afterRequest {
            checkPose()
            precondition(self.bubble.isVisible && self.bubbleButton.title == "我趴着看呢。")
            self.bubbleButton.performClick(nil)
            precondition(self.chat.isVisible && !self.bubble.isVisible)
            checkPose()
            self.chat.orderOut(nil)
            self.receive(Reply(text:"下一段视频。",action:nil,actions:nil),input:nil,event:true,summary:"/fixture/next")
            self.pet.follow(nil,on:.zero)
            precondition(self.pet.activity == .wake && self.bubble.isVisible && !self.pet.perchedPose)
            print("通过：视频总结气泡点击即收起，保留历史记录，普通气泡仍打开聊天框。")
            print("通过：爬窗时收到的总结在趴稳后显示，气泡收起、点击、提问和回复动作均保持趴姿，画中画关闭后起身。")
            Task { @MainActor in
                try! await self.latencyTest()
                try! await self.replyVoiceTest()
                try! await self.attachmentTest()
                self.store = try! ChatStore(path:":memory:")
                self.pet.play(.idle)
                self.ask("还有多少鲸元券？")
                await self.task?.value
                precondition(self.history.last?.content.contains("CNY 12.34") == true && self.pet.activity == Activity.countingGold)
                self.showAccount()
                await self.task?.value
                precondition(self.history.last?.content.contains("尚无输入缓存统计") == true)
                precondition(CodexUsage.isQuestion("防御龙还有多少能量？") && CodexUsage.isQuestion("GPT 用量"))
                precondition(!CodexUsage.isQuestion("防御龙是谁？") && !CodexUsage.isQuestion("鲸元券还有多少？"))
                let fixture = #"{"rateLimits":{"primary":{"usedPercent":0}},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":100,"windowDurationMins":300},"secondary":{"usedPercent":7,"windowDurationMins":10080,"resetsAt":1800000000}}},"ordinaryUsageAllowed":false}"#
                let energy = try! JSONDecoder().decode(CodexUsage.Snapshot.self,from:Data(fixture.utf8)).text
                precondition(energy.contains("5 小时额度剩余 0%") && energy.contains("7 天额度剩余 93%") && energy.contains("重置") && energy.contains("暂时无法使用"))
                let empty = try! JSONDecoder().decode(CodexUsage.Snapshot.self,from:Data(#"{"rateLimits":{}}"#.utf8)).text
                precondition(empty.contains("没有查到剩余百分比"))
                precondition(!DeepSeek.isBalanceQuestion("鲸元券怎么充值？"))
                print("通过：原句「还有多少鲸元券？」直接读取金额、切换钱袋动画，菜单同时显示缓存统计。")
                self.chat.orderOut(nil)
                self.bubble.orderOut(nil)
                self.pet.play(.idle)
                // Verify companion window switching: floating top-edge -> switch window animated hop -> maximized bottom-right -> disable release.
                let companionScreen = self.pet.panel.screen!.visibleFrame
                let winA = CGRect(x: companionScreen.minX + 80, y: companionScreen.minY + 120, width: 520, height: min(400, companionScreen.height * 0.45))
                let winB = CGRect(x: companionScreen.minX + 700, y: companionScreen.minY + 120, width: 520, height: min(400, companionScreen.height * 0.45))
                self.pet.follow(winA, on: companionScreen, windowLevel: 0, automatic: true, windowID: 9001, cornerFallback: true)
                precondition(self.pet.activity == .walk && !self.pet.isCornerDocked)
                self.pet.tick(at: ProcessInfo.processInfo.systemUptime + 600)
                precondition(self.pet.perchedPose && !self.pet.isCornerDocked && self.pet.perchWindowID == 9001)
                self.pet.follow(winB, on: companionScreen, windowLevel: 0, automatic: true, windowID: 9002, cornerFallback: true)
                precondition(self.pet.activity == .walk && self.pet.perchWindowID == 9002)
                self.pet.tick(at: ProcessInfo.processInfo.systemUptime + 600)
                precondition(self.pet.perchedPose && !self.pet.isCornerDocked)
                self.pet.follow(companionScreen, on: companionScreen, windowLevel: 0, automatic: true, windowID: 9002, cornerFallback: true)
                precondition(self.pet.isCornerDocked)
                self.pet.tick(at: ProcessInfo.processInfo.systemUptime + 600)
                let expectedCornerX = companionScreen.maxX - self.pet.panel.frame.width - 12
                let expectedCornerY = companionScreen.minY + 12
                precondition(abs(self.pet.panel.frame.minX - expectedCornerX) < 2 && abs(self.pet.panel.frame.minY - expectedCornerY) < 2)
                self.pet.follow(nil, on: .zero)
                precondition(!self.pet.isCornerDocked && self.pet.perch == nil && self.pet.perchWindowID == nil)
                print("通过：伴侣窗口前台切换自动蹦哒上顶、最大化落右下角、关闭即离窗复位。")
                let notice = AgendaNotice(id:"bubble-test",title:"测试会议",date:Date(),allDay:false,event:true,calendar:.current)
                let todo = AgendaNotice(id:"todo-test",title:"测试待办",date:Date(),allDay:false,event:false,calendar:.current)
                self.presentAgenda([notice,todo,notice])
                let stack = self.agendaBubbles
                precondition(stack.isVisible && stack.buttons.map(\.title) == [notice.text,todo.text])
                let desktop = self.pet.panel.screen!.visibleFrame
                let character = self.pet.characterFrame
                precondition(character.width < self.pet.panel.frame.width)
                for head in [CGRect(x:desktop.minX+4,y:desktop.minY+5,width:75,height:95),
                             CGRect(x:desktop.maxX-79,y:desktop.maxY-100,width:75,height:95)] {
                    stack.position(near:head,desktop:desktop)
                    precondition(desktop.contains(stack.frame))
                    precondition(abs(stack.frame.minY-head.maxY-2) < 1 || abs(head.minY-stack.frame.maxY-2) < 1)
                    for button in stack.buttons {
                        let row = button.frame.offsetBy(dx:stack.frame.minX,dy:0)
                        precondition(row.minX <= head.midX && row.maxX >= head.midX)
                    }
                }
                stack.position(near:character,desktop:desktop)
                precondition(!stack.buttons[0].frame.intersects(stack.buttons[1].frame))
                precondition(stack.buttons[0].sourceIcon != nil && stack.buttons[1].sourceIcon != nil && stack.buttons[0].sourceIcon !== stack.buttons[1].sourceIcon)
                self.bubbleDeadline = .distantPast
                self.tick()
                self.showChat()
                precondition(stack.isVisible && stack.buttons.count == 2)
                self.chat.orderOut(nil)
                stack.buttons[0].performClick(nil)
                self.presentAgenda([notice,todo])
                precondition(stack.isVisible && stack.buttons.map(\.title) == [todo.text] && !self.chat.isVisible)
                let saved = try! self.store!.setting("agenda.inbox")!
                let restored = try! JSONDecoder().decode(AgendaInbox.self,from:saved)
                precondition(restored.pending.map(\.key) == [todo.key])
                stack.buttons[0].performClick(nil)
                precondition(!stack.isVisible)
                print("通过：日历和待办气泡叠放、使用各自应用图标、聊天和超时不清除、点击单条后持久保留其余提醒。")
                try! await self.checkMiniGames()
                NSApp.terminate(nil)
            }
        }
    }
    @MainActor private func latencyTest() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Fixture.self]
        let panel = ChatPanel()
        precondition(panel.latencyInterval == 15)
        panel.latencyInterval = 2
        panel.latencySession = URLSession(configuration: config)
        panel.setContentSize(panel.contentMinSize)
        panel.makeKeyAndOrderFront(nil)
        panel.makeKeyAndOrderFront(nil)
        panel.contentView?.layoutSubtreeIfNeeded()
        precondition(panel.latency.superview!.frame.height >= panel.latency.intrinsicContentSize.height)
        precondition(panel.latency.frame.width >= panel.latency.intrinsicContentSize.width)
        let tide = panel.contentView!.subviews.compactMap { $0 as? RollingTide }.first!
        let path = tide.layer!.sublayers!.compactMap { ($0 as? CAShapeLayer)?.path }.first!
        // Both ends of the translation cycle must draw the same silhouette.
        for x in stride(from:CGFloat(1),to:220,by:8) {
            for y in 0...12 {
                precondition(path.contains(CGPoint(x:x,y:CGFloat(y))) == path.contains(CGPoint(x:x-220,y:CGFloat(y))))
            }
        }
        func waitFor(_ suffix: String) async throws {
            for _ in 0..<80 {
                if panel.latency.stringValue.hasSuffix(suffix) { return }
                try await Task.sleep(nanoseconds:50_000_000)
            }
            preconditionFailure("延迟标签没有显示" + suffix)
        }
        try await waitFor(" ms")
        try await waitFor("超时")
        panel.orderOut(nil)
        try await Task.sleep(nanoseconds:2_200_000_000)
        let times = Fixture.probeTimes.withLock { $0 }
        precondition(times.count == 2 && times[1] - times[0] > 1.5 && times[1] - times[0] < 3.5)
        panel.makeKeyAndOrderFront(nil)
        try await waitFor(" ms")
        panel.orderOut(nil)
        print("通过：顶部连接延迟即时测量、两秒刷新、超时、隐藏停止和重开恢复。")
    }

    @MainActor private func replyVoiceTest() async throws {
        let panel = ChatPanel()
        panel.setContentSize(panel.contentMinSize)
        panel.append("你","测试")
        panel.append("大肥鱼","第一条")
        panel.append("大肥鱼",String(repeating:"这是一条长回复。",count:8))
        panel.makeKeyAndOrderFront(nil)
        panel.contentView?.layoutSubtreeIfNeeded()
        let rows = (panel.scroll.documentView as! NSStackView).arrangedSubviews
        precondition(panel.input.font == NSFont.systemFont(ofSize:NSFont.systemFontSize) && panel.input.enclosingScrollView!.contentSize.height >= 40)
        let labels = rows.compactMap { row in row.subviews.compactMap { $0 as? NSBox }.first?.contentView?.subviews.compactMap { $0 as? NSTextField }.first }
        precondition(labels.count == 3 && labels.allSatisfy { $0.font == NSTextField(labelWithString:"").font })
        precondition(labels[2].frame.height > 2 * labels[1].frame.height)
        let buttons = rows.flatMap { row -> [ReplyVoiceButton] in
            let buttons = row.subviews.compactMap { $0 as? ReplyVoiceButton }
            if let button = buttons.first, let box = row.subviews.compactMap({ $0 as? NSBox }).first {
                precondition(button.frame.minX >= box.frame.maxX && abs(button.frame.minY-box.frame.minY)<1)
                precondition(button.frame.maxX <= row.bounds.maxX+1)
            }
            return buttons
        }
        precondition(buttons.count == 2 && buttons[0].reply == "第一条")
        let silence = Data(base64Encoded:"UklGRqQ+AABXQVZFZm10IBAAAAABAAEAQB8AAIA+AAACABAAZGF0YYA+AAA=")! + Data(count:16000)
        var calls = 0
        panel.synthesize = { text in
            calls += 1
            if calls == 1 { throw ExtensionError("测试错误") }
            try await Task.sleep(nanoseconds:20_000_000)
            return silence
        }
        func waitFor(_ button: ReplyVoiceButton, _ hint: String) async throws {
            for _ in 0..<100 {
                if button.toolTip?.contains(hint) == true { return }
                try await Task.sleep(nanoseconds:10_000_000)
            }
            preconditionFailure("语音按钮没有切换至" + hint)
        }
        buttons[0].performClick(nil)
        try await waitFor(buttons[0],"重试")
        buttons[0].performClick(nil)
        try await waitFor(buttons[0],"停止朗读")
        buttons[1].performClick(nil)
        try await waitFor(buttons[1],"停止朗读")
        precondition(buttons[0].toolTip == "用海星朗读这条回复")
        buttons[0].performClick(nil)
        try await waitFor(buttons[0],"停止朗读")
        precondition(calls == 3 && buttons[1].toolTip == "用海星朗读这条回复")
        buttons[0].performClick(nil)
        precondition(buttons[0].toolTip == "用海星朗读这条回复")
        panel.orderOut(nil)
        print("通过：回复右侧的播放按钮底部对齐、失败重试、切换朗读、缓存重播和停止。")
    }

    @MainActor private func attachmentTest() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        let path = folder.appendingPathComponent("history.sqlite").path
        store = try ChatStore(path:path)
        history = []
        let csv = folder.appendingPathComponent("鲸鱼.csv")
        try Data("名称,数量\n饭碗,2".utf8).write(to:csv)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.writeObjects([csv as NSURL])
        precondition(chat.input.accept?(board) == true)
        board.clearContents()
        board.setData(Data([1,2,3]),forType:.png)
        precondition(chat.input.accept?(board) == true && chat.attachments.count == 2)
        func buttons(in view: NSView) -> [NSButton] {
            view.subviews.flatMap { child in (child as? NSButton).map { [$0] } ?? buttons(in:child) }
        }
        chat.contentView?.layoutSubtreeIfNeeded()
        let remove = buttons(in:chat.contentView!).first { $0.toolTip == "移除 截图.png" }!
        precondition(remove.frame.width > 0 && !remove.isHiddenOrHasHiddenAncestor)
        remove.performClick(nil)
        precondition(chat.attachments.count == 1 && chat.acceptAttachments(board))
        chat.draft = ""
        chat.sendInput()
        await task?.value
        precondition(Fixture.uploadCount == 2 && chat.attachments.count == 2 && chat.errorText.stringValue.contains("503"))
        chat.retryMessage()
        await task?.value
        let restored = try ChatStore(path: path).page(deliveredOnly: true)
        precondition(restored.count == 2 && restored[0].turn.content.contains(csv.lastPathComponent))
        let wire = try DeskPetModel.wireMessages(restored[0].turn.message)[0]
        if case .blocks(let blocks)? = wire.content {
            precondition(blocks.compactMap(\.file_id) == ["file-1", "file-3"])
        } else { preconditionFailure("缺少附件文件块") }
        precondition(Fixture.uploadCount == 3 && chat.attachments.isEmpty)
        let expired = Turn(role: "user", content: "截图", files: [ChatFileRef(id: "old", expires: 0)])
        if case .text(let expiredText)? = try DeskPetModel.wireMessages(expired.message)[0].content {
            precondition(expiredText.contains("附件已过期"))
        } else { preconditionFailure("过期附件应回退为纯文本提示") }
        let facts = try store!.memories()
        precondition(facts.isEmpty)
        print("通过：文档与截图混发、移除、附件单独发送、部分上传失败重试、重开记录与过期引用。")
    }

    /// Blink, sparkle and catch-score effects are Core Animation layers that remove themselves and report idle once.
    private func testEffectLayerLifecycle() {
        let effects = pet.effects
        precondition(!effects.isAnimating && pet.panel.contentView?.subviews.last === effects)
        let sceneNodes = pet.view.scene?.children.count
        var idleCalls = 0
        let restoreIdle = effects.onIdle
        effects.onIdle = { idleCalls += 1 }
        defer { effects.onIdle = restoreIdle }
        for arriving in [true, false] {
            for reduceMotion in [false, true] {
                pet.reduceMotionEnabled = reduceMotion
                pet.spawnBlinkEffect(arriving: arriving)
                // Outer + inner ring, beam, 5 bubbles and 4 stars; only the fading outer ring with Reduce Motion.
                precondition(effects.liveEffects.count == (reduceMotion ? 1 : 12))
                let ring = effects.liveEffects.first?.sublayers?.first as? CAShapeLayer
                precondition(ring?.shadowRadius ?? 0 > 2 && ring?.shadowOffset == .zero && ring?.shadowOpacity ?? 0 > 0.9)
                precondition((ring?.animation(forKey:"effect") != nil) == !reduceMotion)
                let deadline = Date().addingTimeInterval(3)
                while effects.isAnimating && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
                precondition(!effects.isAnimating && effects.layer?.sublayers?.contains { $0.animation(forKey:"effect") != nil } != true,
                             "闪现特效未按时移除")
            }
        }
        pet.reduceMotionEnabled = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        pet.spawnAffectionSparkle()
        pet.spawnCatchScore(3)
        let labels = effects.liveEffects.compactMap { $0.sublayers?.first as? CATextLayer }
        precondition(labels.count == 2 && labels.allSatisfy { $0.contentsScale == (pet.panel.backingScaleFactor) })
        precondition(effects.liveEffects.first.map { abs($0.position.y - pet.panel.frame.height * 0.78) < 0.5 } == true)
        let deadline = Date().addingTimeInterval(3)
        while effects.isAnimating && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        precondition(!effects.isAnimating && idleCalls == 5 && pet.view.scene?.children.count == sceneNodes, "特效应全部移除且每次归零回调一次")
        print("通过：闪现、亲密度与接住得分特效以 Core Animation 图层播放并自行移除。")
    }

    /// Regression: a blink stretched / faded / glowing frame must not stay on the Metal layer when the next clip's
    /// first frame is still decoding (it used to linger as a grey, oversized ghost of the pet).
    private func testMetalFrameNeverKeepsStaleTransform() {
        guard let metalPet = try? Pet(useMetalZeroCopy: true), let metalView = metalPet.metalView else {
            print("跳过：本机无 Metal，未检查 Metal 残影。")
            return
        }
        metalPet.longDistanceBlinkEnabled = false
        metalPet.panel.alphaValue = 0.01
        metalPet.panel.setFrameOrigin(CGPoint(x: pet.panel.frame.minX, y: pet.panel.frame.minY))
        metalPet.panel.orderFrontRegardless()
        defer { metalPet.stopAllStreaming(); metalPet.panel.orderOut(nil) }
        func pump(until done: () -> Bool, timeout: TimeInterval = 3) {
            let deadline = Date().addingTimeInterval(timeout)
            while !done() && Date() < deadline {
                metalPet.tick()
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
        }
        pump(until: { metalPet.lastShownMetalFrame != nil && !metalView.isHidden })
        precondition(metalPet.lastShownMetalFrame != nil, "Metal 首帧未上屏")
        // Draw a mid-blink frame: vertically stretched, faded and hydro-glowing.
        metalPet.sprite.xScale = 0.3
        metalPet.sprite.yScale = 1.42
        metalPet.sprite.alpha = 0.3
        metalPet.hydroGlow = 0.9
        metalPet.display(metalPet.idleClip, sample: max(0, metalPet.displayedSample))
        precondition(metalPet.lastMetalDraw.map { abs($0.transform.alpha - 0.3) < 0.001 && $0.transform.hydroGlow > 0.8 } == true)
        // Interrupt it and switch to a clip whose first frame is not decoded yet.
        metalPet.sprite.xScale = 1
        metalPet.sprite.yScale = 1
        metalPet.sprite.alpha = 1
        metalPet.hydroGlow = 0
        metalPet.react(.wave)
        metalPet.tick()
        let missed = metalPet.lastShownMetalFrame?.clip != metalPet.activeReaction.map { ObjectIdentifier($0.clip) }
        guard let shown = metalPet.lastMetalDraw?.transform else { preconditionFailure("Metal 层没有画面") }
        precondition(shown.alpha == 1 && shown.hydroGlow == 0 && abs(shown.yScale - 1) < 0.001 && abs(abs(shown.xScale) - 1) < 0.001,
                     "新动作首帧解码期间仍残留闪现变换：\(shown)")
        pump(until: { metalPet.lastShownMetalFrame?.clip == metalPet.activeReaction.map { ObjectIdentifier($0.clip) } })
        precondition(metalPet.lastShownMetalFrame?.clip == metalPet.activeReaction.map { ObjectIdentifier($0.clip) }, "新动作首帧未上屏")
        // Finishing a reaction must return idle cleanly to frame 0 (and engage the Metal crossfade).
        if var active = metalPet.activeReaction {
            active.started = ProcessInfo.processInfo.systemUptime - Double(active.clip.sampleCount) / Double(active.clip.clipFPS) - 0.1
            metalPet.activeReaction = active
            metalPet.tick()
            precondition(metalPet.activeReaction == nil, "回应动作超时后未结束")
            pump(until: { metalPet.lastShownMetalFrame?.clip == ObjectIdentifier(metalPet.idleClip) })
            precondition(metalPet.displayedClip === metalPet.idleClip && metalPet.displayedSample <= 15,
                         "回应结束后未回到待机起始帧：sample=\(metalPet.displayedSample)")
        }
        print("通过：Metal 路径新动作首帧解码期间，旧画面按当前变换重画，闪现拉伸/透明/发光不残留\(missed ? "（已覆盖首帧未就绪）" : "")，回应结束平滑回归待机首帧。")
    }

    private func checkMovieCatalog() throws {
        let original = pet.panel.frame.origin
        let actions = menu.item(withTitle:"动作")!.submenu!
        let items = actions.items.flatMap { $0.submenu?.items ?? [] }
        let ids = items.compactMap { $0.representedObject as? String }
        let files = Bundle.main.urls(forResourcesWithExtension:"mov",subdirectory:"Movies") ?? []
        precondition(files.count == 115 && ids.count == files.count && Set(ids) == Set(Activity.allCases.map(\.file)))
        precondition(Set(files.map { $0.deletingPathExtension().lastPathComponent }) == Set(Activity.allCases.map(\.title)))
        for action in Activity.allCases {
            try autoreleasepool {
                let clip = try Clip(action)
                let size = CGSize(width:160,height:92)
                for index in [0,clip.sampleCount/2,clip.sampleCount-1] {
                    precondition(clip.texture(sample:index) != nil,"MOV 解码失败：" + action.title)
                }
                let center = clip.sampleCount/2
                let visible = (8..<88).contains { x in
                    clip.contains(CGPoint(x:x,y:28),in:CGSize(width:96,height:56),sample:center,flipped:false)
                }
                precondition(visible && !clip.contains(.zero,in:size,sample:center,flipped:false),"透明命中：" + action.title)
            }
        }
        for gait in [Activity.crab,.floatStep] {
            pet.panel.setFrameOrigin(CGPoint(x:pet.area.midX-pet.panel.frame.width/2,y:pet.area.minY))
            let start = pet.panel.frame.origin
            pet.preview(gait)
            let clock = ProcessInfo.processInfo.systemUptime
            pet.tick(at:clock+1)
            precondition(pet.panel.frame.origin == start)
            pet.tick(at:clock+5)
            let dx = pet.panel.frame.minX-start.x
            precondition(abs(dx)>1 && (dx>0) == (pet.sprite.xScale<0))
        }
        for id in ["sleep","think","余额-钱袋满溢","中秋赏月吃月饼"] {
            let item = items.first { ($0.representedObject as? String) == id }!
            precondition(NSApp.sendAction(item.action!,to:item.target,from:item))
            precondition(pet.reaction?.file == id || pet.activity.file == id)
            precondition(pet.sprite.texture != nil && !pet.activity.isSleeping)
            pet.tick(at:ProcessInfo.processInfo.systemUptime+12)
            precondition(pet.reaction == nil && pet.activity.file != id)
        }
        pet.play(.idle)
        pet.panel.setFrameOrigin(original)
        print("通过：115 个菜单动作与 MOV 一一对应，每段首中尾可解码，透明命中、节庆与睡眠预览正常。")
    }

    private func afterRequest(_ next: @escaping () -> Void, attempts: Int = 80) {
        precondition(attempts > 0, "本地测试响应超时")
        DispatchQueue.main.asyncAfter(deadline: .now()+0.05) {
            if self.task == nil { next() }
            else { self.afterRequest(next, attempts: attempts-1) }
        }
    }
}
