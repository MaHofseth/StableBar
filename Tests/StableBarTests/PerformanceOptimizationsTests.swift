import AppKit
import SwiftUI
import Testing
@testable import StableBar

@Test @MainActor func incrementalScriptUpdateRefreshesOnlyAffectedWidgetAndStillAppliesAndClearsOverrides() async throws {
    let json = #"""
    {"widgets":[{"id":"a","type":"script","command":"true","position":"left"},
                {"id":"b","type":"script","command":"true","position":"right"}]}
    """#
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    store.configuration = configuration
    let a = ScriptWidget()
    let b = ScriptWidget()
    store.widgetScripts.scripts = ["a": a, "b": b]
    store.barPresentation.preparePresentations()
    defer { store.stop() }

    let presentationA = try #require(store.barPresentation.presentations["a"])
    let presentationB = try #require(store.barPresentation.presentations["b"])

    // Updating a's own color updates only a's presentation.
    try a.accept(ScriptOutput.read(Data(##"{"text":"1","color":"#ff0000"}"##.utf8)))
    #expect(presentationA.style.base.foreground == HexColor(0xff0000ff))
    #expect(presentationB.style.base.foreground == nil)

    // Emitting a cross-widget override and barStyle triggers a full update.
    try a.accept(ScriptOutput.read(Data(##"{"text":"2","barStyle":{"opacity":0.5},"widgetStyles":{"b":{"foreground":"#00ff00"}}}"##.utf8)))
    #expect(presentationB.style.base.foreground == HexColor(0x00ff00ff))
    #expect(store.barPresentation.barStyle.opacity == 0.5)

    // Clearing the cross-widget override and barStyle restores b and barStyle.
    try a.accept(ScriptOutput.read(Data(#"{"text":"3"}"#.utf8)))
    #expect(presentationB.style.base.foreground == nil)
    #expect(store.barPresentation.barStyle.opacity == nil)
}

@Test func adaptiveHexColorReusesEqualColorInstance() {
    let first = HexColor(light: 0x112233ff, dark: 0xaabbccff)
    let second = HexColor(light: 0x112233ff, dark: 0xaabbccff)
    #expect(first.color == second.color)
}

@Test func hardShadowsWithZeroRadiusStayEnabledWhileUncoloredShadowsSkip() {
    let hardShadow = WidgetAppearance(WidgetStyle(shadowRadius: 0, shadowColor: HexColor(0x000000ff), shadowOffsetX: 2, shadowOffsetY: 2),
                                      defaults: WidgetStyle())
    let noShadow = WidgetAppearance(WidgetStyle(), defaults: WidgetStyle())
    #expect(hardShadow.hasShadow)
    #expect(!noShadow.hasShadow)
}

@Test func configurationValueFastDecodePreservesBooleansNumbersAndCollections() throws {
    let data = Data(#"""
    {"flag":true,"zero":0,"one":1,"ratio":2.5,"text":"ok","nothing":null,
     "names":["a","b"],"items":[{"id":"x","enabled":false}]}
    """#.utf8)
    let object = try JSONDecoder().decode([String: ConfigurationValue].self, from: data)
    #expect(try object["flag"]?.decoded(Bool.self) == true)
    #expect(try object["zero"]?.decoded(Double.self) == 0)
    #expect(try object["one"]?.decoded(Double.self) == 1)
    #expect(try object["ratio"]?.decoded(Double.self) == 2.5)
    #expect(try object["text"]?.decoded(String.self) == "ok")
    #expect(object["nothing"] == .null)
    #expect(try object["names"]?.decoded([String].self) == ["a", "b"])
    let items = try object["items"]?.decoded([[String: ConfigurationValue]].self)
    #expect(items?.count == 1)
    #expect(try items?[0]["id"]?.decoded(String.self) == "x")
    #expect(try items?[0]["enabled"]?.decoded(Bool.self) == false)
}

@Test func cachedClockFormattersMatchAcrossFormatsAndTimeZones() throws {
    let utc = try JSONDecoder().decode(WidgetConfiguration.self, from: Data(#"""
    {"id":"utc","type":"clock","format":"yyyy-MM-dd HH:mm:ss","timeZone":"UTC","position":"right"}
    """#.utf8))
    let tokyo = try JSONDecoder().decode(WidgetConfiguration.self, from: Data(#"""
    {"id":"tokyo","type":"clock","format":"yyyy-MM-dd HH:mm:ss","timeZone":"Asia/Tokyo","position":"right"}
    """#.utf8))
    let instant = Date(timeIntervalSince1970: 1_700_000_000)
    let firstUTC = utc.label(output: nil, activeApp: nil, date: instant)
    let secondUTC = utc.label(output: nil, activeApp: nil, date: instant)
    let firstTokyo = tokyo.label(output: nil, activeApp: nil, date: instant)
    // Formatters built like the cache's, so the user's locale and calendar don't matter.
    func formatted(_ pattern: String, in zone: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = pattern
        formatter.timeZone = TimeZone(identifier: zone)
        return formatter.string(from: instant)
    }
    #expect(firstUTC == secondUTC)
    #expect(firstUTC.text == formatted("yyyy-MM-dd HH:mm:ss", in: "UTC"))
    #expect(firstUTC.fields["date"] == formatted("yyyy-MM-dd", in: "UTC"))
    #expect(firstUTC.fields["time"] == formatted("HH:mm:ss", in: "UTC"))
    #expect(firstTokyo.text == formatted("yyyy-MM-dd HH:mm:ss", in: "Asia/Tokyo"))
    #expect(firstTokyo.text != firstUTC.text)
}

@Test @MainActor func temporaryTextShowsAnEmptyScriptWidgetUntilItRunsOut() async throws {
    let json = #"""
    {"widgets":[{"id":"a","type":"script","command":"true","position":"left"}]}
    """#
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    store.configuration = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
    let a = ScriptWidget()
    store.widgetScripts.scripts = ["a": a]
    store.barPresentation.preparePresentations()
    defer { store.stop() }
    let presentation = try #require(store.barPresentation.presentations["a"])
    let clock = TestClock()
    presentation.clock = clock

    try a.accept(ScriptOutput.read(Data(#"{"text":""}"#.utf8)))
    #expect(presentation.hidden)
    try a.accept(ScriptOutput.read(Data(#"{"text":"","temporary":{"fields":{"text":"Saved"},"duration":1}}"#.utf8)))
    #expect(presentation.temporaryFields == ["text": "Saved"])
    #expect(!presentation.hidden)

    try await clock.waitForSleepers()
    clock.advance(by: .seconds(1))
    try await awaitCondition { presentation.temporaryFields == nil }
    #expect(presentation.hidden)
}
