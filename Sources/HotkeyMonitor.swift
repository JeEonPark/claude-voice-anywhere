import CoreGraphics
import Foundation
import os

/// Raw input events the push-to-talk logic cares about.
enum HotkeyEvent {
    /// The hotkey went down. `alone` is false if other modifiers were held.
    case hotkeyDown(alone: Bool)
    case hotkeyUp
    /// Any other key, modifier or mouse button while the tap is running.
    case otherInput
}

/// Watches global keyboard input with a CGEventTap and reports hotkey
/// down/up transitions. All callbacks run on the main thread.
///
/// Modifier hotkeys use a listen-only tap (needs Input Monitoring). Regular
/// keys use an active tap so the key press can be swallowed instead of being
/// typed into the focused app (needs Accessibility). The optional mouse chord
/// (two extra mouse buttons together) also needs the active tap.
final class HotkeyMonitor {
    let hotkey: Hotkey
    let mouseChordEnabled: Bool
    var onEvent: ((HotkeyEvent) -> Void)?

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private(set) var isHotkeyDown = false

    private var chord = MouseChord()
    private var heldPress: CGEvent?
    private var chordTimer: DispatchWorkItem?
    /// Marks events this app posts itself, so the tap lets them through.
    private static let replayMarker: Int64 = 0x4356_4143
    private let log = Logger(subsystem: "local.ClaudeVoiceAnywhere", category: "input")

    var isRunning: Bool { tap != nil }

    init(hotkey: Hotkey, mouseChordEnabled: Bool) {
        self.hotkey = hotkey
        self.mouseChordEnabled = mouseChordEnabled
    }

    deinit {
        stop()
    }

    /// Creates and enables the event tap. Returns false when macOS refuses it,
    /// which almost always means the permission has not been granted yet.
    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }

        var mask: CGEventMask = 0
        for type: CGEventType in [
            .flagsChanged, .keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown, .otherMouseUp,
        ] {
            mask |= CGEventMask(1) << CGEventMask(type.rawValue)
        }

        let options: CGEventTapOptions = hotkey.isModifier && !mouseChordEnabled ? .listenOnly : .defaultTap
        guard
            let newTap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: options,
                eventsOfInterest: mask,
                callback: hotkeyTapCallback,
                userInfo: Unmanaged.passUnretained(self).toOpaque())
        else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)
        tap = newTap
        runLoopSource = source
        return true
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        tap = nil
        runLoopSource = nil
        isHotkeyDown = false
        apply(chord.windowExpired())  // do not lose a press that is held back
        chord = MouseChord()
    }

    // MARK: - Press state (hotkey and mouse chord together)

    /// The hotkey and the mouse chord share one press: it starts with the
    /// first of them and ends when neither is held.
    private func hotkeyChanged(down: Bool, alone: Bool) {
        isHotkeyDown = down
        guard !chord.isActive else { return }
        onEvent?(down ? .hotkeyDown(alone: alone) : .hotkeyUp)
    }

    private static func noModifiersHeld(_ flags: CGEventFlags) -> Bool {
        flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand]).isEmpty
    }

    // MARK: - Mouse chord

    private func handleExtraButton(_ button: Int, down: Bool, event: CGEvent) -> Unmanaged<CGEvent>? {
        let decision = down ? chord.down(button) : chord.up(button)
        if down {
            log.notice("Extra mouse button \(button) down")
            if chord.pending == button {
                heldPress = event.copy()
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.apply(self.chord.windowExpired())
                }
                chordTimer = work
                DispatchQueue.main.asyncAfter(deadline: .now() + MouseChord.window, execute: work)
            }
            // On its own this is ordinary input; as part of a chord it is not.
            if decision.change == .none { onEvent?(.otherInput) }
        }
        apply(decision, event: event)
        return decision.pass ? Unmanaged.passUnretained(event) : nil
    }

    private func apply(_ decision: MouseChord.Decision, event: CGEvent? = nil) {
        if chord.pending == nil {
            chordTimer?.cancel()
            chordTimer = nil
        }
        switch decision.replay {
        case .none:
            break
        case .down:
            post(heldPress)
        case .downAndUp:
            post(heldPress)
            post(event?.copy())
        }
        if chord.pending == nil { heldPress = nil }

        guard decision.change != .none, !isHotkeyDown else { return }
        let alone = event.map { Self.noModifiersHeld($0.flags) } ?? true
        onEvent?(decision.change == .began ? .hotkeyDown(alone: alone) : .hotkeyUp)
    }

    private func post(_ event: CGEvent?) {
        event?.setIntegerValueField(.eventSourceUserData, value: Self.replayMarker)
        event?.post(tap: .cgSessionEventTap)
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS disables slow taps; turn it back on. If the key-up was
            // missed while disabled, recover from the physical key state.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            if isHotkeyDown,
                !CGEventSource.keyState(.hidSystemState, key: hotkey.keyCode)
            {
                hotkeyChanged(down: false, alone: true)
            }
            for button in chord.heldButtons {
                guard let cgButton = CGMouseButton(rawValue: UInt32(button)),
                    !CGEventSource.buttonState(.hidSystemState, button: cgButton)
                else { continue }
                apply(chord.up(button))
            }
            return Unmanaged.passUnretained(event)

        case .flagsChanged:
            let keyCode = CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            if case .modifier(let deviceMask, let genericFlag) = hotkey.kind, keyCode == hotkey.keyCode {
                let flags = event.flags
                let down = (flags.rawValue & deviceMask) != 0
                if down, !isHotkeyDown {
                    hotkeyChanged(
                        down: true, alone: Self.isAlone(flags, deviceMask: deviceMask, genericFlag: genericFlag))
                } else if !down, isHotkeyDown {
                    hotkeyChanged(down: false, alone: true)
                }
            } else {
                onEvent?(.otherInput)
            }
            return Unmanaged.passUnretained(event)

        case .keyDown:
            let keyCode = CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            if !hotkey.isModifier, keyCode == hotkey.keyCode {
                let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                if !isRepeat, !isHotkeyDown {
                    hotkeyChanged(down: true, alone: Self.noModifiersHeld(event.flags))
                }
                return nil  // Swallow the hotkey so it is not typed.
            }
            onEvent?(.otherInput)
            return Unmanaged.passUnretained(event)

        case .keyUp:
            let keyCode = CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            if !hotkey.isModifier, keyCode == hotkey.keyCode {
                if isHotkeyDown { hotkeyChanged(down: false, alone: true) }
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .otherMouseDown, .otherMouseUp:
            if event.getIntegerValueField(.eventSourceUserData) == Self.replayMarker {
                return Unmanaged.passUnretained(event)
            }
            let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            if mouseChordEnabled, button >= MouseChord.firstExtraButton {
                return handleExtraButton(button, down: type == .otherMouseDown, event: event)
            }
            if type == .otherMouseDown { onEvent?(.otherInput) }
            return Unmanaged.passUnretained(event)

        case .leftMouseDown, .rightMouseDown:
            onEvent?(.otherInput)
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// True if no modifier other than the hotkey itself is held.
    private static func isAlone(_ flags: CGEventFlags, deviceMask: UInt64, genericFlag: CGEventFlags) -> Bool {
        let otherDeviceBits = flags.rawValue & Hotkey.allDeviceModifierBits & ~deviceMask
        var otherGeneric = flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn])
        otherGeneric.remove(genericFlag)
        return otherDeviceBits == 0 && otherGeneric.isEmpty
    }
}

/// C callback for the event tap; forwards to the HotkeyMonitor in `userInfo`.
private func hotkeyTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()
    return monitor.handle(type: type, event: event)
}
