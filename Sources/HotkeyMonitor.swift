import CoreGraphics
import Foundation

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
/// typed into the focused app (needs Accessibility).
final class HotkeyMonitor {
    let hotkey: Hotkey
    var onEvent: ((HotkeyEvent) -> Void)?

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private(set) var isHotkeyDown = false

    var isRunning: Bool { tap != nil }
    var needsAccessibility: Bool { !hotkey.isModifier }

    init(hotkey: Hotkey) {
        self.hotkey = hotkey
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
            .flagsChanged, .keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown,
        ] {
            mask |= CGEventMask(1) << CGEventMask(type.rawValue)
        }

        let options: CGEventTapOptions = hotkey.isModifier ? .listenOnly : .defaultTap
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
                isHotkeyDown = false
                onEvent?(.hotkeyUp)
            }
            return Unmanaged.passUnretained(event)

        case .flagsChanged:
            let keyCode = CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            if case .modifier(let deviceMask, let genericFlag) = hotkey.kind, keyCode == hotkey.keyCode {
                let flags = event.flags
                let down = (flags.rawValue & deviceMask) != 0
                if down, !isHotkeyDown {
                    isHotkeyDown = true
                    onEvent?(.hotkeyDown(alone: Self.isAlone(flags, deviceMask: deviceMask, genericFlag: genericFlag)))
                } else if !down, isHotkeyDown {
                    isHotkeyDown = false
                    onEvent?(.hotkeyUp)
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
                    isHotkeyDown = true
                    let held = event.flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand])
                    onEvent?(.hotkeyDown(alone: held.isEmpty))
                }
                return nil  // Swallow the hotkey so it is not typed.
            }
            onEvent?(.otherInput)
            return Unmanaged.passUnretained(event)

        case .keyUp:
            let keyCode = CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            if !hotkey.isModifier, keyCode == hotkey.keyCode {
                if isHotkeyDown {
                    isHotkeyDown = false
                    onEvent?(.hotkeyUp)
                }
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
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
