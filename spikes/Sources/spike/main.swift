import AppKit

// Throwaway programs answering the five questions in roadmap step 1. The spike notes say how
// to run each one and what to look for.

let usage = """
usage: spike <test> [args]

  taps [--swallow] [--seconds N]
      1. log keyDown/keyUp/flagsChanged from an active session tap (keycode, modifiers,
         source pid). --swallow eats ⌃⌘+key, to check a tap can replace hotkeys.
  park APP [X,Y ...] [--settle S] [--no-restore]
      2. MOVES A REAL WINDOW: the app's front window to each X,Y (AX coordinates), reading
         back where it really went. No positions = edge, corner and beyond-edge presets.
         Puts the window back afterwards.
  fullscreen watch|list|raise APP ...
      3. log window create/destroy/focus/resize and Space changes with CGWindowID and
         AXFullScreen; raise a window via AX and/or activation.
  tabs APP
      4. dump AX windows (title, subrole, CGWindowID, frame, tab groups) and the window
         server's list for the app.
  gestures [--fingers N] [--no-scroll] [--seconds N]
      5. log gesture and scroll events with phases and finger deltas.
  hotkeys [--swallow] [--seconds N]
      6. log Carbon hotkeys next to event taps, with the Secure Input state, to see which
         still work in a focused password field. --swallow eats ⌃⌥K in a session
         tap: hold it while a password field takes the focus, to see whether the repeats of a
         swallowed press fire a hotkey.

APP is a name ("Finder"), bundle ID or pid. All need Accessibility: run from a terminal,
it's the terminal app's grant that counts.
"""

setvbuf(stdout, nil, _IOLBF, 0)
var arguments = Array(CommandLine.arguments.dropFirst())
let test = arguments.isEmpty ? "help" : arguments.removeFirst()
switch test {
case "taps": runTaps(arguments)
case "park": runPark(arguments)
case "fullscreen": runFullscreen(arguments)
case "tabs": runTabs(arguments)
case "gestures": runGestures(arguments)
case "hotkeys": runHotkeys(arguments)
case "help", "-h", "--help": print(usage)
default:
    FileHandle.standardError.write(Data("unknown test '\(test)'\n\n\(usage)\n".utf8))
    exit(2)
}
