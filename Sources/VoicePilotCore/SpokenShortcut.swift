import Foundation

/// A keyboard chord: virtual key code plus modifier flags.
public struct KeyChord: Equatable, Sendable {
    public var keyCode: UInt16
    public var command: Bool
    public var shift: Bool
    public var option: Bool
    public var control: Bool
    public var name: String

    public init(_ keyCode: UInt16, command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false, name: String) {
        self.keyCode = keyCode
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
        self.name = name
    }

    public var parameters: [String: String] {
        ["keyCode": String(keyCode),
         "command": command ? "true" : "false",
         "shift": shift ? "true" : "false",
         "option": option ? "true" : "false",
         "control": control ? "true" : "false",
         "label": name]
    }

    public var isDestructive: Bool {
        // Cmd+Q quit, Cmd+Delete move to trash, Cmd+Option+Esc force quit, Shift+Cmd+Delete empty trash
        (command && keyCode == 12) || (command && keyCode == 51) || (command && option && keyCode == 53)
    }
}

/// Built-in macOS / browser / Finder / editing shortcut library plus a literal spoken-shortcut parser.
public enum SpokenShortcut {
    // Virtual key codes (ANSI US layout)
    static let letters: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38,
        "k": 40, "n": 45, "m": 46,
    ]
    static let digits: [Character: UInt16] = ["1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25, "0": 29]

    static let namedKeys: [String: UInt16] = [
        "enter": 36, "return": 36, "tab": 48, "space": 49, "spacebar": 49, "space bar": 49,
        "delete": 51, "backspace": 51, "escape": 53, "esc": 53, "forward delete": 117,
        "left": 123, "left arrow": 123, "right": 124, "right arrow": 124, "down": 125, "down arrow": 125,
        "up": 126, "up arrow": 126, "home": 115, "end": 119, "page up": 116, "page down": 121,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f11": 103, "f12": 111,
        "minus": 27, "dash": 27, "plus": 24, "equals": 24, "comma": 43, "period": 47,
        "left bracket": 33, "right bracket": 30, "slash": 44,
    ]

    static let digitWords: [String: Character] = [
        "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9", "zero": "0",
    ]

    static func normalize(_ text: String) -> String {
        var t = text.lowercased().replacingOccurrences(of: "’", with: "'")
        t = t.replacingOccurrences(of: #"[^\w\s'+\[\]\-=,.\/]"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        // polite prefixes / suffixes
        for p in ["please ", "can you ", "could you ", "would you ", "hey voicepilot ", "voicepilot ", "now ", "okay ", "ok "] {
            if t.hasPrefix(p) { t = String(t.dropFirst(p.count)) }
        }
        for s in [" please", " for me", " now"] where t.hasSuffix(s) { t = String(t.dropLast(s.count)) }
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// Natural phrases -> existing action kinds (keeps existing execution paths).
    static let kindPhrases: [String: VoiceAction.Kind] = {
        var m: [String: VoiceAction.Kind] = [:]
        for p in ["close tab", "close the tab", "close this tab", "close current tab", "close the current tab", "close this browser tab", "close out of this tab", "close out this tab", "close out the tab", "close out of the tab"] { m[p] = .closeTab }
        for p in ["new tab", "open a new tab", "open new tab", "open another tab"] { m[p] = .newTab }
        for p in ["next tab", "go to next tab", "switch to next tab", "switch to the next tab"] { m[p] = .nextTab }
        for p in ["previous tab", "go to previous tab", "switch to previous tab", "switch to the previous tab"] { m[p] = .previousTab }
        for p in ["go back", "back", "go back a page", "previous page"] { m[p] = .back }
        for p in ["go forward", "forward", "next page"] { m[p] = .forward }
        for p in ["zoom in"] { m[p] = .zoomIn }
        for p in ["zoom out"] { m[p] = .zoomOut }
        for p in ["minimize", "minimize window", "minimize the window"] { m[p] = .minimizeWindow }
        for p in ["fullscreen", "full screen", "enter full screen", "exit full screen", "leave full screen"] { m[p] = .fullscreen }
        for p in ["copy", "copy that", "copy this"] { m[p] = .copy }
        for p in ["paste", "paste that", "paste it"] { m[p] = .paste }
        for p in ["undo", "undo that"] { m[p] = .undo }
        for p in ["scroll up", "page up"] { m[p] = .scrollUp }
        for p in ["scroll down", "page down"] { m[p] = .scrollDown }
        for p in ["scroll to top", "scroll to the top"] { m[p] = .scrollTop }
        for p in ["scroll to bottom", "scroll to the bottom"] { m[p] = .scrollBottom }
        for p in ["press enter", "hit enter", "press return", "hit return"] { m[p] = .pressReturn }
        return m
    }()

    /// Natural phrases -> explicit chords (sent as .hotkey).
    static let chordPhrases: [String: KeyChord] = {
        var m: [String: KeyChord] = [:]
        func add(_ phrases: [String], _ chord: KeyChord) { for p in phrases { m[p] = chord } }
        add(["reopen closed tab", "reopen the closed tab", "reopen last closed tab", "reopen tab", "reopen the last tab"], KeyChord(17, command: true, shift: true, name: "Shift+Cmd+T"))
        add(["reload", "refresh", "reload page", "refresh page", "reload the page", "refresh the page"], KeyChord(15, command: true, name: "Cmd+R"))
        add(["focus address bar", "address bar", "go to address bar", "select address bar", "focus the address bar", "select the address bar"], KeyChord(37, command: true, name: "Cmd+L"))
        add(["find", "find on page", "find in page", "open find"], KeyChord(3, command: true, name: "Cmd+F"))
        add(["find next"], KeyChord(5, command: true, name: "Cmd+G"))
        add(["save", "save file", "save document", "save this"], KeyChord(1, command: true, name: "Cmd+S"))
        add(["print", "print page", "print this", "print document"], KeyChord(35, command: true, name: "Cmd+P"))
        add(["select all", "select everything"], KeyChord(0, command: true, name: "Cmd+A"))
        add(["cut", "cut that", "cut this"], KeyChord(7, command: true, name: "Cmd+X"))
        add(["redo", "redo that"], KeyChord(6, command: true, shift: true, name: "Shift+Cmd+Z"))
        add(["actual size", "reset zoom"], KeyChord(29, command: true, name: "Cmd+0"))
        add(["new window", "open a new window", "open new window"], KeyChord(45, command: true, name: "Cmd+N"))
        add(["close window", "close the window", "close this window"], KeyChord(13, command: true, shift: true, name: "Shift+Cmd+W"))
        add(["quit", "quit app", "quit the app", "quit this app", "quit application"], KeyChord(12, command: true, name: "Cmd+Q"))
        add(["hide", "hide app", "hide the app", "hide this app"], KeyChord(4, command: true, name: "Cmd+H"))
        add(["hide others"], KeyChord(4, command: true, option: true, name: "Option+Cmd+H"))
        add(["spotlight", "open spotlight", "spotlight search"], KeyChord(49, command: true, name: "Cmd+Space"))
        add(["mission control", "open mission control"], KeyChord(126, control: true, name: "Ctrl+Up"))
        add(["show desktop"], KeyChord(103, name: "F11"))
        add(["switch app", "switch apps", "switch to next app", "next app", "command tab"], KeyChord(48, command: true, name: "Cmd+Tab"))
        add(["switch window", "next window", "cycle windows"], KeyChord(50, command: true, name: "Cmd+backtick"))
        add(["force quit", "open force quit"], KeyChord(53, command: true, option: true, name: "Option+Cmd+Esc"))
        add(["new finder window"], KeyChord(45, command: true, name: "Cmd+N"))
        add(["go to downloads", "open downloads folder", "downloads folder"], KeyChord(37, command: true, option: true, name: "Option+Cmd+L"))
        add(["go to desktop folder", "desktop folder"], KeyChord(2, command: true, shift: true, name: "Shift+Cmd+D"))
        add(["go to documents", "documents folder"], KeyChord(31, command: true, shift: true, name: "Shift+Cmd+O"))
        add(["go to home folder", "home folder"], KeyChord(4, command: true, shift: true, name: "Shift+Cmd+H"))
        add(["go to applications", "applications folder", "open applications folder"], KeyChord(0, command: true, shift: true, name: "Shift+Cmd+A"))
        add(["new folder", "create a new folder", "make a new folder"], KeyChord(45, command: true, shift: true, name: "Shift+Cmd+N"))
        add(["get info"], KeyChord(34, command: true, name: "Cmd+I"))
        add(["move to trash", "move to the trash", "trash this", "trash it"], KeyChord(51, command: true, name: "Cmd+Delete"))
        add(["quick look", "preview file"], KeyChord(49, name: "Space"))
        add(["press escape", "hit escape", "escape", "press esc", "hit esc"], KeyChord(53, name: "Esc"))
        add(["press space", "hit space", "press spacebar", "press space bar", "hit space bar", "play", "pause", "play pause", "play or pause", "pause video", "play video", "pause the video", "play the video"], KeyChord(49, name: "Space"))
        add(["press tab", "hit tab"], KeyChord(48, name: "Tab"))
        add(["press delete", "hit delete", "press backspace", "hit backspace"], KeyChord(51, name: "Delete"))
        add(["press left arrow", "left arrow", "arrow left"], KeyChord(123, name: "Left"))
        add(["press right arrow", "right arrow", "arrow right"], KeyChord(124, name: "Right"))
        add(["press up arrow", "up arrow", "arrow up"], KeyChord(126, name: "Up"))
        add(["press down arrow", "down arrow", "arrow down"], KeyChord(125, name: "Down"))
        add(["screenshot", "take a screenshot", "capture screen", "take screenshot"], KeyChord(20, command: true, shift: true, name: "Shift+Cmd+3"))
        add(["screenshot selection", "capture selection", "screenshot an area"], KeyChord(21, command: true, shift: true, name: "Shift+Cmd+4"))
        add(["emoji", "emoji picker", "show emoji", "open emoji picker"], KeyChord(49, command: true, control: true, name: "Ctrl+Cmd+Space"))
        add(["bold"], KeyChord(11, command: true, name: "Cmd+B"))
        add(["italic", "italicize"], KeyChord(34, command: true, name: "Cmd+I"))
        add(["underline"], KeyChord(32, command: true, name: "Cmd+U"))
        let ordinals = [(1, "first"), (2, "second"), (3, "third"), (4, "fourth"), (5, "fifth"), (6, "sixth"), (7, "seventh"), (8, "eighth"), (9, "ninth")]
        for (n, ord) in ordinals {
            let d = Character(String(n))
            let chord = KeyChord(digits[d]!, command: true, name: "Cmd+\(n)")
            add([
                "switch to tab \(n)", "go to tab \(n)", "open tab \(n)", "click tab \(n)", "click on tab \(n)", "tab \(n)",
                "\(ord) tab", "the \(ord) tab",
                "switch to \(ord) tab", "switch to the \(ord) tab",
                "go to \(ord) tab", "go to the \(ord) tab",
                "open \(ord) tab", "open the \(ord) tab",
                "click \(ord) tab", "click the \(ord) tab", "click on \(ord) tab", "click on the \(ord) tab"
            ], chord)
        }
        add(["last tab", "the last tab", "go to last tab", "go to the last tab", "switch to last tab", "switch to the last tab", "open last tab", "open the last tab"], KeyChord(digits["9"]!, command: true, name: "Cmd+9"))
        return m
    }()

    static let verbs = ["hit", "press", "type", "tap", "push", "use", "do", "send", "keyboard"]

    /// Parses literal spoken shortcuts like "hit command w", "press shift command t", "command option escape".
    public static func parseLiteral(_ text: String) -> KeyChord? {
        var words = normalize(text).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return nil }
        var hadVerb = false
        while let first = words.first, verbs.contains(first) { words.removeFirst(); hadVerb = true }
        if words.first == "the" { words.removeFirst() }
        if words.count >= 2, words[0] == "keyboard", words[1] == "shortcut" { words.removeFirst(2); hadVerb = true }
        var command = false, shift = false, option = false, control = false
        var sawModifier = false
        while let first = words.first {
            switch first {
            case "command", "cmd": command = true
            case "shift": shift = true
            case "option", "alt", "opt": option = true
            case "control", "ctrl": control = true
            case "plus", "and": if sawModifier { break } else { return nil }
            default: break
            }
            if ["command", "cmd", "shift", "option", "alt", "opt", "control", "ctrl"].contains(first) || (first == "plus" && sawModifier) {
                sawModifier = true
                words.removeFirst()
            } else { break }
        }
        guard !words.isEmpty else { return nil }
        var keyText = words.joined(separator: " ")
        if keyText.hasPrefix("the ") { keyText = String(keyText.dropFirst(4)) }
        if keyText.hasSuffix(" key") { keyText = String(keyText.dropLast(4)) }
        if let d = digitWords[keyText] { keyText = String(d) }
        // Letter names as recognized by speech ("double u", "why", "ex")
        let letterNames: [String: String] = ["double u": "w", "why": "y", "ex": "x", "see": "c", "sea": "c", "you": "u", "are": "r", "oh": "o", "kay": "k", "jay": "j", "zee": "z", "zed": "z", "queue": "q", "cue": "q", "bee": "b", "dee": "d", "gee": "g", "pee": "p", "tee": "t", "vee": "v", "ef": "f", "el": "l", "em": "m", "en": "n", "ess": "s", "aitch": "h", "eye": "i"]
        if let l = letterNames[keyText] { keyText = l }
        var code: UInt16?
        if keyText.count == 1, let ch = keyText.first {
            code = letters[ch] ?? digits[ch]
            if ch == "+" || ch == "=" { code = 24 }
            if ch == "-" { code = 27 }
        }
        if code == nil { code = namedKeys[keyText] }
        guard let keyCode = code else { return nil }
        // Without a modifier, only accept explicit key presses ("press enter", "hit space") or named keys,
        // never a bare letter (which could be dictation or a name).
        if !sawModifier {
            let isNamed = namedKeys[keyText] != nil && keyText.count > 1
            guard hadVerb || isNamed else { return nil }
            // Bare "up"/"down"/"left"/"right" are context-dependent (game, spreadsheet, Finder, video seek, scrolling):
            // leave them to the planner with the active app and screen view.
            if !hadVerb && ["up", "down", "left", "right"].contains(keyText) { return nil }
            if !hadVerb && keyText.count == 1 { return nil }
        }
        let mods = [control ? "Ctrl" : nil, option ? "Option" : nil, shift ? "Shift" : nil, command ? "Cmd" : nil].compactMap { $0 }
        let keyName = keyText.count == 1 ? keyText.uppercased() : keyText.capitalized
        return KeyChord(keyCode, command: command, shift: shift, option: option, control: control, name: (mods + [keyName]).joined(separator: "+"))
    }

    /// Returns a fast-path action for shortcut phrases and literal spoken shortcuts.
    public static func match(_ text: String) -> VoiceAction? {
        let n = normalize(text)
        if let kind = kindPhrases[n] {
            return VoiceAction(kind: kind, parameters: [:], confidence: 0.98, source: .fastPath)
        }
        if let chord = chordPhrases[n] {
            return VoiceAction(kind: .hotkey, parameters: chord.parameters, confidence: 0.98, source: .fastPath)
        }
        if let chord = parseLiteral(text) {
            return VoiceAction(kind: .hotkey, parameters: chord.parameters, confidence: 0.98, source: .fastPath)
        }
        return nil
    }

    public static let directionGuidance = """
    Direction and short commands depend on context. Use the frontmost app, window title, and screenshot:     in games send arrow keys (or WASD if the game uses them) with hotkey; in spreadsheets (Excel, Numbers, Sheets) and Finder icon/column/list views, menus, and dialogs, bare up/down/left/right move the selection with arrow keys;     in video players (YouTube, QuickTime) left/right seek and up/down change volume, space plays/pauses;     in browsers and documents, "scroll down/up" scrolls the page, while "press down" moves with the arrow key.     Prefer menuCommand with a title from the live menu bar for app commands. Never answer a clear command with noop.
    """

    public static let plannerReference = """
    Keyboard shortcuts: when the user names keys or a standard command, return {"kind":"hotkey","parameters":{"keyCode":"13","command":"true","shift":"false","option":"false","control":"false","label":"Cmd+W"}}. \
    Key codes: a0 s1 d2 f3 h4 g5 z6 x7 c8 v9 b11 q12 w13 e14 r15 y16 t17 1=18 2=19 3=20 4=21 6=22 5=23 9=25 7=26 8=28 0=29 o31 u32 i34 p35 l37 j38 k40 n45 m46 \
    return36 tab48 space49 delete51 escape53 left123 right124 down125 up126. \
    Standard shortcuts: close tab Cmd+W, reopen closed tab Shift+Cmd+T, new tab Cmd+T, next tab Ctrl+Tab, reload Cmd+R, address bar Cmd+L, back Cmd+[, forward Cmd+], \
    find Cmd+F, save Cmd+S, print Cmd+P, select all Cmd+A, cut Cmd+X, copy Cmd+C, paste Cmd+V, undo Cmd+Z, redo Shift+Cmd+Z, zoom in Cmd+=, zoom out Cmd+-, \
    new window Cmd+N, close window Shift+Cmd+W, minimize Cmd+M, hide Cmd+H, quit Cmd+Q, full screen Ctrl+Cmd+F, Spotlight Cmd+Space, switch app Cmd+Tab, \
    Mission Control Ctrl+Up, Finder new folder Shift+Cmd+N, move to trash Cmd+Delete, play/pause Space. \
    "Close the tab" = closeTab. "Hit command W" = Cmd+W. Never answer a shortcut request with noop.
    """
}
