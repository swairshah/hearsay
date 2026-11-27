import AppKit
import ImageIO

/// The visual content of the recording indicator pill.
/// Minimal design: waveform when recording, waveform + dots when transcribing.
/// Screenshots taken while recording show as little sheets outside the pill, to the right.
final class RecordingIndicator: NSView {
    
    enum State {
        case recording
        case transcribing
        case done
        case error(String)
    }
    
    private(set) var state: State = .recording
    
    /// Number of screenshots/figures captured in current session. Setting it to 0 clears them.
    var figureCount: Int {
        get { figureCountView.count }
        set {
            if newValue == 0 { figureCountView.reset() }
            needsLayout = true
        }
    }

    /// A screenshot was just taken: it joins the little stack beside the pill.
    func addFigure(_ url: URL) {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 160, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return }
        figureCountView.push(thumbnail)
        needsLayout = true
    }
    
    /// Whether to show figure count (enabled during toggle recording)
    var showFigureCount: Bool = false {
        didSet {
            figureCountView.isHidden = !showFigureCount
            needsLayout = true
        }
    }

    /// Number of clipboard copies captured in current session
    var clipCount: Int = 0 {
        didSet {
            clipCountView.count = clipCount
            needsLayout = true
        }
    }

    /// Whether to show the clipboard count badge
    var showClipCount: Bool = false {
        didSet {
            needsLayout = true
        }
    }

    // UI Elements
    private let pillBackground = CALayer()
    private let waveformView = WaveformView()
    private let dotsView = AnimatedDotsView()
    private let figureCountView = FigureStackView()
    private let clipCountView = ClipCountView()
    private let checkmarkView = CheckmarkView()
    
    // Audio level (0-1)
    var audioLevel: Float = 0 {
        didSet {
            waveformView.level = audioLevel
        }
    }
    
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupUI()
    }
    
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupUI()
    }
    
    // MARK: - Setup
    
    private func setupUI() {
        wantsLayer = true
        // Main view is transparent - pill background is a sublayer
        layer?.backgroundColor = NSColor.clear.cgColor
        
        // Pill background (only covers the waveform/dots area)
        pillBackground.backgroundColor = NSColor(white: 0.1, alpha: 0.95).cgColor
        layer?.addSublayer(pillBackground)
        
        addSubview(waveformView)
        addSubview(dotsView)
        addSubview(figureCountView)
        addSubview(clipCountView)
        addSubview(checkmarkView)

        dotsView.isHidden = true
        figureCountView.isHidden = true
        clipCountView.isHidden = true
        checkmarkView.isHidden = true
    }
    
    /// Calculate ideal width based on current state
    var idealWidth: CGFloat {
        let pillWidth = Constants.indicatorWidth
        guard case .recording = state else { return pillWidth }

        let spacing: CGFloat = 8
        var width = pillWidth
        if showFigureCount && figureCount > 0 {
            width += spacing + figureCountView.idealWidth
        }
        if showClipCount && clipCount > 0 {
            width += spacing + clipCountView.idealWidth
        }
        return width
    }
    
    override func layout() {
        super.layout()
        
        let pillWidth = Constants.indicatorWidth
        let pillHeight = bounds.height
        let waveformWidth: CGFloat = 40
        let dotsWidth: CGFloat = 36
        let contentHeight: CGFloat = 20
        let figureCountWidth = figureCountView.idealWidth
        let spacing: CGFloat = 8
        
        let isRecording: Bool
        if case .recording = state {
            isRecording = true
        } else {
            isRecording = false
        }

        // Clipboard badge sits to the LEFT of the pill; when shown, the pill (and
        // everything inside it) shifts right by the badge width.
        let clipWidth = clipCountView.idealWidth
        let showClip = showClipCount && isRecording && clipCount > 0
        let pillX: CGFloat = showClip ? (clipWidth + spacing) : 0

        // Position pill background
        pillBackground.frame = NSRect(x: pillX, y: 0, width: pillWidth, height: pillHeight)
        pillBackground.cornerRadius = pillHeight / 2

        // Position clipboard badge on the far left
        if showClip {
            clipCountView.frame = NSRect(
                x: 0,
                y: (pillHeight - contentHeight) / 2,
                width: clipWidth,
                height: contentHeight
            )
            clipCountView.isHidden = false
        } else {
            clipCountView.isHidden = true
        }

        let checkmarkSize: CGFloat = 18

        switch state {
        case .recording, .error:
            // Center waveform inside the pill
            waveformView.frame = NSRect(
                x: pillX + (pillWidth - waveformWidth) / 2,
                y: (pillHeight - contentHeight) / 2,
                width: waveformWidth,
                height: contentHeight
            )
            waveformView.isHidden = false
            dotsView.isHidden = true
            checkmarkView.isHidden = true

            // Position figure (screenshot) count outside the pill, to the right.
            if showFigureCount && isRecording && figureCount > 0 {
                figureCountView.frame = NSRect(
                    x: pillX + pillWidth + spacing,
                    y: (pillHeight - contentHeight) / 2,
                    width: figureCountWidth,
                    height: contentHeight
                )
                figureCountView.isHidden = false
            } else {
                figureCountView.isHidden = true
            }

        case .done:
            // Show green checkmark centered inside the pill
            waveformView.isHidden = true
            dotsView.isHidden = true
            figureCountView.isHidden = true
            checkmarkView.frame = NSRect(
                x: pillX + (pillWidth - checkmarkSize) / 2,
                y: (pillHeight - checkmarkSize) / 2,
                width: checkmarkSize,
                height: checkmarkSize
            )
            checkmarkView.isHidden = false

        case .transcribing:
            // Just show dots centered inside the pill
            waveformView.isHidden = true
            figureCountView.isHidden = true
            checkmarkView.isHidden = true
            dotsView.frame = NSRect(
                x: pillX + (pillWidth - dotsWidth) / 2,
                y: (pillHeight - contentHeight) / 2,
                width: dotsWidth,
                height: contentHeight
            )
            dotsView.isHidden = false
        }
    }
    
    // MARK: - State Management
    
    func setState(_ newState: State) {
        state = newState
        
        switch state {
        case .recording:
            waveformView.isAnimating = true
            waveformView.setStatic(false)
            dotsView.stopAnimating()
            
        case .transcribing:
            waveformView.isAnimating = false
            waveformView.setStatic(true)
            dotsView.startAnimating()
            
        case .done:
            waveformView.isAnimating = false
            dotsView.stopAnimating()
            
        case .error:
            waveformView.isAnimating = false
            dotsView.stopAnimating()
        }
        
        needsLayout = true
    }
}

// MARK: - Waveform View
// Replicates Wispr Flow's waveform: 10 bars, bell-curve heights, looping wave animation,
// scaled by audio level.

private class WaveformView: NSView {

    /// Current audio level (0-1), set externally at ~20Hz
    var level: Float = 0

    var isAnimating = false {
        didSet {
            guard isAnimating != oldValue else { return }
            if isAnimating {
                startAnimationTimer()
            } else {
                stopAnimationTimer()
            }
        }
    }

    private var bars: [CALayer] = []
    private let barCount = 10

    // Smoothed input level (fast attack, slow decay)
    private var smoothedLevel: Float = 0
    private var animationTimer: Timer?
    private var animationTime: Double = 0

    // Bell-curve height scale per bar: max(0, 1 - pow(abs(4.5 - i), 2) / 48)
    // Center bars are tallest, edges taper off
    private let barHeightScales: [Float] = {
        (0..<10).map { i in
            let dist = abs(4.5 - Float(i))
            return max(0, 1 - pow(dist, 2) / 48)
        }
    }()

    // Phase offsets per bar for staggered wave animation (from Wispr Flow's animationDelay)
    // i < 5: 0.1*i,  i >= 5: 0.1*(i-10)  → mapped to phase in a 1s cycle (×2π)
    private let barPhases: [Float] = {
        (0..<10).map { i in
            let delay: Float = i < 5 ? 0.1 * Float(i) : 0.1 * Float(i - 10)
            return delay * 2 * .pi  // convert seconds-in-1s-cycle to radians
        }
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupBars()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupBars()
    }

    private func setupBars() {
        wantsLayer = true
        for _ in 0..<barCount {
            let bar = CALayer()
            bar.backgroundColor = NSColor.white.cgColor
            bar.cornerRadius = 1
            layer?.addSublayer(bar)
            bars.append(bar)
        }
    }

    func setStatic(_ isStatic: Bool) {
        if isStatic {
            smoothedLevel = 0.2
            renderBars(waveMultipliers: Array(repeating: 1.0, count: barCount))
        }
    }

    override func layout() {
        super.layout()
        renderBars(waveMultipliers: Array(repeating: 1.0, count: barCount))
    }

    // MARK: - Animation

    private func startAnimationTimer() {
        animationTime = 0
        smoothedLevel = 0
        animationTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func stopAnimationTimer() {
        animationTimer?.invalidate()
        animationTimer = nil
    }

    /// Compute wave multiplier matching Wispr Flow's CSS keyframes:
    ///   0%→1.0, 20%→1.2, 40%→1.5, 80%→1.1, 90%→1.3, 100%→1.0
    private func waveMultiplier(at phase: Float) -> Float {
        // Normalize phase to 0-1
        var t = phase / (2 * .pi)
        t = t - floor(t)  // wrap to [0,1)

        // Keyframe stops
        let stops: [(Float, Float)] = [
            (0.0, 1.0), (0.2, 1.2), (0.4, 1.5),
            (0.8, 1.1), (0.9, 1.3), (1.0, 1.0)
        ]

        // Find surrounding keyframes and interpolate
        for i in 1..<stops.count {
            if t <= stops[i].0 {
                let (t0, v0) = stops[i - 1]
                let (t1, v1) = stops[i]
                let frac = (t - t0) / (t1 - t0)
                // ease-in-out approximation
                let eased = frac * frac * (3 - 2 * frac)
                return v0 + (v1 - v0) * eased
            }
        }
        return 1.0
    }

    private func tick() {
        animationTime += 1.0 / 60.0

        // Smooth input level: fast attack, slow decay
        let attack: Float = 0.35
        let decay: Float = 0.08
        if level > smoothedLevel {
            smoothedLevel += (level - smoothedLevel) * attack
        } else {
            smoothedLevel += (level - smoothedLevel) * decay
        }

        // Audio scale matches Wispr Flow: max(1, 5 * audioLevel)
        let audioScale = max(Float(1), 5 * smoothedLevel)

        // Current animation phase (1 cycle per second)
        let basePhase = Float(animationTime) * 2 * .pi

        // Compute per-bar wave multipliers
        var multipliers = [Float](repeating: 1.0, count: barCount)
        for i in 0..<barCount {
            multipliers[i] = waveMultiplier(at: basePhase + barPhases[i]) * audioScale
        }

        renderBars(waveMultipliers: multipliers)
    }

    private func renderBars(waveMultipliers: [Float]) {
        let barWidth: CGFloat = 2
        let gap: CGFloat = 1.5
        let totalWidth = CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * gap
        let startX = (bounds.width - totalWidth) / 2

        let baseHeight: CGFloat = 6  // Minimum bar height
        let maxBarHeight = bounds.height - 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        for (i, bar) in bars.enumerated() {
            // Scale from base height using bell curve * audio * wave animation
            let scaleY = CGFloat(barHeightScales[i]) * CGFloat(waveMultipliers[i])
            let height = max(baseHeight, min(maxBarHeight, baseHeight * scaleY))

            let x = startX + CGFloat(i) * (barWidth + gap)
            let y = (bounds.height - height) / 2

            bar.frame = NSRect(x: x, y: y, width: barWidth, height: height)
        }

        CATransaction.commit()
    }
}

// MARK: - Animated Dots View

private class AnimatedDotsView: NSView {
    
    private var dots: [CALayer] = []
    private let dotCount = 3
    private var animationTimer: Timer?
    private var currentDot = 0
    
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupDots()
    }
    
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupDots()
    }
    
    private func setupDots() {
        wantsLayer = true
        
        for _ in 0..<dotCount {
            let dot = CALayer()
            dot.backgroundColor = NSColor(white: 0.5, alpha: 1).cgColor
            dot.cornerRadius = 4
            layer?.addSublayer(dot)
            dots.append(dot)
        }
    }
    
    override func layout() {
        super.layout()
        
        let dotSize: CGFloat = 5
        let spacing: CGFloat = 4
        let totalWidth = CGFloat(dotCount) * dotSize + CGFloat(dotCount - 1) * spacing
        let startX = (bounds.width - totalWidth) / 2
        let y = (bounds.height - dotSize) / 2
        
        for (index, dot) in dots.enumerated() {
            let x = startX + CGFloat(index) * (dotSize + spacing)
            dot.frame = NSRect(x: x, y: y, width: dotSize, height: dotSize)
            dot.cornerRadius = dotSize / 2
        }
    }
    
    func startAnimating() {
        stopAnimating()
        currentDot = 0
        
        // Set initial state - all dots dim
        for dot in dots {
            dot.backgroundColor = NSColor(white: 0.4, alpha: 1).cgColor
        }
        
        // Animate dots in sequence
        animationTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.animateNextDot()
        }
        animateNextDot()
    }
    
    func stopAnimating() {
        animationTimer?.invalidate()
        animationTimer = nil
        
        // Reset all dots to dim
        for dot in dots {
            dot.backgroundColor = NSColor(white: 0.4, alpha: 1).cgColor
        }
    }
    
    private func animateNextDot() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.2)
        
        for (index, dot) in dots.enumerated() {
            if index == currentDot {
                dot.backgroundColor = NSColor(white: 0.85, alpha: 1).cgColor
            } else {
                dot.backgroundColor = NSColor(white: 0.4, alpha: 1).cgColor
            }
        }
        
        CATransaction.commit()
        
        currentDot = (currentDot + 1) % dotCount
    }
}

// MARK: - Figure Count View

/// Displays vertical lines indicating screenshot count.
/// Appears outside the pill to the right.
/// Visual: ||| (lines for each figure captured)
/// Screenshots taken while talking, as little sheets beside the pill: the newest on top, a
/// couple of earlier ones peeking out under it, and how many once there's more than one.
private final class FigureStackView: NSView {
    private(set) var count = 0
    private var sheets: [CALayer] = []
    private let badge = CATextLayer()
    private let badgeBackground = CALayer()

    private static let sheet = CGSize(width: 40, height: 28)
    private static let shown = 3
    private static let tilts: [CGFloat] = [-4, 6, -10]

    var idealWidth: CGFloat { count == 0 ? 0 : Self.sheet.width + 10 }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        badgeBackground.backgroundColor = NSColor.white.cgColor
        badgeBackground.cornerRadius = 7.5
        badgeBackground.shadowColor = NSColor.black.cgColor
        badgeBackground.shadowOpacity = 0.35
        badgeBackground.shadowRadius = 1.5
        badgeBackground.shadowOffset = CGSize(width: 0, height: -0.5)
        badgeBackground.zPosition = 10
        badge.fontSize = 9.5
        badge.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        badge.foregroundColor = NSColor(white: 0.12, alpha: 1).cgColor
        badge.alignmentMode = .center
        badge.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        badgeBackground.addSublayer(badge)
        badgeBackground.isHidden = true
        layer?.addSublayer(badgeBackground)
    }

    func push(_ image: CGImage) {
        count += 1
        // A white-edged sheet with a soft shadow; the picture inside is cropped to fill it.
        let holder = CALayer()
        holder.shadowColor = NSColor.black.cgColor
        holder.shadowOpacity = 0.45
        holder.shadowRadius = 2
        holder.shadowOffset = CGSize(width: 0, height: -1)
        let picture = CALayer()
        picture.contents = image
        picture.contentsGravity = .resizeAspectFill
        picture.masksToBounds = true
        picture.cornerRadius = 3.5
        picture.borderColor = NSColor.white.cgColor
        picture.borderWidth = 1.5
        holder.addSublayer(picture)
        layer?.addSublayer(holder)
        sheets.append(holder)
        while sheets.count > Self.shown { sheets.removeFirst().removeFromSuperlayer() }
        badge.string = "\(count)"
        needsLayout = true
        layoutSubtreeIfNeeded()

        let pop = CASpringAnimation(keyPath: "transform.scale")
        pop.fromValue = 0.3
        pop.toValue = 1
        pop.damping = 11
        pop.stiffness = 260
        pop.duration = pop.settlingDuration
        holder.add(pop, forKey: "pop")
    }

    func reset() {
        count = 0
        sheets.forEach { $0.removeFromSuperlayer() }
        sheets.removeAll()
        badgeBackground.isHidden = true
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let size = Self.sheet
        let center = CGPoint(x: size.width / 2 + 2, y: bounds.midY)
        // Newest last in `sheets`, drawn on top and tilted least.
        for (i, holder) in sheets.reversed().enumerated() {
            holder.bounds = CGRect(origin: .zero, size: size)
            holder.position = CGPoint(x: center.x - CGFloat(i) * 2.5, y: center.y + CGFloat(i) * 0.5)
            holder.zPosition = CGFloat(Self.shown - i)
            holder.setAffineTransform(CGAffineTransform(rotationAngle: Self.tilts[i] * .pi / 180))
            holder.shadowPath = CGPath(roundedRect: holder.bounds, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
            holder.sublayers?.first?.frame = holder.bounds
        }
        badgeBackground.isHidden = count < 2
        let width: CGFloat = count >= 10 ? 20 : 15
        badgeBackground.frame = CGRect(x: center.x + size.width / 2 - width / 2 + 1, y: center.y + size.height / 2 - 13, width: width, height: 15)
        badgeBackground.cornerRadius = 7.5
        badge.frame = CGRect(x: 0, y: 1.5, width: width, height: 13)
        CATransaction.commit()
    }
}

// MARK: - Clip Count View

/// Displays a clipboard icon plus the number of copies captured during recording.
/// Sits outside the pill to the right, on its own dark badge so it stays legible
/// against the transparent area. Visual: 📋 2
private class ClipCountView: NSView {

    var count: Int = 0 {
        didSet {
            countLabel.stringValue = "\(count)"
            countLabel.sizeToFit()
            needsLayout = true
        }
    }

    private let badgeLayer = CALayer()
    private let iconView = NSImageView()
    private let countLabel = NSTextField(labelWithString: "0")

    private let horizontalPadding: CGFloat = 6
    private let iconSize: CGFloat = 12
    private let iconTextGap: CGFloat = 3

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true

        badgeLayer.backgroundColor = NSColor(white: 0.1, alpha: 0.95).cgColor
        layer?.addSublayer(badgeLayer)

        let config = NSImage.SymbolConfiguration(pointSize: iconSize, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "Clipboard copies")?
            .withSymbolConfiguration(config)
        iconView.contentTintColor = .white
        iconView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(iconView)

        countLabel.font = .systemFont(ofSize: 11, weight: .bold)
        countLabel.textColor = .white
        countLabel.backgroundColor = .clear
        countLabel.isBordered = false
        countLabel.isEditable = false
        countLabel.sizeToFit()
        addSubview(countLabel)
    }

    /// Width needed to show the badge; 0 when there is nothing to show.
    var idealWidth: CGFloat {
        guard count > 0 else { return 0 }
        return horizontalPadding + iconSize + iconTextGap + ceil(countLabel.frame.width) + horizontalPadding
    }

    override func layout() {
        super.layout()

        badgeLayer.frame = bounds
        badgeLayer.cornerRadius = bounds.height / 2

        let iconY = (bounds.height - iconSize) / 2
        iconView.frame = NSRect(x: horizontalPadding, y: iconY, width: iconSize, height: iconSize)

        let textWidth = ceil(countLabel.frame.width)
        let textHeight = ceil(countLabel.frame.height)
        let textX = horizontalPadding + iconSize + iconTextGap
        let textY = (bounds.height - textHeight) / 2
        countLabel.frame = NSRect(x: textX, y: textY, width: textWidth, height: textHeight)
    }
}

// MARK: - Checkmark View

/// Displays a green checkmark indicating successful transcription.
private class CheckmarkView: NSView {
    
    private let shapeLayer = CAShapeLayer()
    
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }
    
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }
    
    private func setup() {
        wantsLayer = true
        
        shapeLayer.fillColor = NSColor.clear.cgColor
        shapeLayer.strokeColor = NSColor(red: 0.3, green: 0.85, blue: 0.4, alpha: 1).cgColor
        shapeLayer.lineWidth = 2.5
        shapeLayer.lineCap = .round
        shapeLayer.lineJoin = .round
        layer?.addSublayer(shapeLayer)
    }
    
    override func layout() {
        super.layout()
        
        // Draw checkmark path
        let path = CGMutablePath()
        let size = bounds.size
        
        // Checkmark shape: starts from left, goes down to bottom-center, then up to top-right
        let startPoint = CGPoint(x: size.width * 0.15, y: size.height * 0.5)
        let midPoint = CGPoint(x: size.width * 0.4, y: size.height * 0.25)
        let endPoint = CGPoint(x: size.width * 0.85, y: size.height * 0.75)
        
        path.move(to: startPoint)
        path.addLine(to: midPoint)
        path.addLine(to: endPoint)
        
        shapeLayer.path = path
        shapeLayer.frame = bounds
    }
}
