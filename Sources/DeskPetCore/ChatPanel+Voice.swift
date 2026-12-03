import AppKit
import UniformTypeIdentifiers

// Reading replies aloud with synthesized speech.
extension ChatPanel {
    func stopVoice() {
        speechTask?.cancel()
        speechTask = nil
        sound?.delegate = nil
        sound?.stop()
        sound = nil
        voiceButton?.show("speaker.wave.2", "用海星朗读这条回复")
        voiceButton = nil
    }

    func sound(_ sound: NSSound, didFinishPlaying finished: Bool) {
        guard self.sound === sound else { return }
        let button = voiceButton
        stopVoice()
        if !finished { button?.show("exclamationmark.circle", "播放中断，点击重试") }
    }

    @objc func toggleVoice(_ button: ReplyVoiceButton) {
        let wasActive = voiceButton === button
        stopVoice()
        guard !wasActive, let synthesize else { return }
        if let previous = statusBeforeVoiceError, status.stringValue.hasPrefix("朗读失败 · ") {
            status.stringValue = previous
        }
        statusBeforeVoiceError = nil
        voiceButton = button
        button.show("xmark.circle", "正在合成，点击取消")
        speechTask = Task { @MainActor in
            do {
                let key = button.reply as NSString
                let data: Data
                if let cached = voiceCache.object(forKey: key) { data = cached as Data }
                else { data = try await synthesize(button.reply) }
                try Task.checkCancellation()
                guard let audio = NSSound(data: data) else { throw ExtensionError("无法读取这段语音。") }
                sound = audio
                audio.delegate = self
                guard audio.play() else { throw ExtensionError("无法播放，请检查音频输出设备。") }
                voiceCache.setObject(data as NSData, forKey: key, cost: data.count)
                button.show("stop.circle.fill", "停止朗读")
                speechTask = nil
            } catch {
                guard !Task.isCancelled else { return }
                stopVoice()
                let reason = error.localizedDescription
                button.show("exclamationmark.circle", reason + " 点击重试朗读。")
                statusBeforeVoiceError = status.stringValue
                status.stringValue = "朗读失败 · " + reason
            }
        }
    }
}
