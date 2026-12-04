import AppKit
import SpriteKit

// Drawing the current clip frame through Metal or SpriteKit, sprite layout and pixel hit testing.
extension Pet {
    /// GPU BGRA->RGBA swizzle, vertical flip, and edge color-decontamination shader:
    /// - Performs BGRA->RGBA swizzle (`.bgra`) and top-down->bottom-up UV flip (`1.0 - y`) at zero CPU cost.
    /// - ~98% of pixels (transparent background `a <= 0.02` & opaque interior `a >= 0.96`) exit on the first texture fetch.
    /// - Only the ~2% semi-transparent silhouette band samples a branch-free 12-tap concentric ring of opaque neighbors to replace white-matted outline color while preserving detached translucent effects (steam/sparkles).
    static let edgeDefringeSource = """
    void main() {
        vec2 uv = vec2(v_tex_coord.x, 1.0 - v_tex_coord.y);
        vec4 c = texture2D(u_texture, uv).bgra;
        float a = c.a;
        vec4 outColor = vec4(0.0);
        if (a >= 0.99) {
            outColor = vec4(c.rgb, 1.0) * v_color_mix.a;
        } else if (a >= 0.96) {
            outColor = vec4(min(c.rgb, vec3(a)), a) * v_color_mix.a;
        } else if (a > 0.06) {
            vec3 sumRGB = vec3(0.0);
            float sumW = 0.0;
            vec2 t = u_texel_size;
            vec4 n;
            // Ring 1 cardinal (d2 = 1.0, w = 0.6667)
            n = texture2D(u_texture, uv + vec2( t.x,  0.0)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.6667; sumW += 0.6667; }
            n = texture2D(u_texture, uv + vec2(-t.x,  0.0)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.6667; sumW += 0.6667; }
            n = texture2D(u_texture, uv + vec2( 0.0,  t.y)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.6667; sumW += 0.6667; }
            n = texture2D(u_texture, uv + vec2( 0.0, -t.y)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.6667; sumW += 0.6667; }
            // Ring 1 diagonal (d2 = 2.0, w = 0.4000)
            n = texture2D(u_texture, uv + vec2( t.x,  t.y)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.4000; sumW += 0.4000; }
            n = texture2D(u_texture, uv + vec2(-t.x,  t.y)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.4000; sumW += 0.4000; }
            n = texture2D(u_texture, uv + vec2( t.x, -t.y)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.4000; sumW += 0.4000; }
            n = texture2D(u_texture, uv + vec2(-t.x, -t.y)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.4000; sumW += 0.4000; }
            // Ring 2 cardinal (d2 = 4.0, w = 0.2222)
            n = texture2D(u_texture, uv + vec2( 2.0 * t.x,  0.0)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.2222; sumW += 0.2222; }
            n = texture2D(u_texture, uv + vec2(-2.0 * t.x,  0.0)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.2222; sumW += 0.2222; }
            n = texture2D(u_texture, uv + vec2( 0.0,  2.0 * t.y)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.2222; sumW += 0.2222; }
            n = texture2D(u_texture, uv + vec2( 0.0, -2.0 * t.y)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.2222; sumW += 0.2222; }

            float cleanA = clamp((a - 0.04) / 0.94, 0.0, 1.0);
            vec3 origRGB = clamp(c.rgb / max(a, 0.01), 0.0, 1.0);
            if (sumW > 0.0) {
                vec3 neighborRGB = sumRGB / sumW;
                float trust = 1.0 - smoothstep(0.15, 0.85, cleanA);
                vec3 finalRGB = mix(origRGB, neighborRGB, trust) * cleanA;
                outColor = vec4(finalRGB, cleanA) * v_color_mix.a;
            } else if (a > 0.095) {
                outColor = vec4(origRGB * cleanA, cleanA) * v_color_mix.a;
            }
        }
        gl_FragColor = outColor;
    }
    """

    func hitsCharacter(_ point: CGPoint, clip: Clip?, sample: Int) -> Bool {
        let size = panel.frame.size
        guard let parent = sprite.parent else { return false }
        let local = sprite.convert(point, from: parent)
        let pixel = CGPoint(x: local.x + size.width / 2, y: local.y + size.height / 2)
        return clip?.contains(pixel, in: size, sample: sample, flipped: false) == true
    }

    func overTuckedHead(_ local: CGPoint, size: CGSize) -> Bool {
        let pixel = CGPoint(x: local.x - size.width * 0.58, y: local.y)
        return walkClip.contains(pixel, in: size, sample: walkClip.sample(forPose: 54), flipped: false)
    }

    var characterFrame: CGRect {
        let frame = panel.frame
        guard let parent = sprite.parent, let rect = displayedClip?.silhouette(sample: displayedSample) else { return frame }
        func screenPoint(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let point = sprite.convert(CGPoint(x: (x - 0.5) * frame.width, y: (y - 0.5) * frame.height), to: parent)
            return CGPoint(x: frame.minX + point.x, y: frame.minY + point.y)
        }
        let a = screenPoint(rect.minX, rect.minY), b = screenPoint(rect.maxX, rect.maxY)
        var bounds = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        if sprite.zRotation != 0 {
            for point in [screenPoint(rect.minX, rect.maxY), screenPoint(rect.maxX, rect.minY)] {
                bounds = bounds.union(CGRect(origin: point, size: .zero))
            }
        }
        return bounds
    }

    func layoutSprite(for rect: CGRect) {
        let canvas = Clip.canvas
        let size = panel.frame.size
        guard rect.width > 0, rect.height > 0 else { return }
        displayedCanvasRect = rect
        lastLayoutPanelSize = size
        sprite.anchorPoint = CGPoint(x: (canvas.width / 2 - rect.minX) / rect.width, y: (canvas.height / 2 - rect.minY) / rect.height)
        let squash = sprite.yScale
        sprite.yScale = 1
        sprite.size = CGSize(width: size.width * rect.width / canvas.width, height: size.height * rect.height / canvas.height)
        sprite.yScale = squash
    }

    private func drawMetal(
        _ frame: MetalFrame,
        transform: PetFrameView.Transform,
        blendFrom: (pixelBuffer: CVPixelBuffer, transform: PetFrameView.Transform, weight: Float)? = nil,
        in metalView: PetFrameView
    ) -> Bool {
        var placed = transform
        placed.canvasRect = frame.canvasRect
        return metalView.draw(pixelBuffer: frame.buffer, transform: placed, blendFrom: blendFrom)
    }

    /// Whether SpriteKit overlays (hearts, sparkles, blink rings) are on screen besides `sprite`.
    /// Bridging `scene.children` is memoized for the current display-link frame, so the renderer and the
    /// frame-rate policy share one lookup per frame.
    /// Keeps `SKView` unpaused for at least three of its own frames (and ≥ 0.1 s), measured in time rather than in
    /// `display` calls, because the display link may tick faster than SpriteKit renders (e.g. 60 Hz motion, 24–30 Hz render).
    func keepSpriteKitRendering(now: TimeInterval) {
        let fps = max(1, view.preferredFramesPerSecond)
        skClearUntil = max(skClearUntil, now + max(0.1, 3.0 / Double(fps)))
    }

    func sceneHasOverlay(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        if let cached = overlayCheck, now >= cached.at, now - cached.at < 0.004 { return cached.value }
        let value = (view.scene?.children.count ?? 0) > 1
        overlayCheck = (now, value)
        return value
    }

    func displayWalk(pose: Double, tilt: CGFloat = 0) {
        let frame = Int(pose)
        display(walkClip, sample: walkClip.sample(forPose: frame, fraction: pose - Double(frame)), tilt: tilt)
    }

    func display(_ clip: Clip, sample index: Int, tilt: CGFloat = 0) {
        let now = ProcessInfo.processInfo.systemUptime
        if sprite.zRotation != tilt { sprite.zRotation = tilt }
        let useMetal = metalView != nil && sprite.warpGeometry == nil
        if useMetal, let metalView {
            if clip.frameInCanvas != displayedCanvasRect || panel.frame.size != lastLayoutPanelSize {
                layoutSprite(for: clip.frameInCanvas)
            }
            var transform = PetFrameView.Transform(
                panelSize: panel.frame.size,
                canvasRect: clip.frameInCanvas,
                canvasSize: Clip.canvas,
                position: sprite.position,
                xScale: sprite.xScale,
                yScale: sprite.yScale,
                rotation: sprite.zRotation,
                alpha: sprite.alpha,
                hydroGlow: hydroGlow
            )
            let clipID = ObjectIdentifier(clip)
            // Ongoing settle after a clip switch: the incoming clip eases from the outgoing pose's placement to its own.
            var settleNow = CGVector.zero
            // While the pet is held or flying the hand / physics own her position: no settle easing, no crossfade.
            let handled = motion.active || view.pressed
            if let settle = transitionSettle {
                if case .desktop = mode, blinkTravel == nil, !handled, let remaining = settle.offset(at: now) {
                    settleNow = remaining
                    transform.position.x += remaining.dx
                    transform.position.y += remaining.dy
                } else {
                    transitionSettle = nil
                }
            }
            var activeFade = clipCrossfade
            if let fade = activeFade,
               fade.toClip != clipID || fade.fromTransform.panelSize != transform.panelSize || blinkTravel != nil || now - fade.started >= fade.duration {
                clipCrossfade = nil
                activeFade = nil
            }
            let needsDraw = activeFade != nil || lastMetalDraw?.clip != clipID || lastMetalDraw?.sample != index || lastMetalDraw?.transform != transform
            if needsDraw {
                if let frame = clip.metalFrame(sample: index) {
                    if let prev = lastShownMetalFrame, prev.clip != clipID, let prevTransform = lastMetalDraw?.transform,
                       case .desktop = mode, blinkTravel == nil, !handled, now - lastMetalDrawAt < 0.3,
                       prevTransform.panelSize == transform.panelSize,
                       let outgoing = prev.frame.stance(), let incoming = frame.stance() {
                        // Align the incoming clip with where the character visibly stands right now (including any
                        // settle still in progress), then let it ease back to its own placement.
                        let scale = transform.panelSize.width / Clip.canvas.width
                        let base = TransitionSettle.make(from: outgoing, outgoingXScale: prevTransform.xScale,
                                                         to: incoming, incomingXScale: transform.xScale,
                                                         canvasToPanel: scale, now: now)
                        let total = CGVector(dx: (base?.offset.dx ?? 0) + settleNow.dx, dy: (base?.offset.dy ?? 0) + settleNow.dy)
                        transform.position.x += total.dx - settleNow.dx
                        transform.position.y += total.dy - settleNow.dy
                        transitionSettle = hypot(total.dx, total.dy) >= TransitionSettle.minimumPoints
                            ? TransitionSettle(offset: total, started: now) : nil
                    }
                    if activeFade == nil,
                       !reduceMotionEnabled,
                       blinkTravel == nil,
                       !handled,
                       case .desktop = mode,
                       let prev = lastShownMetalFrame,
                       let prevTransform = lastMetalDraw?.transform,
                       prev.clip != clipID,
                       prevTransform.panelSize == transform.panelSize,
                       prevTransform.alpha >= 0.99,
                       prevTransform.hydroGlow <= 0.01 {
                        var fromTransform = prevTransform
                        fromTransform.canvasRect = prev.frame.canvasRect
                        let fade = (fromFrame: prev.frame, fromTransform: fromTransform, toClip: clipID, started: now, duration: 0.16)
                        clipCrossfade = fade
                        activeFade = fade
                    }
                    var blendFrom: (pixelBuffer: CVPixelBuffer, transform: PetFrameView.Transform, weight: Float)?
                    if let fade = activeFade {
                        let u = max(0, min(1, (now - fade.started) / fade.duration))
                        let eased = u * u * (3 - 2 * u)
                        let weight = Float(min(0.95, max(0, 1 - eased)))
                        if weight > 0.001 {
                            blendFrom = (fade.fromFrame.buffer, fade.fromTransform, weight)
                        } else {
                            clipCrossfade = nil
                        }
                    }
                    if drawMetal(frame, transform: transform, blendFrom: blendFrom, in: metalView) {
                        lastMetalDraw = (clipID, index, transform)
                        lastMetalDrawAt = now
                        lastShownMetalFrame = (clipID, index, frame)
                        displayedClip = clip
                        displayedSample = index
                        if firstFrameHold?.clip == clipID { firstFrameHold = nil }
                        if metalView.isHidden { metalView.isHidden = false }
                        if !sprite.isHidden {
                            sprite.isHidden = true
                            sprite.texture = nil
                            keepSpriteKitRendering(now: now)
                        }
                    }
                } else {
                    // The background decoder has not caught up: keep the frame that is on screen instead of decoding
                    // on the main thread, but always re-place it under the current transform — even when it belongs to
                    // the previous clip — so blink stretch/glow/fade, squash or an old position can't linger.
                    if firstFrameHold?.clip == clipID { firstFrameMissed = true }
                    // Only while Metal is the visible presenter: if the SpriteKit sprite is still showing (just back from
                    // the mitten wave) it stays until a fresh Metal frame replaces it, so the two layers never double up.
                    if sprite.isHidden, !metalView.isHidden, let shown = lastShownMetalFrame,
                       lastMetalDraw?.transform != transform,
                       drawMetal(shown.frame, transform: transform, in: metalView) {
                        lastMetalDraw = (shown.clip, shown.sample, transform)
                        lastMetalDrawAt = now
                    }
                }
            }
            let overlay = sceneHasOverlay(now: now)
            if hadSceneOverlay && !overlay { keepSpriteKitRendering(now: now) }
            hadSceneOverlay = overlay
            if overlay || now < skClearUntil {
                // Overlays need SpriteKit; right after hiding `sprite` or removing the last overlay it must also keep
                // rendering long enough to present a clean transparent frame before it is paused.
                if view.isPaused { view.isPaused = false }
            } else if !view.isPaused {
                view.isPaused = true
            }
        } else {
            skClearUntil = -.infinity
            transitionSettle = nil
            if let metalView, !metalView.isHidden {
                metalView.isHidden = true
                lastMetalDraw = nil
                clipCrossfade = nil
            }
            if sprite.isHidden { sprite.isHidden = false }
            if view.isPaused { view.isPaused = false }
            if (clip !== displayedClip || index != displayedSample), let rendered = clip.render(sample: index, into: streamTextures) {
                if rendered.canvasRect != displayedCanvasRect || panel.frame.size != lastLayoutPanelSize {
                    layoutSprite(for: rendered.canvasRect)
                }
                displayedClip = clip
                displayedSample = index
                let texSize = rendered.texture.size()
                if texSize != lastTextureSize, texSize.width > 0, texSize.height > 0 {
                    lastTextureSize = texSize
                    texelSizeUniform.vectorFloat2Value = vector_float2(Float(1.0 / texSize.width), Float(1.0 / texSize.height))
                }
                if sprite.texture !== rendered.texture {
                    sprite.texture = rendered.texture
                }
            }
        }
        let pointer = panel.mouseLocationOutsideOfEventStream
        // Fast path: when cursor is outside the pet's panel bounds, skip SpriteKit coordinate transform & mask lookup.
        if !view.pressed && !peeking && !CGRect(origin: .zero, size: panel.frame.size).contains(pointer) {
            if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
            return
        }
        let clipID = ObjectIdentifier(clip)
        let hitBucket = clip.clipFPS >= 48 ? (index / 2) : index
        if let cached = lastHitTest, cached.clip == clipID, cached.sample == hitBucket,
           cached.pointer == pointer, cached.pressed == view.pressed, cached.peeking == peeking {
            return
        }
        lastHitTest = (clipID, hitBucket, pointer, view.pressed, peeking)
        let atTip = peeking && overTuckedHead(pointer, size: panel.frame.size)
        let ignores = !view.pressed && !atTip && !hitsCharacter(pointer, clip: clip, sample: index)
        if panel.ignoresMouseEvents != ignores { panel.ignoresMouseEvents = ignores }
    }
}

extension MetalFrame {
    /// Stance of the character in this frame (canvas space). Scans the alpha plane at a 2-pixel step;
    /// only called on clip switches (~0.3 ms for a full 640x360 frame).
    func stance(alphaThreshold: UInt8 = 128) -> FrameStance? {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        guard width > 0, height > 0 else { return nil }
        var sumX = 0, count = 0, bottom = -1
        var y = 0
        while y < height {
            let row = base + y * rowBytes
            var x = 0
            while x < width {
                if row[x * 4 + 3] >= alphaThreshold {
                    sumX += x
                    count += 1
                    bottom = y
                }
                x += 2
            }
            y += 2
        }
        guard count > 0 else { return nil }
        let sx = canvasRect.width / CGFloat(width), sy = canvasRect.height / CGFloat(height)
        // Buffer row 0 is the top of the image, which maps to `canvasRect.maxY`.
        return FrameStance(centerX: canvasRect.minX + (CGFloat(sumX) / CGFloat(count) + 0.5) * sx,
                           feetY: canvasRect.maxY - CGFloat(bottom + 1) * sy)
    }
}
