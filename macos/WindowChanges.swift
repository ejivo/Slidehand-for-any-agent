import ApplicationServices
import Foundation

// AX notifications only shorten the wait. The caller always reads the window again.
final class WindowChanges {
    private var observer: AXObserver?
    private var pending = false

    init(_ window: Window) {
        guard AXIsProcessTrusted() else { return }
        var handle: AXObserver?
        let status = AXObserverCreate(window.pid, { _, _, _, context in
            guard let context else { return }
            Unmanaged<WindowChanges>.fromOpaque(context).takeUnretainedValue().pending = true
        }, &handle)
        guard status == .success, let handle else { return }
        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        let context = Unmanaged.passUnretained(self).toOpaque()
        for event in ["AXValueChanged", "AXTitleChanged", "AXFocusedUIElementChanged",
                      "AXLayoutChanged", "AXWindowCreated"] {
            _ = AXObserverAddNotification(handle, app, event as CFString, context)
        }
        observer = handle
        CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(handle), .defaultMode)
    }

    func wait(until limit: Date) {
        let end = min(limit, Date().addingTimeInterval(0.1))
        if observer == nil { Thread.sleep(until: end); return }
        while !pending && end.timeIntervalSinceNow > 0 {
            let duration = max(0, end.timeIntervalSinceNow)
            if CFRunLoopRunInMode(.defaultMode, duration, true) != .handledSource { break }
        }
        if pending {
            pending = false
            Thread.sleep(forTimeInterval: max(0, min(0.016, end.timeIntervalSinceNow)))
        }
    }

    deinit {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
    }
}
