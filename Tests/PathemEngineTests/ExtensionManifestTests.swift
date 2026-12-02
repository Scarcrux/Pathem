import Foundation
import Testing

@testable import PathemEngine

@Suite struct ExtensionManifestTests {
    @Test func fullManifestRoundTrips() throws {
        let manifest = ExtensionManifest(
            id: "com.acme.pathem.superzip", name: "SuperZip", version: "1.2.0",
            minHostVersion: "0.8.0", teamID: "ABCDE12345", executable: "helper",
            contributes: .init(
                commands: [.init(id: "zip", title: "Super Zip", handler: "doZip")],
                columns: [.init(id: "ratio", title: "Ratio", handler: "ratio")],
                viewers: [
                    .init(id: "peek", title: "Peek", utis: ["public.zip-archive"], handler: "peek")
                ],
                menuItems: [.init(command: "zip", menu: "file")],
                keybindings: [.init(command: "zip", chord: "cmd+shift+z")],
                themes: [.init(id: "midnight", name: "Midnight", file: "themes/midnight.json")]))
        let data = try JSONEncoder().encode(manifest)
        #expect(try JSONDecoder().decode(ExtensionManifest.self, from: data) == manifest)
    }

    @Test func partialManifestDefaultsMissingSections() throws {
        // A manifest with no "contributes" and only some sections must still decode, with
        // the missing arrays defaulting to empty rather than failing the whole parse.
        let json = """
            { "id": "com.acme.pathem.mini", "name": "Mini", "version": "1.0.0",
              "executable": "mini", "contributes": { "commands": [
                { "id": "hi", "title": "Hi", "handler": "hi" } ] } }
            """
        let m = try JSONDecoder().decode(ExtensionManifest.self, from: Data(json.utf8))
        #expect(m.contributes.commands.count == 1)
        #expect(m.contributes.columns.isEmpty)
        #expect(m.contributes.themes.isEmpty)
        #expect(m.teamID == nil)
        #expect(m.minHostVersion == nil)
    }

    @Test func jsonValueRoundTripsAllCases() throws {
        let value: JSONValue = .object([
            "n": .null, "b": .bool(true), "i": .number(3), "f": .number(3.5),
            "s": .string("hi"), "a": .array([.number(1), .string("x")]),
        ])
        let data = try JSONEncoder().encode(value)
        #expect(try JSONDecoder().decode(JSONValue.self, from: data) == value)
    }

    @Test func rejectsDeepAndOversizedProtocolInput() {
        let deep = Data(
            (String(repeating: "[", count: 33) + "0" + String(repeating: "]", count: 33)).utf8)
        #expect(throws: ExtensionProtocol.MalformedResponse.self) {
            try ExtensionProtocol.checkJSON(deep)
        }
        #expect(throws: ExtensionProtocol.MalformedResponse.self) {
            try ExtensionProtocol.checkJSON(
                Data(repeating: 0x20, count: ExtensionProtocol.maximumBytes + 1))
        }
    }
}
