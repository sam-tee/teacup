import AppKit

// Test 2: how far off-screen can a window go via AX before macOS pulls it back? Moves an
// app's front window to each position, reads back where it really ended up, then puts it back.

/// Screen frames in AX coordinates: origin at the top left of the primary display, y down.
private func axFrame(_ r: NSRect) -> CGRect {
    let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
    return CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
}

func runPark(_ argv: [String]) {
    var args = argv
    let settle = option(&args, "--settle").map { Double($0) ?? 0.3 } ?? 0.3
    let restore = !flag(&args, "--no-restore")
    guard !args.isEmpty else { fail("usage: spike park APP [X,Y ...] [--settle S] [--no-restore]") }
    let app = requireApp(args.removeFirst())
    reportTrust()

    for (i, s) in NSScreen.screens.enumerated() {
        say("screen \(i): frame=\(fmt(axFrame(s.frame))) visible=\(fmt(axFrame(s.visibleFrame))) (AX coordinates)")
    }
    guard let win = frontWindow(of: app) else { fail("no window found (is Accessibility granted?)") }
    guard let start = point(win), let wsize = size(win) else { fail("can't read the window's frame") }
    say("window: \(describe(win))")

    let screen = axFrame(NSScreen.screens.first!.frame)
    var targets: [(String, CGPoint)] = []
    if args.isEmpty {
        // Edges of the primary display, with 1 px of the window left on screen, then beyond.
        let w = wsize.width, sw = screen.maxX, sh = screen.maxY
        targets = [
            ("left sliver", CGPoint(x: -(w - 1), y: start.y)),
            ("right sliver", CGPoint(x: sw - 1, y: start.y)),
            ("bottom-left corner", CGPoint(x: -(w - 1), y: sh - 1)),
            ("bottom-right corner", CGPoint(x: sw - 1, y: sh - 1)),
            ("beyond left", CGPoint(x: -(w + 100), y: start.y)),
            ("beyond right", CGPoint(x: sw + 100, y: start.y)),
            ("below the bottom", CGPoint(x: start.x, y: sh + 100)),
            ("above the top", CGPoint(x: start.x, y: -100)),
        ]
    } else {
        for a in args {
            let parts = a.split(separator: ",").map { Double($0) }
            guard parts.count == 2, let x = parts[0], let y = parts[1] else { fail("positions are X,Y, not '\(a)'") }
            targets.append((a, CGPoint(x: x, y: y)))
        }
    }

    say(String(repeating: "-", count: 60))
    for (label, p) in targets {
        let err = setPosition(win, p)
        Thread.sleep(forTimeInterval: settle)
        let got = point(win)
        let gotSize = size(win)
        var visible = "?"
        if let got, let gotSize {
            let r = CGRect(origin: got, size: gotSize).intersection(screen)
            visible = r.isNull ? "0x0" : "\(Int(r.width))x\(Int(r.height))"
        }
        let moved = got.map { abs($0.x - p.x) > 0.5 || abs($0.y - p.y) > 0.5 } ?? true
        say("\(label.padding(toLength: 20, withPad: " ", startingAt: 0)) asked=\(fmt(p)) got=\(fmt(got)) size=\(fmt(gotSize)) "
            + "visible-on-primary=\(visible) err=\(err.rawValue)\(moved ? "  <- CORRECTED BY macOS" : "")")
    }
    if restore {
        setPosition(win, start)
        Thread.sleep(forTimeInterval: settle)
        say("restored to \(fmt(point(win)))")
    }
}
