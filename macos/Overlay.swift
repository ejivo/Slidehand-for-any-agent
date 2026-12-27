import AppKit
import CoreGraphics
import Foundation

final class FrameView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let blue = NSColor(srgbRed: 0.20, green: 0.61, blue: 1, alpha: 0.55)
        let colors = [blue.cgColor, blue.withAlphaComponent(0).cgColor] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil) else { return }
        let depth: CGFloat = 24
        let strips: [(NSRect, CGPoint, CGPoint)] = [
            (NSRect(x: 0, y: depth, width: depth, height: bounds.height - 2 * depth), .zero, CGPoint(x: depth, y: 0)),
            (NSRect(x: bounds.width - depth, y: depth, width: depth, height: bounds.height - 2 * depth),
             CGPoint(x: bounds.width, y: 0), CGPoint(x: bounds.width - depth, y: 0)),
            (NSRect(x: 0, y: 0, width: bounds.width, height: depth), .zero, CGPoint(x: 0, y: depth)),
            (NSRect(x: 0, y: bounds.height - depth, width: bounds.width, height: depth),
             CGPoint(x: 0, y: bounds.height), CGPoint(x: 0, y: bounds.height - depth))
        ]
        for (rect, start, end) in strips {
            context.saveGState()
            context.clip(to: rect)
            context.drawLinearGradient(gradient, start: start, end: end, options: [])
            context.restoreGState()
        }
    }
}

private func overlayPanel(frame: NSRect, capture: Bool) -> NSPanel {
    let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    panel.sharingType = capture ? .readOnly : .none
    return panel
}

private final class OverlayHost {
    let folder: URL
    var tap: CFMachPort?
    var cursorPanel: NSPanel?
    var panels: [NSPanel] = []
    var lastActivity = Date()
    var lastObservedActivity: Date?

    init(folder: URL) { self.folder = folder }

    func show(_ record: SessionRecord, glow: Bool, capture: Bool) {
        guard record.visible, let screen = NSScreen.main else { return }
        if glow {
            let frame = overlayPanel(frame: screen.frame, capture: capture)
            frame.contentView = FrameView(frame: NSRect(origin: .zero, size: screen.frame.size))
            frame.orderFrontRegardless()
            panels.append(frame)
        }
        let fullTitle = "\(record.name.prefix(60)) 正在使用你的电脑   ·   按 Esc 取消"
        let label = NSTextField(labelWithString: fullTitle)
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        label.textColor = dark ? .white : NSColor(srgbRed: 0.05, green: 0.11, blue: 0.20, alpha: 1)
        label.lineBreakMode = .byTruncatingTail
        let width = min(label.fittingSize.width + 34, screen.visibleFrame.width - 32)
        let frame = NSRect(x: screen.visibleFrame.midX - width / 2,
                           y: screen.visibleFrame.maxY - 48, width: width, height: 38)
        let banner = overlayPanel(frame: frame, capture: capture)
        let background = NSView(frame: NSRect(origin: .zero, size: frame.size))
        background.wantsLayer = true
        background.layer?.backgroundColor = (dark
            ? NSColor(srgbRed: 0.08, green: 0.31, blue: 0.58, alpha: 0.97)
            : NSColor(srgbRed: 0.35, green: 0.71, blue: 1, alpha: 0.97)).cgColor
        background.layer?.cornerRadius = 12
        label.frame = NSRect(x: 17, y: 10, width: width - 34, height: 20)
        background.addSubview(label)
        banner.contentView = background
        banner.orderFrontRegardless()
        panels.append(banner)
        if record.cursorMarker {
            let marker = overlayPanel(frame: NSRect(x: 0, y: 0, width: 18, height: 18), capture: capture)
            let view = NSView(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
            view.wantsLayer = true
            view.layer?.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.78).cgColor
            view.layer?.cornerRadius = 9
            view.layer?.borderColor = NSColor.white.cgColor
            view.layer?.borderWidth = 1
            marker.contentView = view
            marker.orderFrontRegardless()
            cursorPanel = marker
        }
    }

    func tick() {
        let shouldStop = exists("stop", folder) || exists("cancel", folder)
        let activity = folder.appendingPathComponent("activity")
        if let attributes = try? fileManager.attributesOfItem(atPath: activity.path),
           let date = attributes[.modificationDate] as? Date, date != lastObservedActivity {
            lastObservedActivity = date
            lastActivity = Date()
        }
        let ending = shouldStop || Date().timeIntervalSince(lastActivity) >= 600
        if ending { try? mark("stop", in: folder) }
        try? maintainHeldKeys(in: folder, stopping: ending)
        if ending {
            panels.forEach { $0.orderOut(nil) }
            cursorPanel?.orderOut(nil)
            do {
                try withDesktopLock { try clearSnapshots(in: folder) }
            } catch {
                return
            }
            NSApp.stop(nil)
            if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                              timestamp: 0, windowNumber: 0, context: nil,
                                              subtype: 0, data1: 0, data2: 0) {
                NSApp.postEvent(event, atStart: true)
            }
            return
        }
        if let marker = cursorPanel {
            let location = NSEvent.mouseLocation
            marker.setFrameOrigin(NSPoint(x: location.x + 11, y: location.y - 21))
        }
    }
}

func runOverlay(_ options: [String: String]) throws {
    guard let record = try readSession(), record.id == options["session-id"] else {
        throw CommandError("No matching session for the desktop host.")
    }
    let config = try storedConfig()
    let folder = sessionFolder(record)
    defer { try? mark("exited", in: folder) }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let host = OverlayHost(folder: folder)
    defer { try? maintainHeldKeys(in: folder, stopping: true, wait: true) }
    let opaque = Unmanaged.passUnretained(host).toOpaque()
    let events = CGEventMask(1) << CGEventType.keyDown.rawValue
    guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                      options: .listenOnly, eventsOfInterest: events,
                                      callback: { _, type, event, data in
        guard let data else { return Unmanaged.passUnretained(event) }
        let host = Unmanaged<OverlayHost>.fromOpaque(data).takeUnretainedValue()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = host.tap { CGEvent.tapEnable(tap: tap, enable: true) }
        } else if type == .keyDown && event.getIntegerValueField(.keyboardEventKeycode) == 53
                    && event.getIntegerValueField(.eventSourceUserData) != syntheticInputTag {
            try? mark("cancel", in: host.folder)
        }
        return Unmanaged.passUnretained(event)
    }, userInfo: opaque), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
        throw CommandError("Unable to listen for Esc. Grant Input Monitoring to acu-mac.")
    }
    host.tap = tap
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    defer {
        CGEvent.tapEnable(tap: tap, enable: false)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
    }
    host.show(record, glow: config.edgeGlow, capture: config.captureOverlay ?? false)
    let timer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { _ in host.tick() }
    defer { timer.invalidate() }
    try mark("ready", in: folder)
    app.run()
}

