// The surface renderer's decisions that need no screen.

import Foundation
import Testing
@testable import SlopcoderCore

@Suite struct SurfacePresentationTests {
    @Test func everyBasicCatalogIconHasASymbol() throws {
        let names = A2UISchemas.basicCatalogDocument["components"]["Icon"]["properties"]["name"]["oneOf"][0]["enum"].arrayValue.compactMap(\.string)
        #expect(names.count == 59)
        for name in names { #expect(SurfaceIcons.symbol(name) != nil, "no symbol for \(name)") }
        #expect(Set(SurfaceIcons.symbols.keys) == Set(names))
        #expect(SurfaceIcons.approximate.isSubset(of: Set(names)))
        #expect(SurfaceIcons.symbol("notAnIcon") == nil)
    }

    @Test func mediaUrlsFollowTheCatalogsRules() {
        let allowed = ["https://example.com/a.png", " http://example.com/a ", "data:image/png;base64,AAAA", "/artifacts/1/raw", "img/a.png"]
        for url in allowed { #expect(SurfaceMedia.allowed(url) != nil, "\(url) refused") }
        let refused = [
            "", "  ", "javascript:alert(1)", "file:///etc/passwd", "content://x", "blob:https://x/1", "ftp://example.com/a",
            "https:example.com", "https://", "//evil.example/a", "\\\\evil.example/a", "/\t/evil.example", "ht\ttps:example.com",
        ]
        for url in refused { #expect(SurfaceMedia.allowed(url) == nil, "\(url.debugDescription) allowed") }
        // The key rides only to the signed-in server.
        #expect(SurfaceMedia.source("https://s.example/x.png", baseUrl: "https://s.example")?.authed == true)
        #expect(SurfaceMedia.source("https://other.example/x.png", baseUrl: "https://s.example")?.authed == false)
        #expect(SurfaceMedia.stream("data:audio/mp3;base64,AAAA", baseUrl: nil) == nil)
    }

    @Test func datesRoundTripInEachMode() throws {
        #expect(SurfaceDates.mode(enableDate: true, enableTime: true) == .dateAndTime)
        #expect(SurfaceDates.mode(enableDate: false, enableTime: true) == .time)
        #expect(SurfaceDates.mode(enableDate: nil, enableTime: nil) == .date)
        let stamp = try #require(SurfaceDates.parse("2026-05-15T19:30:00Z"))
        #expect(SurfaceDates.format(stamp, .dateAndTime) == "2026-05-15T19:30:00Z")
        #expect(SurfaceDates.format(try #require(SurfaceDates.parse("2026-05-15T21:30:00+02:00")), .dateAndTime) == "2026-05-15T19:30:00Z")
        #expect(SurfaceDates.format(try #require(SurfaceDates.parse("2026-05-15")), .date) == "2026-05-15")
        #expect(SurfaceDates.format(try #require(SurfaceDates.parse("07:05")), .time) == "07:05")
        #expect(SurfaceDates.parse("next tuesday") == nil)
    }

    @Test func choicesToggleAndFilter() {
        #expect(SurfaceChoices.toggle(["a"], "b", exclusive: false) == ["a", "b"])
        #expect(SurfaceChoices.toggle(["a", "b"], "a", exclusive: false) == ["b"])
        #expect(SurfaceChoices.toggle(["a"], "b", exclusive: true) == ["b"])
        let options = SurfaceChoices.options([["label": "Email", "value": "email"], ["label": "SMS", "value": "sms"], "junk", ["value": 3]])
        #expect(options.map(\.value) == ["email", "sms", "3"])
        #expect(options.last?.label == "3")
        #expect(SurfaceChoices.filter(options, "MAIL").map(\.value) == ["email"])
        #expect(SurfaceChoices.filter(options, " ").count == 3)
    }

    @Test func slidersHoldTheirValueInRange() {
        let track = SurfaceSlider.track(min: 0, max: 1, steps: 4, value: 2)
        #expect(track.value == 1 && track.step == 0.25)
        let reversed = SurfaceSlider.track(min: 10, max: 1, steps: nil, value: 5)
        #expect(reversed.lower == 0 && reversed.upper == 100 && reversed.step == nil)
        #expect(SurfaceSlider.track(min: nil, max: nil, steps: nil, value: .nan).value == 0)
        #expect(SurfaceSlider.label(0.333333) == "0.33")
        #expect(SurfaceSlider.label(4) == "4")
    }

    @Test func textFieldVariants() {
        #expect(SurfaceTextField.kind(nil) == .shortText)
        #expect(SurfaceTextField.kind("longText") == .longText)
        #expect(SurfaceTextField.kind("number") == .number)
        #expect(SurfaceTextField.kind("obscured") == .obscured)
        #expect(SurfaceTextField.kind("somethingNew") == .shortText)
    }

    @Test func accessibilityComesFromTheResolvedEnvelope() throws {
        let result = A2UIOneShot.resolve(["version": "1.0", "createSurface": [
            "surfaceId": "s", "catalogId": .string(A2UISchemas.basicCatalogId),
            "components": [
                ["id": "root", "component": "Text", "text": "x",
                 "@accessibility": ["label": ["@path": "/name"], "description": "Says hello", "live": "polite", "hidden": true]],
            ],
            "dataModel": ["name": "Greeting"],
        ]], catalogs: [A2UIBasicCatalog.catalog])
        let node = try #require(result.tree?.rootNode)
        let attributes = SurfaceAccessibility(node)
        #expect(attributes.label == "Greeting")
        #expect(attributes.description == "Says hello")
        #expect(attributes.live == .polite)
        #expect(attributes.hidden)
    }

    @Test func aFocusedFieldIsKeptInView() {
        let viewport = ScrollViewport(offset: 0, height: 800, insetTop: 100, insetBottom: 300, contentHeight: 3000)
        // Visible content: 100..<500. A field at 600..<640 moves up into view.
        #expect(TranscriptScroll.keepingVisible(top: 600, bottom: 640, viewport) == 156)
        // Already in view: nothing to do.
        #expect(TranscriptScroll.keepingVisible(top: 200, bottom: 240, viewport) == nil)
        // Above the view: its top comes down to the top.
        let lower = ScrollViewport(offset: 1000, height: 800, insetTop: 100, insetBottom: 300, contentHeight: 3000)
        #expect(TranscriptScroll.keepingVisible(top: 900, bottom: 940, lower) == 784)
        // Taller than the view: its top.
        #expect(TranscriptScroll.keepingVisible(top: 1200, bottom: 2000, lower) == 1084)
    }

    @Test func containersCarryNoMargin() {
        #expect(!SurfaceLayout.carriesMargin("Row"))
        #expect(!SurfaceLayout.carriesMargin("Column"))
        #expect(SurfaceLayout.carriesMargin("Text"))
        #expect(SurfaceLayout.carriesMargin("Card"))
    }
}
