import TeaKit
import Testing

@Suite struct TOMLTests {
    @Test func scalarsAndTables() throws {
        let doc = try TOML.parse("""
        # comment
        top = "x"
        [keys]
        super = "ctrl-cmd"   # trailing comment
        n = 1_000
        f = 0.12
        b = true
        lit = 'C:\\path "quoted"'
        esc = "tab\\there \\u00e9"
        list = [1, 2,
          3, # inside
        ]
        inline = { a = 1, b.c = "d" }
        """)
        #expect(doc["top"] == .string("x"))
        guard case .table(let keys)? = doc["keys"] else { Issue.record("no [keys]"); return }
        #expect(keys["super"] == .string("ctrl-cmd"))
        #expect(keys["n"] == .int(1000))
        #expect(keys["f"] == .double(0.12))
        #expect(keys["b"] == .bool(true))
        #expect(keys["lit"] == .string("C:\\path \"quoted\""))
        #expect(keys["esc"] == .string("tab\there é"))
        #expect(keys["list"] == .array([.int(1), .int(2), .int(3)]))
        #expect(keys["inline"] == .table(["a": .int(1), "b": .table(["c": .string("d")])]))
    }

    @Test func quotedAndDashedKeys() throws {
        let doc = try TOML.parse("""
        [keybinds]
        super-shift-f12 = "date"
        "ctrl-cmd-." = "x"
        """)
        #expect(doc["keybinds"] == .table(["super-shift-f12": .string("date"), "ctrl-cmd-.": .string("x")]))
    }

    @Test func dottedHeadersNest() throws {
        let doc = try TOML.parse("""
        [wm]
        gaps = 0
        [wm.swipe]
        fingers = 3
        """)
        #expect(doc["wm"] == .table(["gaps": .int(0), "swipe": .table(["fingers": .int(3)])]))
    }

    /// nix's TOML generator writes a list of attrsets as an array of tables (design 5.1's
    /// `[[wm.rules]]`); without this, one rule would make the whole file unreadable.
    @Test func arraysOfTables() throws {
        let doc = try TOML.parse("""
        [wm]
        gaps = 0

        [[wm.rules]]
        bundle = "com.mitchellh.ghostty"
        workspace = 3

        [[wm.rules]]
        bundle = "com.spotify.client"
        [wm.rules.extra]
        x = 1
        """)
        let rules: TOMLValue = .array([
            .table(["bundle": .string("com.mitchellh.ghostty"), "workspace": .int(3)]),
            .table(["bundle": .string("com.spotify.client"), "extra": .table(["x": .int(1)])]),
        ])
        #expect(doc["wm"] == .table(["gaps": .int(0), "rules": rules]))
    }

    @Test func syntaxErrorsNameTheLine() {
        func line(_ text: String) -> Int? {
            do { _ = try TOML.parse(text); return nil } catch let e as TOMLError { return e.line } catch { return nil }
        }
        #expect(line("a = 1\nb = \n") == 2)
        #expect(line("[keys]\nsuper = \"ctrl\" extra\n") == 2)
        #expect(line("a = 1\na = 2\n") == 2)
        #expect(line("a = \"unterminated\n") == 1)
        #expect(line("a = \"\"\"never closed\n") == 2)
        #expect(line("[a]\nb = 1\n[a.b]\n") == 3)
        #expect(line("a = 1\n[[a]]\n") == 2)
    }

    /// nix's TOML generator writes any string with a newline in it as a `"""` string, e.g. a
    /// keybind command from an indented `''…''` nix string.
    @Test func multiLineStrings() throws {
        let doc = try TOML.parse(#"""
        [keybinds]
        super-h = """
        echo one
        echo "two"
        """
        super-j = """one \
            two"""
        super-k = '''
        C:\raw\path
        '''
        super-l = """ends in a quote""""
        n = 1
        """#)
        #expect(doc["keybinds"] == .table([
            "super-h": .string("echo one\necho \"two\"\n"),
            "super-j": .string("one two"),
            "super-k": .string("C:\\raw\\path\n"),
            "super-l": .string("ends in a quote\""),
            "n": .int(1),
        ]))
    }

    @Test func keyQuoting() {
        #expect(TOML.key("super-enter") == "super-enter")
        #expect(TOML.key("ctrl-cmd-.") == "\"ctrl-cmd-.\"")
        #expect(TOML.key("a \"b\"") == "\"a \\\"b\\\"\"")
    }
}
