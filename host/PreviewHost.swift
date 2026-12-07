// The live preview app swiftpane builds for macOS SwiftUI: compiled together with the generated
// previews file (and linked with the user's module), then run in the terminal pane.
//
// It hosts the preview in an offscreen window, draws frames into the pane with kitty graphics,
// and turns terminal mouse and key input into real AppKit events, so the preview is interactive.
// Agents drive it through the control FIFO and read frame.png / ui.txt from SWIFTPANE_DIR.
import AppKit
import SwiftUI

struct SwiftpanePreview {
    let name: String
    let make: @MainActor () -> AnyView
}

/// The same helper the #Preview macro uses, so preview bodies type-check the way they do in Xcode.
func swiftpaneBuild(@ViewBuilder body: () -> any View) -> any View { body() }

@_cdecl("swiftpane_main")
func swiftpaneMain(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32 {
    MainActor.assumeIsolated {
        Host.shared.start()
        NSApplication.shared.run()
    }
    return 0
}

/// The preview as a window floating on the pane, with the terminal's own background around it.
struct Stage: View {
    let preview: AnyView
    let inset: CGFloat
    let window: WindowSize
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        preview
            .frame(width: window.width, height: window.height)
            .background(Color(nsColor: .windowBackgroundColor))
            .onGeometryChange(for: CGSize.self, of: \.size) { Host.shared.content = $0; Host.shared.saveState() }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
            .padding(inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The size the preview's window opens at, the way a Mac app sizes its first window: the view's
/// ideal size, at least 320 × 240 along a side that stretches, and never bigger than the pane.
/// A view with no ideal size (a split view) fills the pane; one with a fixed size keeps it.
@Observable final class WindowSize {
    var width: CGFloat?  // nil: the view's own size along that side
    var height: CGFloat?
    @ObservationIgnored var ideal = CGSize.zero
    @ObservationIgnored var stretches = (width: false, height: false)

    @MainActor func measure(_ preview: AnyView, room: CGSize) {
        let probe = NSHostingController(rootView: preview)
        ideal = probe.view.intrinsicContentSize
        let offered = probe.sizeThatFits(in: room)
        stretches = (offered.width >= room.width - 1, offered.height >= room.height - 1)
        fit(room)
    }

    func fit(_ room: CGSize) {
        func side(_ ideal: CGFloat, _ stretches: Bool, _ room: CGFloat, _ least: CGFloat) -> CGFloat? {
            ideal <= 0 ? room : stretches ? min(room, max(ideal, least)) : nil
        }
        width = side(ideal.width, stretches.width, room.width, 320)
        height = side(ideal.height, stretches.height, room.height, 240)
    }
}

/// Never really frontmost (that would steal focus from the terminal), but drawn as if it were:
/// otherwise accent colors, prominent buttons and focus rings render in their inactive grey.
final class OffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

@MainActor final class Host {
    static let shared = Host()

    let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SWIFTPANE_DIR"] ?? NSTemporaryDirectory())
    var index = Int(ProcessInfo.processInfo.environment["SWIFTPANE_INDEX"] ?? "0") ?? 0
    var dark = ProcessInfo.processInfo.environment["SWIFTPANE_DARK"] == "1"
    let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 800, height: 600),
                                 styleMask: [.borderless], backing: .buffered, defer: false)
    var cols = 80, rows = 24, cell = CGSize(width: 8, height: 16)
    var lastBitmap = Data(), imageID = 1, frames = 0
    var pressed: NSEvent.EventType?, lastClick = (time: 0.0, point: CGPoint.zero, count: 0)
    var input = [UInt8]()
    var hotUntil = Date.distantFuture  // capture at full rate until the first frames settle
    var content = CGSize.zero          // the preview's own size, without the stage around it
    var building = false               // swiftpane is rebuilding after a save
    let windowSize = WindowSize()
    var inset: CGFloat { 2 * cell.width }  // lines the window's edges up with the header text
    var room: CGSize { CGSize(width: hosting.bounds.width - 2 * inset, height: hosting.bounds.height - 2 * inset) }
    var sources: [DispatchSourceProtocol] = []

    func start() {
        NSApplication.shared.setActivationPolicy(.accessory)  // no Dock icon, never takes focus from the terminal
        // What assistive apps set: SwiftUI only builds its accessibility tree (for ui.txt) once it's on.
        NSApplication.shared.perform(Selector(("accessibilitySetValue:forAttribute:")), with: true, with: "AXEnhancedUserInterface")
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear  // the stage leaves the pane's background showing
        window.isOpaque = false
        window.hasShadow = false
        tcflush(STDIN_FILENO, TCIFLUSH)  // drop clicks that arrived while we were being rebuilt
        var t = termios()
        tcgetattr(STDIN_FILENO, &t)
        t.c_lflag &= ~tcflag_t(ICANON | ECHO)
        tcsetattr(STDIN_FILENO, TCSANOW, &t)
        put("\u{1b}[?25l\u{1b}[?1002h\u{1b}[?1006h\u{1b}[?1016h")  // button + drag mouse events, SGR pixel coordinates
        atexit { put("\u{1b}[?1002l\u{1b}[?1006l\u{1b}[?1016l") }
        for sig in [SIGINT, SIGTERM, SIGHUP] { signal(sig) { _ in exit(0) } }

        put("\u{1b}[2J")  // clear the build messages: text would show through the canvas
        listen(fd: STDIN_FILENO) { self.terminalInput($0) }
        openControlFIFO()
        let resize = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: .main)
        signal(SIGWINCH, SIG_IGN)
        resize.setEventHandler {
            MainActor.assumeIsolated {
                put("\u{1b}[2J")  // text left on screen would show through the canvas
                self.layout(); self.windowSize.fit(self.room); self.redraw(force: true)
            }
        }
        resize.resume(); sources.append(resize)

        show()
        // 20 fps while something changes (input, a command, animation), 2 fps once it has been still for 1.5 s.
        // ponytail: still polls and compares pixels; a dirty signal from Core Animation would idle at zero.
        var tick = 0
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated {
                tick += 1
                if Date() < self.hotUntil || tick % 10 == 0 { self.redraw() }
            }
        }
    }

    // MARK: Preview window

    func show() {
        guard !swiftpanePreviews.isEmpty else { return put(headerRow("\u{1b}[1mNo #Preview in this file", "", cols: cols)) }
        index = (index % swiftpanePreviews.count + swiftpanePreviews.count) % swiftpanePreviews.count
        layout()  // first: the stage's inset follows the cell size
        let hostingView = NSHostingView(rootView: AnyView(EmptyView()))
        hostingView.sizingOptions = []  // the pane sets the size; otherwise the window shrinks to fit the content
        window.contentView = hostingView
        windowSize.measure(swiftpanePreviews[index].make(), room: room)
        hostingView.rootView = AnyView(Stage(preview: swiftpanePreviews[index].make(), inset: inset, window: windowSize)
            .environment(\.controlActiveState, .key))
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.orderFrontRegardless()
        window.makeKey()
        saveState()
        redraw(force: true)
    }

    /// Light/dark without rebuilding the view, so the preview keeps its state.
    func applyAppearance() {
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        saveState()
        redraw(force: true)
    }

    /// Sizes the window to the pane, below the header row, one point per terminal pixel.
    func layout() {
        var ws = winsize()
        if ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) != 0 || ws.ws_col == 0 {
            // Not in a pane (an agent running it in the background): an 800 × 592 window.
            ws = winsize(ws_row: 38, ws_col: 100, ws_xpixel: 800, ws_ypixel: 608)
        }
        cols = max(1, Int(ws.ws_col)); rows = max(2, Int(ws.ws_row))
        if ws.ws_xpixel > 0 && ws.ws_ypixel > 0 {
            cell = CGSize(width: Double(ws.ws_xpixel) / Double(cols), height: Double(ws.ws_ypixel) / Double(rows))
        }
        window.setContentSize(CGSize(width: Double(cols) * cell.width, height: Double(rows - 1) * cell.height))
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
    }

    var hosting: NSView { window.contentView! }

    // MARK: Frames

    /// CGWindowListCreateImage reads the window server's composited copy of our own window, so
    /// sidebars, materials and vibrancy look right (cacheDisplay draws them black), with no
    /// permission prompt. New SDKs mark it unavailable, so look it up at run time.
    typealias WindowImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    let windowImage = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage")  // RTLD_DEFAULT
        .map { unsafeBitCast($0, to: WindowImage.self) }

    func capture() -> NSBitmapImageRep? {
        let view = hosting
        view.layoutSubtreeIfNeeded()
        guard view.bounds.width > 0 else { return nil }
        // .optionIncludingWindow, and .boundsIgnoreFraming | .bestResolution (Retina pixels)
        if let image = windowImage?(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0 | 1 << 3)?.takeRetainedValue() {
            return NSBitmapImageRep(cgImage: image)
        }
        let scale = 2.0
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale), pixelsHigh: Int(view.bounds.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    func redraw(force: Bool = false) {
        guard let rep = capture(), let pixels = rep.bitmapData else { return }
        let bitmap = Data(bytes: pixels, count: rep.bytesPerRow * rep.pixelsHigh)
        guard force || bitmap != lastBitmap, let png = rep.representation(using: .png, properties: [:]) else { return }
        lastBitmap = bitmap
        frames += 1
        hotUntil = Date().addingTimeInterval(1.5)
        draw(png)
        try? png.write(to: dir.appendingPathComponent("frame.png"), options: .atomic)
        try? accessibilityDump().write(to: dir.appendingPathComponent("ui.txt"), atomically: true, encoding: .utf8)
    }

    /// Places the new frame over the old one (same placement id), then frees the old image: no flicker.
    func draw(_ png: Data) {
        let old = imageID
        imageID = old == 1 ? 2 : 1
        var out = "\u{1b}[2;1H"
        let b64 = Array(png.base64EncodedString().utf8)
        for start in stride(from: 0, to: b64.count, by: 4096) {
            let more = start + 4096 < b64.count ? 1 : 0
            let head = start == 0 ? "a=T,f=100,i=\(imageID),p=1,c=\(cols),r=\(rows - 1),C=1,q=2," : ""
            out += "\u{1b}_G\(head)m=\(more);" + String(decoding: b64[start..<min(start + 4096, b64.count)], as: UTF8.self) + "\u{1b}\\"
        }
        out += "\u{1b}_Ga=d,d=I,i=\(old),q=2\u{1b}\\"
        put(out + header())
    }

    /// The previews as tabs, the current one bold; then its size and the keys, or the rebuild.
    func header() -> String {
        let tabs = swiftpanePreviews.enumerated()
            .map { i, p in (i == index ? "\u{1b}[1m" : "\u{1b}[2m") + p.name + "\u{1b}[22m" }.joined(separator: "   ")
        if building { return headerRow(tabs, "\u{1b}[22;33m●\u{1b}[39m Rebuilding", cols: cols) }
        let keys = (swiftpanePreviews.count > 1 ? ["⌃N ⌃P preview"] : []) + ["⌃D \(dark ? "light" : "dark")"]
        return headerRow(tabs, (["\(Int(content.width)) × \(Int(content.height))"] + keys).joined(separator: "     "), cols: cols)
    }

    func saveState() {
        let state: [String: Any] = ["preview": index, "previews": swiftpanePreviews.map(\.name), "dark": dark,
                                    "size": [content.width, content.height]]
        try? JSONSerialization.data(withJSONObject: state, options: .prettyPrinted)
            .write(to: dir.appendingPathComponent("state.json"))
    }

    /// One line per accessibility element: role, label/value, and its frame in preview points (top-left origin).
    /// SwiftUI's nodes only answer through Objective-C dispatch, so ask with selectors.
    func accessibilityDump() -> String {
        func ask(_ e: NSObject, _ sel: Selector) -> AnyObject? {
            e.responds(to: sel) ? e.perform(sel)?.takeUnretainedValue() : nil
        }
        var lines: [String] = []
        func walk(_ element: Any, depth: Int) {
            guard let e = element as? NSObject, depth < 40 else { return }
            let role = (ask(e, #selector(NSAccessibilityProtocol.accessibilityRole)) as? String ?? "?")
                .replacingOccurrences(of: "AX", with: "")
            let text = [#selector(NSAccessibilityProtocol.accessibilityLabel), #selector(NSAccessibilityProtocol.accessibilityTitle),
                        #selector(NSAccessibilityProtocol.accessibilityValue)]
                .compactMap { ask(e, $0).map { "\($0)" } }.filter { !$0.isEmpty }
            if let screen = (e as? NSAccessibilityElementProtocol)?.accessibilityFrame(), screen.width > 0, depth > 0 {
                let r = window.convertFromScreen(screen)
                lines.append(String(repeating: "  ", count: depth - 1) + "\(role) \"\(text.joined(separator: " = "))\""
                    + " x=\(Int(r.minX)) y=\(Int(hosting.bounds.height - r.maxY)) w=\(Int(r.width)) h=\(Int(r.height))")
            }
            for child in ask(e, #selector(NSAccessibilityProtocol.accessibilityChildren)) as? [Any] ?? [] {
                walk(child, depth: depth + 1)
            }
        }
        walk(hosting, depth: 0)
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Input from the terminal

    func terminalInput(_ bytes: [UInt8]) {
        hotUntil = Date().addingTimeInterval(1.5)
        input += bytes
        while !input.isEmpty {
            if input[0] == 0x1b, input.count >= 3, input[1] == UInt8(ascii: "["), input[2] == UInt8(ascii: "<") {
                guard let end = input.firstIndex(where: { $0 == UInt8(ascii: "M") || $0 == UInt8(ascii: "m") }) else { return }
                let fields = String(decoding: input[3..<end], as: UTF8.self).split(separator: ";").compactMap { Int($0) }
                let release = input[end] == UInt8(ascii: "m")
                input.removeFirst(end + 1)
                if fields.count == 3 {
                    // The image starts one row down; pixel coordinates are 1-based.
                    mouse(code: fields[0], at: CGPoint(x: Double(fields[1] - 1), y: Double(fields[2] - 1) - cell.height), release: release)
                }
            } else if input[0] == 0x1b, input.count >= 3, input[1] == UInt8(ascii: "[") {
                guard let end = input[2...].firstIndex(where: { (0x40...0x7e).contains($0) }) else { return }
                let seq = String(decoding: input[2...end], as: UTF8.self)
                input.removeFirst(end + 1)
                switch seq {
                case "A": specialKey(NSUpArrowFunctionKey, code: 126)
                case "B": specialKey(NSDownArrowFunctionKey, code: 125)
                case "C": specialKey(NSRightArrowFunctionKey, code: 124)
                case "D": specialKey(NSLeftArrowFunctionKey, code: 123)
                case "H": specialKey(NSHomeFunctionKey, code: 115)
                case "F": specialKey(NSEndFunctionKey, code: 119)
                case "3~": specialKey(NSDeleteFunctionKey, code: 117)
                default: break  // focus reports and anything else we don't map
                }
            } else {
                let byte = input.removeFirst()
                switch byte {
                case 0x0e: index += 1; show()                    // ^N
                case 0x10: index -= 1; show()                    // ^P
                case 0x04: dark.toggle(); applyAppearance()     // ^D
                case 0x0d: key("\r", code: 36)
                case 0x09: key("\t", code: 48)
                case 0x7f, 0x08: key("\u{7f}", code: 51)
                case 0x1b: key("\u{1b}", code: 53)
                case 0x20...0x7e, 0x80...:
                    // A UTF-8 character: gather its continuation bytes.
                    var char = [byte]
                    while let next = input.first, next & 0xC0 == 0x80 { char.append(input.removeFirst()) }
                    key(String(decoding: char, as: UTF8.self), code: 0)
                default: break
                }
            }
        }
    }

    func mouse(code: Int, at p: CGPoint, release: Bool) {
        var mods: NSEvent.ModifierFlags = []
        if code & 4 != 0 { mods.insert(.shift) }
        if code & 8 != 0 { mods.insert(.option) }
        if code & 16 != 0 { mods.insert(.control) }
        if code & 64 != 0 {
            let step = 24.0
            let (dx, dy) = [(0.0, step), (0.0, -step), (step, 0.0), (-step, 0.0)][code & 3]
            return scroll(at: p, dx: dx, dy: dy)
        }
        let button = code & 3
        if code & 32 != 0 {  // motion while a button is held
            if pressed != nil { send(pressed == .leftMouseDown ? .leftMouseDragged : .rightMouseDragged, at: p, mods: mods) }
        } else if release {
            if let down = pressed { send(down == .leftMouseDown ? .leftMouseUp : .rightMouseUp, at: p, mods: mods) }
            pressed = nil
        } else if button != 3 {
            pressed = button == 2 ? .rightMouseDown : .leftMouseDown
            send(pressed!, at: p, mods: mods)
        }
    }

    // MARK: Synthesized AppKit events (points from the preview's top-left)

    func send(_ type: NSEvent.EventType, at p: CGPoint, mods: NSEvent.ModifierFlags = []) {
        let now = ProcessInfo.processInfo.systemUptime
        if type == .leftMouseDown || type == .rightMouseDown {
            let near = abs(p.x - lastClick.point.x) < 5 && abs(p.y - lastClick.point.y) < 5
            lastClick = (now, p, near && now - lastClick.time < NSEvent.doubleClickInterval ? lastClick.count + 1 : 1)
        }
        let location = CGPoint(x: p.x, y: hosting.bounds.height - p.y)  // AppKit's origin is bottom-left
        if type == .leftMouseDown, let table = view(at: location, as: NSTableView.self) {
            // Tables track the real cursor, which is never over this window: pick the row ourselves.
            // SwiftUI List and Table are NSTableViews, and their selection bindings follow this.
            let row = table.row(at: table.convert(location, from: nil))
            if row >= 0 {
                table.selectRowIndexes([row], byExtendingSelection: mods.contains(.command))
                if lastClick.count == 2, let action = table.doubleAction { NSApp.sendAction(action, to: table.target, from: table) }
            }
        }
        let down = [.leftMouseDown, .rightMouseDown, .leftMouseDragged, .rightMouseDragged].contains(type)
        guard let e = NSEvent.mouseEvent(with: type, location: location, modifierFlags: mods, timestamp: now,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                         clickCount: lastClick.count, pressure: down ? 1 : 0) else { return }
        // Through the queue, like a real click: tables and sliders track the mouse by pulling the
        // next events off it, and read NSApp.currentEvent. (Keys go straight to the window instead:
        // NSApp routes queued keys to its key window, which a background app doesn't have.)
        NSApp.postEvent(e, atStart: false)
    }

    /// The innermost view of a type under a point in window coordinates.
    func view<T: NSView>(at location: CGPoint, as: T.Type) -> T? {
        var view = hosting.superview?.hitTest(location)  // the frame view's coordinates are the window's
        while let v = view, !(v is T) { view = v.superview }
        return view as? T
    }

    /// AppKit has no factory for scroll events, so make one with CoreGraphics and hand it to the scroll view under p.
    func scroll(at p: CGPoint, dx: Double, dy: Double) {
        guard let scrollView = view(at: CGPoint(x: p.x, y: hosting.bounds.height - p.y), as: NSScrollView.self),
              let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0),
              let e = NSEvent(cgEvent: cg) else { return }
        scrollView.scrollWheel(with: e)
    }

    func key(_ chars: String, code: UInt16, mods: NSEvent.ModifierFlags = []) {
        let now = ProcessInfo.processInfo.systemUptime
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: now,
                                        windowNumber: window.windowNumber, context: nil, characters: chars,
                                        charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                window.sendEvent(e)
            }
        }
    }

    func specialKey(_ function: Int, code: UInt16) {
        key(String(UnicodeScalar(UInt16(function)).map(Character.init) ?? " "), code: code, mods: [.function, .numericPad])
    }

    // MARK: Control FIFO for agents: one command per line

    func openControlFIFO() {
        let path = dir.appendingPathComponent("control").path
        unlink(path)
        mkfifo(path, 0o600)
        let fd = open(path, O_RDWR | O_NONBLOCK)  // read-write so the FIFO never reports EOF
        guard fd >= 0 else { return }
        var pending = ""
        listen(fd: fd) { bytes in
            pending += String(decoding: bytes, as: UTF8.self)
            while let nl = pending.firstIndex(of: "\n") {
                let line = String(pending[..<nl]); pending.removeSubrange(...nl)
                self.command(line.split(separator: " ", maxSplits: 1).map(String.init))
            }
        }
    }

    /// click X Y · drag X1 Y1 X2 Y2 · scroll X Y DY · type TEXT · key return|tab|escape|delete|up|down|left|right
    /// preview N · dark on|off   (points from the preview's top-left, as in ui.txt)
    func command(_ parts: [String]) {
        hotUntil = Date().addingTimeInterval(1.5)
        let verb = parts.first ?? "", rest = parts.count > 1 ? parts[1] : ""
        let n = rest.split(separator: " ").compactMap { Double($0) }
        switch verb {
        case "click" where n.count >= 2:
            send(.leftMouseDown, at: CGPoint(x: n[0], y: n[1])); send(.leftMouseUp, at: CGPoint(x: n[0], y: n[1]))
        case "drag" where n.count >= 4:
            send(.leftMouseDown, at: CGPoint(x: n[0], y: n[1]))
            for i in 1...10 {
                let t = Double(i) / 10
                send(.leftMouseDragged, at: CGPoint(x: n[0] + (n[2] - n[0]) * t, y: n[1] + (n[3] - n[1]) * t))
            }
            send(.leftMouseUp, at: CGPoint(x: n[2], y: n[3]))
        case "scroll" where n.count >= 3: scroll(at: CGPoint(x: n[0], y: n[1]), dx: 0, dy: n[2])
        case "type": rest.forEach { key(String($0), code: 0) }
        case "key":
            switch rest {
            case "return": key("\r", code: 36)
            case "tab": key("\t", code: 48)
            case "escape": key("\u{1b}", code: 53)
            case "delete": key("\u{7f}", code: 51)
            case "up": specialKey(NSUpArrowFunctionKey, code: 126)
            case "down": specialKey(NSDownArrowFunctionKey, code: 125)
            case "left": specialKey(NSLeftArrowFunctionKey, code: 123)
            case "right": specialKey(NSRightArrowFunctionKey, code: 124)
            default: break
            }
        case "preview" where n.count >= 1: index = Int(n[0]); show()
        case "building": building = true; put(header())  // from swiftpane, which replaces this process when the build is done
        case "dark": dark = rest != "off"; applyAppearance()
        default: return
        }
        redraw(force: true)
    }

    func listen(fd: Int32, _ handler: @escaping @MainActor ([UInt8]) -> Void) {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler {
            var buf = [UInt8](repeating: 0, count: 4096)
            let n = read(fd, &buf, buf.count)
            if n > 0 { MainActor.assumeIsolated { handler(Array(buf[..<n])) } }
        }
        source.resume(); sources.append(source)
    }
}

func put(_ s: String) { FileHandle.standardOutput.write(Data(s.utf8)) }

/// The top row: `left` from column 3 in the pane's own colors, `right` dimmed and flush right (dropped
/// when there's no room). Autowrap is off while drawing, so a long row is cut at the edge.
func headerRow(_ left: String, _ right: String, cols: Int) -> String {
    func width(_ s: String) -> Int { s.replacingOccurrences(of: "\u{1b}\\[[0-9;]*m", with: "", options: .regularExpression).count }
    let gap = cols - 4 - width(left) - width(right)
    let line = gap > 0 ? left + String(repeating: " ", count: gap) + "\u{1b}[0;2m" + right : left
    return "\u{1b}[?7l\u{1b}[1;1H\u{1b}[0m\u{1b}[2K\u{1b}[1;3H" + line + "\u{1b}[0m\u{1b}[?7h"
}
