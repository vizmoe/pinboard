import AppKit

/// Abstracts `CGEvent` listen-only tap creation and TCC ListenEvent checks
/// for background trackpad pinch-to-zoom routing so unit tests stay deterministic.
struct PinGestureTapBackend {
    static let eventTapMask: CGEventMask = (1 << 29) | (1 << 30)

    var hasListenAccess: () -> Bool
    var requestListenAccess: () -> Bool
    var createTap: (@escaping (CGEventType, CGEvent) -> Void) -> AnyObject?
    var setEnabled: (AnyObject, Bool) -> Void
    var isEnabled: (AnyObject) -> Bool
    var invalidate: (AnyObject) -> Void

    static let live = PinGestureTapBackend(
        hasListenAccess: { CGPreflightListenEventAccess() },
        requestListenAccess: { CGRequestListenEventAccess() },
        createTap: { handler in
            let box = TapCallbackBox(handler)
            let retainedBox = Unmanaged.passRetained(box)
            let callback: CGEventTapCallBack = { _, type, cgEvent, userInfo in
                if let userInfo {
                    let box = Unmanaged<TapCallbackBox>.fromOpaque(userInfo).takeUnretainedValue()
                    box.handler(type, cgEvent)
                }
                return Unmanaged.passUnretained(cgEvent)
            }
            let userInfo = retainedBox.toOpaque()
            let mask = eventTapMask
            let tap = CGEvent.tapCreate(
                tap: .cghidEventTap,
                place: .tailAppendEventTap,
                options: .listenOnly,
                eventsOfInterest: mask,
                callback: callback,
                userInfo: userInfo
            ) ?? CGEvent.tapCreate(
                tap: .cgAnnotatedSessionEventTap,
                place: .tailAppendEventTap,
                options: .listenOnly,
                eventsOfInterest: mask,
                callback: callback,
                userInfo: userInfo
            ) ?? CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .tailAppendEventTap,
                options: .listenOnly,
                eventsOfInterest: mask,
                callback: callback,
                userInfo: userInfo
            )
            guard let tap,
                  let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
                if let tap { CFMachPortInvalidate(tap) }
                retainedBox.release()
                return nil
            }
            let handle = LiveGestureTapHandle(port: tap, runLoopSource: source, callbackBox: retainedBox)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            guard CGEvent.tapIsEnabled(tap: tap) else {
                handle.invalidate()
                return nil
            }
            return handle
        },
        setEnabled: { handle, enabled in
            guard let handle = handle as? LiveGestureTapHandle else { return }
            CGEvent.tapEnable(tap: handle.port, enable: enabled)
        },
        isEnabled: { handle in
            guard let handle = handle as? LiveGestureTapHandle else { return false }
            return CGEvent.tapIsEnabled(tap: handle.port)
        },
        invalidate: { handle in
            (handle as? LiveGestureTapHandle)?.invalidate()
        }
    )

    private final class TapCallbackBox {
        let handler: (CGEventType, CGEvent) -> Void
        init(_ handler: @escaping (CGEventType, CGEvent) -> Void) { self.handler = handler }
    }

    private final class LiveGestureTapHandle {
        let port: CFMachPort
        let runLoopSource: CFRunLoopSource
        var callbackBox: Unmanaged<TapCallbackBox>?

        init(port: CFMachPort, runLoopSource: CFRunLoopSource, callbackBox: Unmanaged<TapCallbackBox>) {
            self.port = port
            self.runLoopSource = runLoopSource
            self.callbackBox = callbackBox
        }

        deinit { invalidate() }

        func invalidate() {
            guard let box = callbackBox else { return }
            callbackBox = nil
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
            box.release()
        }
    }
}
