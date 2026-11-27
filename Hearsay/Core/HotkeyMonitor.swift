import AppKit
import Carbon.HIToolbox
import os.log

private let hotkeyLogger = Logger(subsystem: "com.swair.hearsay", category: "hotkey")

/// Monitors for global hotkeys using:
/// - CGEventTap flagsChanged for hold mode (modifier press/release)
/// - Carbon EventHotKey for toggle combo (reliable in menu-bar/background mode)
final class HotkeyMonitor {
    
    enum State {
        case idle
        case recordingHold    // Hold mode - release hold key to stop
        case recordingToggle  // Toggle mode - press toggle combo again to stop
    }
    
    /// How the record key activates recording
    enum ActivationMode: Int {
        case hold = 0       // Press and hold → release to stop
        case doubleTap = 1  // Tap twice quickly → tap once to stop
    }
    
    // Keycodes (configurable)
    private var activationMode: ActivationMode = .hold
    private var holdKeyCode: Int64 = 61  // Default: Right Option
    private var toggleStartKeyCode: Int64 = 49  // Default: Space
    private var toggleStartModifiers: UInt64 = 0  // Default: Option
    private var toggleStopKeyCode: Int64 = 49  // Kept for settings compatibility
    
    var onRecordingStart: (() -> Void)?
    var onRecordingStop: (() -> Void)?
    /// The hold key was pressed as part of another shortcut: drop the recording without transcribing.
    var onRecordingCancel: (() -> Void)?
    var onScreenshotRequested: (() -> Void)?
    var onFullScreenshotRequested: (() -> Void)?
    var onMeetingToggleRequested: (() -> Void)?
    
    private(set) var state: State = .idle
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var holdPollingTimer: Timer?
    private var tapRecoveryWorkItem: DispatchWorkItem?
    private var tapDisableTimestamps: [Date] = []
    private var tapRecoveryAttempts = 0
    
    private var hotKeyHandler: EventHandlerRef?
    private var toggleHotKeyRef: EventHotKeyRef?
    private let toggleHotKeyID: UInt32 = 1
    
    // Screenshot hotkey (configurable, default Option+4)
    private var screenshotHotKeyRef: EventHotKeyRef?
    private let screenshotHotKeyID: UInt32 = 2
    private var screenshotKeyCode: UInt32 = 21  // '4' key
    private var screenshotModifiers: UInt64 = UInt64(CGEventFlags.maskAlternate.rawValue)

    // Full-screen screenshot hotkey (configurable, default Option+3)
    private var fullScreenshotHotKeyRef: EventHotKeyRef?
    private let fullScreenshotHotKeyID: UInt32 = 3
    private var fullScreenshotKeyCode: UInt32 = 20  // '3' key
    private var fullScreenshotModifiers: UInt64 = UInt64(CGEventFlags.maskAlternate.rawValue)

    // Record / stop meeting hotkey (configurable, not set by default)
    static let meetingKeyCodeKey = "meetingKeyCode"
    static let meetingModifiersKey = "meetingModifiers"
    private var meetingHotKeyRef: EventHotKeyRef?
    private let meetingHotKeyID: UInt32 = 4
    private var meetingKeyCode: UInt32 = 0
    private var meetingModifiers: UInt64 = 0
    
    private let tapDisableWindow: TimeInterval = 10.0
    private let maxTapDisableEventsBeforeRestart = 3
    private let maxTapRecoveryAttemptsBeforeRestart = 5
    
    // Track if hold key is held alone (no other modifiers/keys)
    private var rightOptionDownAlone = false
    private var holdModifierWasPressed = false
    private var holdStartedAt: Date?
    /// Another modifier was down with the hold key at some point during this hold.
    private var otherModifierJoinedHold = false
    /// Another modifier joining the hold key this soon means a shortcut, not dictation.
    /// Generous, because starting a recording can keep the main thread busy for a while.
    private let shortcutCancelWindow: TimeInterval = 1.0
    
    // Double-tap detection
    private var lastTapTime: Date?
    private var keyDownTime: Date?
    private let tapMaxDuration: TimeInterval = 0.3     // Max press duration to count as a tap
    private let doubleTapWindow: TimeInterval = 0.4     // Max gap between two taps
    
    init() {
        loadSettings()
    }
    
    deinit {
        stop()
        if let handler = hotKeyHandler {
            RemoveEventHandler(handler)
            hotKeyHandler = nil
        }
    }
    
    /// Reload hotkey settings from UserDefaults
    func loadSettings() {
        activationMode = ActivationMode(rawValue: UserDefaults.standard.integer(forKey: "activationMode")) ?? .hold
        holdKeyCode = Int64(UserDefaults.standard.object(forKey: "holdKeyCode") as? Int ?? 61)
        toggleStartKeyCode = Int64(UserDefaults.standard.object(forKey: "toggleStartKeyCode") as? Int ?? 49)
        toggleStartModifiers = UInt64(UserDefaults.standard.object(forKey: "toggleStartModifiers") as? Int ?? Int(CGEventFlags.maskAlternate.rawValue))
        toggleStopKeyCode = Int64(UserDefaults.standard.object(forKey: "toggleStopKeyCode") as? Int ?? 49)
        screenshotKeyCode = UInt32(UserDefaults.standard.object(forKey: "screenshotKeyCode") as? Int ?? 21)
        screenshotModifiers = UInt64(UserDefaults.standard.object(forKey: "screenshotModifiers") as? Int ?? Int(CGEventFlags.maskAlternate.rawValue))
        fullScreenshotKeyCode = UInt32(UserDefaults.standard.object(forKey: "fullScreenshotKeyCode") as? Int ?? 20)
        fullScreenshotModifiers = UInt64(UserDefaults.standard.object(forKey: "fullScreenshotModifiers") as? Int ?? Int(CGEventFlags.maskAlternate.rawValue))
        meetingKeyCode = UInt32(UserDefaults.standard.object(forKey: Self.meetingKeyCodeKey) as? Int ?? 0)
        meetingModifiers = UInt64(UserDefaults.standard.object(forKey: Self.meetingModifiersKey) as? Int ?? 0)
        hotkeyLogger.info("Hotkeys loaded: activation=\(self.activationMode.rawValue), hold=\(self.holdKeyCode), toggleStart=\(self.toggleStartKeyCode)+\(self.toggleStartModifiers), screenshot=\(self.screenshotKeyCode)+\(self.screenshotModifiers)")
        // Reset double-tap state when settings change
        lastTapTime = nil
        keyDownTime = nil
        
        if hotKeyHandler != nil {
            registerToggleHotKey()
            registerMeetingHotKey()
        }
    }
    
    // MARK: - Public
    
    func start() -> Bool {
        installHotKeyHandlerIfNeeded()
        
        if toggleHotKeyRef == nil {
            registerToggleHotKey()
        }
        if meetingHotKeyRef == nil {
            registerMeetingHotKey()
        }
        
        startHoldPolling()
        
        guard eventTap == nil else {
            hotkeyLogger.info("Event tap already exists, start() returning true")
            return true
        }
        
        let hasAccess = Self.hasAccessibilityPermission
        hotkeyLogger.info("Creating hold-mode event tap... (accessibility=\(hasAccess))")
        
        if createAndStartEventTap() {
            hotkeyLogger.info("Event tap created successfully!")
            return true
        }
        
        // Event tap failed - return false to trigger retry timer.
        // The retry timer will keep trying until accessibility is granted
        // and the event tap is successfully created.
        if !hasAccess {
            hotkeyLogger.warning("Hold event tap unavailable (accessibility not granted) - will retry")
        } else {
            hotkeyLogger.error("Failed to create hold event tap despite accessibility permission")
        }
        return false
    }
    
    func stop() {
        hotkeyLogger.info("HotkeyMonitor.stop() called")
        cancelTapRecovery()
        if holdPollingTimer != nil {
            hotkeyLogger.info("Invalidating polling timer")
            holdPollingTimer?.invalidate()
            holdPollingTimer = nil
        }
        destroyEventTap()
        unregisterToggleHotKey()
        unregisterScreenshotHotKey()
        unregisterMeetingHotKey()
        holdModifierWasPressed = false
        rightOptionDownAlone = false
        state = .idle
    }
    
    /// Enable screenshot hotkeys (call when recording starts)
    func enableScreenshotHotKey() {
        registerScreenshotHotKey()
        registerFullScreenshotHotKey()
    }

    /// Disable screenshot hotkeys (call when recording stops)
    func disableScreenshotHotKey() {
        unregisterScreenshotHotKey()
        unregisterFullScreenshotHotKey()
    }
    
    // MARK: - Event Tap Lifecycle
    
    private func createAndStartEventTap() -> Bool {
        // Hold mode relies on modifier transitions only.
        let eventMask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue)
        
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .listenOnly,
            eventsOfInterest: eventMask,
            callback: { (_, type, event, refcon) -> Unmanaged<CGEvent>? in
                guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
                return monitor.handleEvent(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            hotkeyLogger.error("Failed to create event tap - Accessibility permission required!")
            return false
        }
        
        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        
        tapRecoveryAttempts = 0
        tapDisableTimestamps.removeAll()
        
        hotkeyLogger.info("Event tap started - listening for hold key \(self.holdKeyCode) and toggle combo")
        return true
    }
    
    private func destroyEventTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
            }
        }
        eventTap = nil
        runLoopSource = nil
    }
    
    private func cancelTapRecovery() {
        tapRecoveryWorkItem?.cancel()
        tapRecoveryWorkItem = nil
        tapRecoveryAttempts = 0
        tapDisableTimestamps.removeAll()
    }
    
    private func restartEventTap(reason: String) {
        tapRecoveryWorkItem?.cancel()
        
        let delay: TimeInterval = min(0.5 * pow(2.0, Double(max(0, tapRecoveryAttempts - 1))), 3.0)
        hotkeyLogger.warning("Restarting hold event tap in \(delay)s (\(reason), attempt \(self.tapRecoveryAttempts))")
        
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.destroyEventTap()
            
            guard Self.hasAccessibilityPermission else {
                hotkeyLogger.error("Skipping hold event tap restart - accessibility permission missing")
                return
            }
            
            if self.createAndStartEventTap() {
                hotkeyLogger.info("Hold event tap restart succeeded")
            } else {
                self.tapRecoveryAttempts += 1
                self.restartEventTap(reason: "restart failed")
            }
        }
        
        tapRecoveryWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    
    private var pollCount: Int = 0
    
    private func startHoldPolling() {
        if holdPollingTimer != nil { return }
        
        let initialFlags = CGEventSource.flagsState(.combinedSessionState)
        holdModifierWasPressed = isHoldKeyDownInSessionState(flags: initialFlags)
        
        hotkeyLogger.info("Starting hold polling timer")
        holdPollingTimer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] _ in
            self?.pollHoldState()
        }
    }
    
    private func pollHoldState() {
        pollCount += 1
        // Log every 10 seconds (500 polls at 0.02s interval) to confirm polling is alive
        if pollCount % 500 == 0 {
            print("HEARTBEAT #\(pollCount) state=\(state)")
            hotkeyLogger.info("Poll heartbeat #\(self.pollCount), state=\(String(describing: self.state))")
        }
        
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let holdKeyDown = isHoldKeyDownInSessionState(flags: flags)
        let holdJustPressed = holdKeyDown && !holdModifierWasPressed
        let holdJustReleased = !holdKeyDown && holdModifierWasPressed
        defer { holdModifierWasPressed = holdKeyDown }
        
        let otherModifiers = hasOtherModifierFlags(flags, excludingHoldKeyCode: holdKeyCode)
        
        switch activationMode {
        case .hold:
            pollHoldMode(holdJustPressed: holdJustPressed, holdJustReleased: holdJustReleased, otherModifiers: otherModifiers)
        case .doubleTap:
            pollDoubleTapMode(holdKeyDown: holdKeyDown, holdJustPressed: holdJustPressed, holdJustReleased: holdJustReleased, otherModifiers: otherModifiers)
        }
    }
    
    private func pollHoldMode(holdJustPressed: Bool, holdJustReleased: Bool, otherModifiers: Bool) {
        if !holdJustPressed && !holdJustReleased && holdModifierWasPressed && otherModifiers {
            otherModifierJoinedHold = true
        }
        if state == .idle {
            if holdJustPressed && !otherModifiers {
                hotkeyLogger.info("HOLD KEY DOWN (poll) - starting HOLD recording")
                rightOptionDownAlone = true
                holdStartedAt = Date()
                otherModifierJoinedHold = false
                state = .recordingHold
                DispatchQueue.main.async { [weak self] in
                    self?.onRecordingStart?()
                }
            }
            return
        }
        
        if state == .recordingHold {
            if holdJustReleased {
                hotkeyLogger.info("HOLD KEY UP (poll) - stopping HOLD recording")
                rightOptionDownAlone = false
                state = .idle
                endHoldOnRelease()
            } else if otherModifiers && rightOptionDownAlone {
                hotkeyLogger.info("Other modifier pressed (poll) - canceling HOLD recording")
                rightOptionDownAlone = false
                state = .idle
                endHoldForOtherModifier()
            }
            return
        }
        
        if state == .recordingToggle && holdJustReleased {
            rightOptionDownAlone = false
        }
    }
    
    /// Right after the press, another modifier means the hold key was part of a
    /// shortcut (like Tiro's Right Shift + Right Option), so the recording is
    /// dropped. Later on it still stops and transcribes what was said.
    private func endHoldForOtherModifier() {
        let isShortcut = holdStartedAt.map { Date().timeIntervalSince($0) < shortcutCancelWindow } ?? false
        holdStartedAt = nil
        DispatchQueue.main.async { [weak self] in
            if isShortcut, let cancel = self?.onRecordingCancel {
                cancel()
            } else {
                self?.onRecordingStop?()
            }
        }
    }

    /// The hold key came up. While the main thread is busy starting the recording, the poll can
    /// see a quick shortcut's keys already up before the events that would show it was one, so a
    /// quick release waits a moment for those events before deciding.
    private func endHoldOnRelease() {
        let quick = holdStartedAt.map { Date().timeIntervalSince($0) < shortcutCancelWindow } ?? false
        holdStartedAt = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + (quick ? 0.15 : 0)) { [weak self] in
            guard let self else { return }
            if quick, self.otherModifierJoinedHold, let cancel = self.onRecordingCancel {
                cancel()
            } else {
                self.onRecordingStop?()
            }
        }
    }

    private func pollDoubleTapMode(holdKeyDown: Bool, holdJustPressed: Bool, holdJustReleased: Bool, otherModifiers: Bool) {
        let now = Date()
        
        if holdJustPressed {
            keyDownTime = now
        }
        
        if holdJustReleased && !otherModifiers {
            // Check if this release was a quick tap (not a long press)
            let wasTap: Bool
            if let downTime = keyDownTime {
                wasTap = now.timeIntervalSince(downTime) < tapMaxDuration
            } else {
                wasTap = false
            }
            keyDownTime = nil
            
            guard wasTap else { return }
            
            if state == .recordingToggle {
                // Single tap while recording → stop
                hotkeyLogger.info("DOUBLE-TAP MODE: single tap → stopping recording")
                state = .idle
                rightOptionDownAlone = false
                DispatchQueue.main.async { [weak self] in
                    self?.onRecordingStop?()
                }
                lastTapTime = nil
                return
            }
            
            if state == .idle {
                // Check for double-tap
                if let last = lastTapTime, now.timeIntervalSince(last) < doubleTapWindow {
                    hotkeyLogger.info("DOUBLE-TAP MODE: double tap detected → starting recording")
                    state = .recordingToggle
                    lastTapTime = nil
                    DispatchQueue.main.async { [weak self] in
                        self?.onRecordingStart?()
                    }
                } else {
                    // First tap — wait for second
                    lastTapTime = now
                }
            }
        }
        
        // Also allow toggle combo to stop recording in double-tap mode
        if state == .recordingToggle && holdJustReleased {
            rightOptionDownAlone = false
        }
    }
    
    // MARK: - Event Handling
    
    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            handleTapDisabled(type: type)
            return Unmanaged.passUnretained(event)
        }
        
        guard type == .flagsChanged else { return Unmanaged.passUnretained(event) }
        
        let flags = event.flags
        let otherModifiers = flags.contains(.maskCommand) ||
                             flags.contains(.maskControl) ||
                             flags.contains(.maskShift)
        
        let holdKeyIsPressed = isModifierKeyPressed(keyCode: holdKeyCode, flags: flags)
        let holdJustPressed = holdKeyIsPressed && !holdModifierWasPressed
        let holdJustReleased = !holdKeyIsPressed && holdModifierWasPressed
        defer { holdModifierWasPressed = holdKeyIsPressed }
        // Noted whatever the state: the poll may already have ended this hold.
        if holdKeyIsPressed && otherModifiers {
            otherModifierJoinedHold = true
        }
        
        // The event tap handles the same logic as polling but via events.
        // Double-tap mode is handled by pollDoubleTapMode via the polling timer,
        // but the event tap provides faster response for hold mode.
        
        switch activationMode {
        case .hold:
            if state == .idle {
                if holdJustPressed && !otherModifiers {
                    hotkeyLogger.info("HOLD KEY DOWN - starting HOLD recording")
                    rightOptionDownAlone = true
                    holdStartedAt = Date()
                    otherModifierJoinedHold = false
                    state = .recordingHold
                    DispatchQueue.main.async { [weak self] in
                        self?.onRecordingStart?()
                    }
                }
            } else if state == .recordingHold {
                if holdJustReleased {
                    hotkeyLogger.info("HOLD KEY UP - stopping HOLD recording")
                    rightOptionDownAlone = false
                    state = .idle
                    endHoldOnRelease()
                } else if otherModifiers && rightOptionDownAlone {
                    hotkeyLogger.info("Other modifier pressed - canceling HOLD recording")
                    rightOptionDownAlone = false
                    state = .idle
                    endHoldForOtherModifier()
                }
            } else if state == .recordingToggle {
                if holdJustReleased {
                    rightOptionDownAlone = false
                }
            }
            
        case .doubleTap:
            // Double-tap detection is handled in pollDoubleTapMode for consistency.
            // The event tap just tracks modifier state (holdModifierWasPressed is updated above).
            break
        }
        
        return Unmanaged.passUnretained(event)
    }
    
    private func handleTapDisabled(type: CGEventType) {
        let now = Date()
        tapDisableTimestamps.append(now)
        tapDisableTimestamps.removeAll { now.timeIntervalSince($0) > tapDisableWindow }
        tapRecoveryAttempts += 1
        
        let tooManyDisableEvents = tapDisableTimestamps.count >= maxTapDisableEventsBeforeRestart
        let tooManyAttempts = tapRecoveryAttempts >= maxTapRecoveryAttemptsBeforeRestart
        
        if tooManyDisableEvents || tooManyAttempts {
            restartEventTap(reason: "tap disabled repeatedly (\(type.rawValue))")
            return
        }
        
        let delay: TimeInterval = min(0.05 * pow(2.0, Double(max(0, tapRecoveryAttempts - 1))), 0.5)
        hotkeyLogger.warning("Event tap disabled (\(type.rawValue)); re-enabling in \(delay)s (attempt \(self.tapRecoveryAttempts))")
        
        tapRecoveryWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if let tap = self.eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        }
        tapRecoveryWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    
    // MARK: - Carbon Hotkey
    
    private func installHotKeyHandlerIfNeeded() {
        guard hotKeyHandler == nil else { return }
        
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let userData = userData else { return noErr }
                let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(userData).takeUnretainedValue()
                
                var hotKeyID = EventHotKeyID()
                let result = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                
                if result == noErr {
                    if hotKeyID.id == monitor.toggleHotKeyID {
                        monitor.handleToggleHotKeyPressed()
                    } else if hotKeyID.id == monitor.screenshotHotKeyID {
                        monitor.handleScreenshotHotKeyPressed()
                    } else if hotKeyID.id == monitor.fullScreenshotHotKeyID {
                        monitor.handleFullScreenshotHotKeyPressed()
                    } else if hotKeyID.id == monitor.meetingHotKeyID {
                        DispatchQueue.main.async { monitor.onMeetingToggleRequested?() }
                    }
                }
                return noErr
            },
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &hotKeyHandler
        )
        
        if status != noErr {
            hotkeyLogger.error("Failed to install hotkey handler: status=\(status)")
        }
    }
    
    private func registerToggleHotKey() {
        unregisterToggleHotKey()
        
        guard toggleStartKeyCode > 0 else { return }
        
        let carbonModifiers = carbonModifiersFromCGFlags(toggleStartModifiers)
        let hotKeyID = EventHotKeyID(signature: fourCharCode("HSY1"), id: toggleHotKeyID)
        
        let status = RegisterEventHotKey(
            UInt32(toggleStartKeyCode),
            carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &toggleHotKeyRef
        )
        
        if status != noErr {
            hotkeyLogger.error("Failed to register toggle hotkey: keyCode=\(self.toggleStartKeyCode), modifiers=\(self.toggleStartModifiers), status=\(status)")
        } else {
            hotkeyLogger.info("Registered toggle hotkey: keyCode=\(self.toggleStartKeyCode), carbonModifiers=\(carbonModifiers)")
        }
    }
    
    private func unregisterToggleHotKey() {
        if let ref = toggleHotKeyRef {
            UnregisterEventHotKey(ref)
            toggleHotKeyRef = nil
        }
    }
    
    // MARK: - Screenshot Hotkey
    
    private func registerScreenshotHotKey() {
        unregisterScreenshotHotKey()
        
        guard screenshotKeyCode > 0 else { return }
        
        let hotKeyID = EventHotKeyID(signature: fourCharCode("HSY2"), id: screenshotHotKeyID)
        let carbonModifiers = carbonModifiersFromCGFlags(screenshotModifiers)
        
        let status = RegisterEventHotKey(
            screenshotKeyCode,
            carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &screenshotHotKeyRef
        )
        
        if status != noErr {
            hotkeyLogger.error("Failed to register screenshot hotkey: keyCode=\(self.screenshotKeyCode), modifiers=\(self.screenshotModifiers), status=\(status)")
        } else {
            hotkeyLogger.info("Registered screenshot hotkey: keyCode=\(self.screenshotKeyCode), carbonModifiers=\(carbonModifiers)")
        }
    }
    
    private func unregisterScreenshotHotKey() {
        if let ref = screenshotHotKeyRef {
            UnregisterEventHotKey(ref)
            screenshotHotKeyRef = nil
            hotkeyLogger.info("Unregistered screenshot hotkey")
        }
    }

    private func registerFullScreenshotHotKey() {
        unregisterFullScreenshotHotKey()

        guard fullScreenshotKeyCode > 0 else { return }

        let hotKeyID = EventHotKeyID(signature: fourCharCode("HSY3"), id: fullScreenshotHotKeyID)
        let carbonModifiers = carbonModifiersFromCGFlags(fullScreenshotModifiers)

        let status = RegisterEventHotKey(
            fullScreenshotKeyCode,
            carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &fullScreenshotHotKeyRef
        )

        if status != noErr {
            hotkeyLogger.error("Failed to register full-screen screenshot hotkey: keyCode=\(self.fullScreenshotKeyCode), modifiers=\(self.fullScreenshotModifiers), status=\(status)")
        } else {
            hotkeyLogger.info("Registered full-screen screenshot hotkey: keyCode=\(self.fullScreenshotKeyCode), carbonModifiers=\(carbonModifiers)")
        }
    }

    private func unregisterFullScreenshotHotKey() {
        if let ref = fullScreenshotHotKeyRef {
            UnregisterEventHotKey(ref)
            fullScreenshotHotKeyRef = nil
            hotkeyLogger.info("Unregistered full-screen screenshot hotkey")
        }
    }

    // MARK: - Meeting Hotkey

    private func registerMeetingHotKey() {
        unregisterMeetingHotKey()

        guard meetingKeyCode > 0 else { return }

        let hotKeyID = EventHotKeyID(signature: fourCharCode("HSY4"), id: meetingHotKeyID)
        let carbonModifiers = carbonModifiersFromCGFlags(meetingModifiers)

        let status = RegisterEventHotKey(
            meetingKeyCode,
            carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &meetingHotKeyRef
        )

        if status != noErr {
            hotkeyLogger.error("Failed to register meeting hotkey: keyCode=\(self.meetingKeyCode), modifiers=\(self.meetingModifiers), status=\(status)")
        } else {
            hotkeyLogger.info("Registered meeting hotkey: keyCode=\(self.meetingKeyCode), carbonModifiers=\(carbonModifiers)")
        }
    }

    private func unregisterMeetingHotKey() {
        if let ref = meetingHotKeyRef {
            UnregisterEventHotKey(ref)
            meetingHotKeyRef = nil
        }
    }

    private func handleScreenshotHotKeyPressed() {
        // Only trigger if we're currently recording
        guard state == .recordingHold || state == .recordingToggle else {
            hotkeyLogger.info("Screenshot hotkey pressed but not recording - ignoring")
            return
        }

        hotkeyLogger.info("SCREENSHOT HOTKEY - triggering screenshot capture")
        DispatchQueue.main.async { [weak self] in
            self?.onScreenshotRequested?()
        }
    }

    private func handleFullScreenshotHotKeyPressed() {
        // Only trigger if we're currently recording
        guard state == .recordingHold || state == .recordingToggle else {
            hotkeyLogger.info("Full-screen screenshot hotkey pressed but not recording - ignoring")
            return
        }

        hotkeyLogger.info("FULL-SCREEN SCREENSHOT HOTKEY - triggering capture")
        DispatchQueue.main.async { [weak self] in
            self?.onFullScreenshotRequested?()
        }
    }
    
    private func handleToggleHotKeyPressed() {
        if state == .idle {
            hotkeyLogger.info("TOGGLE HOTKEY - starting TOGGLE recording")
            state = .recordingToggle
            DispatchQueue.main.async { [weak self] in
                self?.onRecordingStart?()
            }
            return
        }
        
        if state == .recordingHold {
            hotkeyLogger.info("TOGGLE HOTKEY - converting HOLD to TOGGLE recording")
            state = .recordingToggle
            rightOptionDownAlone = false
            return
        }
        
        if state == .recordingToggle {
            hotkeyLogger.info("TOGGLE HOTKEY - stopping TOGGLE recording")
            state = .idle
            DispatchQueue.main.async { [weak self] in
                self?.onRecordingStop?()
            }
        }
    }
    
    // MARK: - Helpers
    
    private func carbonModifiersFromCGFlags(_ flags: UInt64) -> UInt32 {
        let mask = CGEventFlags.maskCommand.rawValue |
                   CGEventFlags.maskAlternate.rawValue |
                   CGEventFlags.maskShift.rawValue |
                   CGEventFlags.maskControl.rawValue
        let filtered = flags & mask
        
        var carbon: UInt32 = 0
        if (filtered & CGEventFlags.maskCommand.rawValue) != 0 { carbon |= UInt32(cmdKey) }
        if (filtered & CGEventFlags.maskAlternate.rawValue) != 0 { carbon |= UInt32(optionKey) }
        if (filtered & CGEventFlags.maskShift.rawValue) != 0 { carbon |= UInt32(shiftKey) }
        if (filtered & CGEventFlags.maskControl.rawValue) != 0 { carbon |= UInt32(controlKey) }
        return carbon
    }
    
    private func fourCharCode(_ string: String) -> UInt32 {
        string.utf8.reduce(0) { ($0 << 8) + UInt32($1) }
    }
    
    /// Check if a specific modifier key (left OR right) is pressed using device-dependent flag bits.
    /// Unlike the high-level masks (.maskAlternate etc.), these bits distinguish left from right.
    /// Bit values from IOLLEvent.h / IOKit HID.
    private func isModifierKeyPressed(keyCode: Int64, flags: CGEventFlags) -> Bool {
        let raw = flags.rawValue
        switch keyCode {
        case 58: return (raw & 0x0020) != 0  // Left Option
        case 61: return (raw & 0x0040) != 0  // Right Option
        case 55: return (raw & 0x0008) != 0  // Left Command
        case 54: return (raw & 0x0010) != 0  // Right Command
        case 56: return (raw & 0x0002) != 0  // Left Shift
        case 60: return (raw & 0x0004) != 0  // Right Shift
        case 59: return (raw & 0x0001) != 0  // Left Control
        case 62: return (raw & 0x2000) != 0  // Right Control
        default:
            return false
        }
    }
    
    private func hasOtherModifierFlags(_ flags: CGEventFlags, excludingHoldKeyCode keyCode: Int64) -> Bool {
        var others: CGEventFlags = []
        
        if ![54, 55].contains(keyCode) { others.insert(.maskCommand) }
        if ![58, 61].contains(keyCode) { others.insert(.maskAlternate) }
        if ![56, 60].contains(keyCode) { others.insert(.maskShift) }
        if ![59, 62].contains(keyCode) { others.insert(.maskControl) }
        
        return flags.intersection(others).isEmpty == false
    }
    
    private func isHoldKeyDownInSessionState(flags: CGEventFlags) -> Bool {
        switch holdKeyCode {
        case 54, 55, 56, 58, 59, 60, 61, 62:
            // For modifier keys, use device-dependent flag bits from the session flags.
            // CGEventSource.keyState is unreliable for modifiers (reports Right Option as Left),
            // and the high-level masks (.maskAlternate etc.) can't distinguish left from right.
            // The device-dependent bits in the lower 16 bits of the raw flags value are correct.
            return isModifierKeyPressed(keyCode: holdKeyCode, flags: flags)
        default:
            return CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(holdKeyCode))
        }
    }
    
    // MARK: - Permissions
    
    static var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }
    
    static func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        AXIsProcessTrustedWithOptions(options as CFDictionary)
    }
}
