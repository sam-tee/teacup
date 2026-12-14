import Foundation
import TeaUtilsCore
import Testing

// Search is ported from mac-utils' CoreTests as it was; the rest covers what teacup took out
// of mac-utils' ClipboardHistory into the core: the ignore rules, describing an item, the
// history's order, de-duplication and pruning, the import plan and `clip list`'s output.

@Suite struct SearchTests {
    func ranked(_ query: String, _ mode: SearchMode, _ items: [String]) -> [String] {
        SearchQuery(query, mode: mode).filter(items) { $0 }
    }

    @Test func emptyQueryKeepsEverything() {
        #expect(ranked("  ", .fuzzy, ["b", "a"]) == ["b", "a"])
    }

    @Test func exactNeedsEveryTermAndKeepsOrder() {
        #expect(ranked("foo BAR", .exact, ["foo", "bar and foo", "x", "FOO BAR"]) == ["bar and foo", "FOO BAR"])
    }

    @Test func fuzzyMatchesSubsequencesInOrder() {
        #expect(ranked("gco", .fuzzy, ["git checkout", "cog"]) == ["git checkout"])
        #expect(ranked("xyz", .fuzzy, ["clipboard"]).isEmpty)
    }

    @Test func fuzzyRanksContiguousAboveScattered() {
        #expect(ranked("clip", .fuzzy, ["calibrate lip", "clipboard"]) == ["clipboard", "calibrate lip"])
    }

    @Test func fuzzyPrefersWordStarts() {
        #expect(ranked("fb", .fuzzy, ["xfooxbar", "foo bar"]) == ["foo bar", "xfooxbar"])
    }

    @Test func fuzzyTermsMustAllMatch() {
        #expect(ranked("git co", .fuzzy, ["git commit", "go", "commit"]) == ["git commit"])
    }

    @Test func fuzzyIsCaseInsensitive() {
        #expect(ranked("HeLLo", .fuzzy, ["hello world"]) == ["hello world"])
    }

    @Test func fuzzyTiesKeepOriginalOrder() {
        #expect(ranked("ab", .fuzzy, ["ab 1", "ab 2", "ab 3"]) == ["ab 1", "ab 2", "ab 3"])
    }

    @Test func fuzzyBestMatchFirstAcrossHistory() {
        let items = ["some unrelated note", "ssh deploy@host", "https://example.com/search?q=sh", "shell.nix"]
        #expect(ranked("shell", .fuzzy, items).first == "shell.nix")
    }

    @Test func regexpMatchesPatterns() {
        #expect(ranked("^\\d+$", .regexp, ["123", "a123", "456"]) == ["123", "456"])
        #expect(ranked("COLOU?R", .regexp, ["color", "colour", "colr"]) == ["color", "colour"])
    }

    @Test func regexpAnchorsMatchLines() {
        #expect(ranked("^#[0-9a-f]{6}$", .regexp, ["#5DB0FC\nPreview\n#5DB0FC", "x #5DB0FC"]) == ["#5DB0FC\nPreview\n#5DB0FC"])
    }

    @Test func invalidRegexpFallsBackToExact() {
        #expect(ranked("a(", .regexp, ["xa(b", "ab"]) == ["xa(b"])
    }
}

private func rep(_ type: String, _ text: String) -> ClipRep { ClipRep(type: type, data: Data(text.utf8)) }
private func rep(_ type: String, bytes: Int) -> ClipRep { ClipRep(type: type, data: Data(repeating: 7, count: bytes)) }
private func types(_ reps: [ClipRep]) -> [String] { reps.map(\.type) }

@Suite struct ClipFilterTests {
    @Test func markerTypesAreAlwaysIgnored() {
        let f = ClipFilter(ignoreTypes: [])
        #expect(f.skip(types: [ClipType.string, "org.nspasteboard.ConcealedType"], app: nil) == .markedType("org.nspasteboard.ConcealedType"))
        #expect(f.skip(types: [ClipType.string], app: nil) == nil)
    }

    @Test func configuredTypesAndApps() {
        let f = ClipFilter(ignoreApps: ["com.1password.1password"])
        #expect(f.skip(types: ["com.agilebits.onepassword", ClipType.string], app: nil) == .markedType("com.agilebits.onepassword"))
        #expect(f.skip(types: [ClipType.string], app: "com.1password.1password") == .app("com.1password.1password"))
        #expect(f.skip(types: [ClipType.string], app: "com.mitchellh.ghostty") == nil)
    }

    @Test func keepsStorableTypesWithinTheLimit() {
        let f = ClipFilter(maxItemMB: 0.001) // 1048 bytes
        let kept = f.keep([rep(ClipType.string, "hi"), rep("com.example.private", "x"), rep(ClipType.html, bytes: 2000),
                           ClipRep(type: ClipType.rtf, data: Data())])
        #expect(types(kept) == [ClipType.string])
    }

    @Test func pngWinsOverTiff() {
        let f = ClipFilter()
        #expect(types(f.keep([rep(ClipType.tiff, bytes: 10), rep(ClipType.png, bytes: 5)])) == [ClipType.png])
        #expect(types(f.keep([rep(ClipType.tiff, bytes: 10)])) == [ClipType.tiff])
    }

    @Test func imageAndFileSwitches() {
        let f = ClipFilter(storeImages: false, storeFiles: false)
        #expect(!f.wants(type: ClipType.png) && !f.wants(type: ClipType.tiff) && !f.wants(type: ClipType.fileURL))
        #expect(f.wants(type: ClipType.string) && f.wants(type: ClipType.rtf))
        #expect(f.keep([rep(ClipType.png, bytes: 5), rep(ClipType.fileURL, "file:///x")]).isEmpty)
    }

    @Test func nothingKeptIsSkipped() {
        #expect(ClipFilter().skip(contents: [], text: nil) == .nothingStorable)
    }

    @Test func blankTextOnItsOwnIsSkipped() {
        let f = ClipFilter()
        #expect(f.skip(contents: [[rep(ClipType.string, " \n\t")]], text: " \n\t") == .blank)
        // Blank text next to something else (say, rich text) is kept, as in mac-utils.
        #expect(f.skip(contents: [[rep(ClipType.string, " "), rep(ClipType.rtf, "{}")]], text: " ") == nil)
    }

    @Test func regexpsMatchTheFullText() {
        let f = ClipFilter(ignoreRegex: ["^\\d{6}$", "("]) // the invalid one is left out
        #expect(f.patterns.count == 1)
        #expect(f.skip(contents: [[rep(ClipType.string, "123456")]], text: "123456") == .pattern("^\\d{6}$"))
        #expect(f.skip(contents: [[rep(ClipType.string, "1234567")]], text: "1234567") == nil)
        #expect(f.skip(contents: [[rep(ClipType.png, bytes: 3)]], text: nil) == nil)
    }

    @Test func skipReasonsNeverQuoteTheCopy() {
        #expect(ClipFilter.Skip.pattern("^\\d{6}$").description == "matches ignore_regex '^\\d{6}$'")
        #expect(ClipFilter.Skip.blank.description == "only whitespace")
    }
}

private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

private func item(_ id: Int, _ title: String = "x", at offset: TimeInterval = 0, pinned: Bool = false, hash: String? = nil) -> ClipItem {
    ClipItem(id: id, kind: .text, title: title, text: title, hash: hash ?? "h\(id)",
             firstCopied: t0.addingTimeInterval(offset), lastCopied: t0.addingTimeInterval(offset), pinned: pinned)
}

private func ids(_ list: ClipHistoryList) -> [Int] { list.items.map(\.id) }

private func bumped(_ list: ClipHistoryList, _ id: Int, at offset: TimeInterval) -> ClipHistoryList {
    var l = list
    l.bump(id, at: t0.addingTimeInterval(offset))
    return l
}

private func pinned(_ list: ClipHistoryList, _ id: Int, _ on: Bool) -> ClipHistoryList {
    var l = list
    l.setPinned(id, on)
    return l
}

private func pruned(_ list: ClipHistoryList, keeping n: Int) -> (ClipHistoryList, [Int]) {
    var l = list
    let removed = l.prune(keeping: n)
    return (l, removed)
}

private func cleared(_ list: ClipHistoryList, all: Bool) -> (ClipHistoryList, [Int]) {
    var l = list
    let removed = l.clear(includingPinned: all)
    return (l, removed)
}

@Suite struct ClipHistoryListTests {
    @Test func pinnedFirstThenNewest() {
        let list = ClipHistoryList([item(1, at: 10), item(2, at: 30), item(3, at: 20, pinned: true)])
        #expect(ids(list) == [3, 2, 1])
    }

    /// The same contents copied again are one item, bumped to the top with one more copy.
    @Test func sameHashIsABump() throws {
        let list = ClipHistoryList([item(1, at: 10), item(2, at: 20)])
        let again = try #require(list.item(hash: "h1"))
        let after = bumped(list, again.id, at: 30)
        #expect(ids(after) == [1, 2])
        #expect(after.item(1)?.copies == 2)
        #expect(after.item(1)?.firstCopied == t0.addingTimeInterval(10))
        #expect(after.count == 2)
    }

    @Test func pinningMovesUpAndBack() {
        let list = ClipHistoryList([item(1, at: 10), item(2, at: 20)])
        #expect(ids(pinned(list, 1, true)) == [1, 2])
        #expect(ids(pinned(pinned(list, 1, true), 1, false)) == [2, 1])
    }

    /// Pinned items never count towards history_size and are never pruned.
    @Test func pruningKeepsPinnedAndTheNewest() {
        let list = ClipHistoryList([item(1, at: 10, pinned: true), item(2, at: 20), item(3, at: 30), item(4, at: 40)])
        #expect(ClipHistoryList.pruning(list.items, keeping: 2) == [2])
        let (after, removed) = pruned(list, keeping: 2)
        #expect(removed == [2])
        #expect(ids(after) == [1, 4, 3])
        #expect(pruned(list, keeping: 10).1.isEmpty)
    }

    @Test func clearKeepsPinnedUnlessAll() {
        let list = ClipHistoryList([item(1, pinned: true), item(2, at: 1), item(3, at: 2)])
        let (some, removedSome) = cleared(list, all: false)
        #expect(ids(some) == [1] && Set(removedSome) == [2, 3])
        let (none, removedAll) = cleared(list, all: true)
        #expect(none.count == 0 && removedAll.count == 3)
    }

    @Test func newestUnpinnedIgnoresPins() {
        let list = ClipHistoryList([item(1, at: 50, pinned: true), item(2, at: 20), item(3, at: 30)])
        #expect(list.newestUnpinned?.id == 3)
        #expect(ClipHistoryList([item(1, pinned: true)]).newestUnpinned == nil)
    }

    @Test func searchUsesTitleAppAndText() {
        var a = item(1, "git checkout main", at: 10)
        a.appName = "Ghostty"
        let list = ClipHistoryList([a, item(2, "shopping list", at: 20)])
        #expect(list.search("gco", mode: .fuzzy).map(\.id) == [1])
        #expect(list.search("ghostty", mode: .exact).map(\.id) == [1])
        #expect(list.search("", mode: .exact).map(\.id) == [2, 1])
    }
}

private func noImage(_: Data) -> (width: Int, height: Int)? { nil }

@Suite struct ClipDescriptionTests {
    @Test func filesAreNamed() {
        let one = ClipItem.describe([[rep(ClipType.fileURL, "file:///Users/me/notes.txt")]], text: "notes.txt", imageSize: noImage)
        #expect(one == (.files, "notes.txt"))
        let two = ClipItem.describe([[rep(ClipType.fileURL, "file:///a/x.png")], [rep(ClipType.fileURL, "file:///b/y%20z.pdf")]],
                                    text: nil, imageSize: noImage)
        #expect(two == (.files, "2 files: x.png, y z.pdf"))
    }

    @Test func textIsCondensedAndCut() {
        let long = String(repeating: "word ", count: 100)
        let (kind, title) = ClipItem.describe([[rep(ClipType.string, "x")]], text: "  a\n\n b\tc  ", imageSize: noImage)
        #expect(kind == .text && title == "a b c")
        #expect(ClipItem.describe([[rep(ClipType.string, long)]], text: long, imageSize: noImage).1.count == ClipItem.titleLimit)
    }

    @Test func imagesGetTheirSize() {
        let (kind, title) = ClipItem.describe([[rep(ClipType.png, bytes: 4)]], text: nil) { _ in (640, 480) }
        #expect(kind == .image && title == "Image 640×480")
        #expect(ClipItem.describe([[rep(ClipType.png, bytes: 4)]], text: nil, imageSize: noImage) == (.other, ClipType.png))
    }

    @Test func capturedTruncatesTheSearchText() {
        let text = String(repeating: "a", count: ClipItem.textSearchLimit + 10)
        let i = ClipItem.captured([[rep(ClipType.string, text)]], text: text, hash: "h", at: t0,
                                  app: "com.example", appName: "Example", imageSize: noImage)
        #expect(i.text?.count == ClipItem.textSearchLimit)
        #expect(i.copies == 1 && !i.pinned && i.firstCopied == t0 && i.lastCopied == t0 && i.app == "com.example")
    }
}

@Suite struct ClipImportPlanTests {
    @Test func skipsWhatIsHereAndRepeats() {
        let plan = ClipImportPlan(sourceHashes: ["a", "b", "c", "b", "d"], existing: ["c"])
        #expect(plan.toImport == [0, 1, 4])
        #expect(plan.duplicates == 2)
    }

    @Test func emptyHistoryTakesEverything() {
        #expect(ClipImportPlan(sourceHashes: ["a", "b"], existing: []) == ClipImportPlan(sourceHashes: ["a", "b"], existing: []))
        #expect(ClipImportPlan(sourceHashes: ["a", "b"], existing: []).toImport == [0, 1])
    }
}

@Suite struct ClipListingTests {
    @Test func textIsIDPinAndTitle() {
        #expect(ClipListing.text([item(3, "pinned one", pinned: true), item(1, "plain")]) == "3\t📌\tpinned one\n1\t\tplain")
    }

    @Test func jsonHasTheFields() throws {
        var i = item(7, "hello")
        i.app = "com.example"
        let data = Data(ClipListing.json([i]).utf8)
        let rows = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(rows.count == 1)
        #expect(rows[0]["id"] as? Int == 7)
        #expect(rows[0]["kind"] as? String == "text")
        #expect(rows[0]["app"] as? String == "com.example")
        #expect(rows[0]["text"] as? String == "hello")
        #expect(rows[0]["lastCopied"] as? String == "2023-11-14T22:13:20Z")
    }
}
