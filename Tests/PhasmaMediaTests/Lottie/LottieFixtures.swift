import Foundation
import PhasmaCore
import PhasmaMedia
import Testing

func lottieFixture(_ layers: String, extra: String = "", rate: String = "30", start: String = "0", end: String = "120") -> String {
    """
    {"v":"5.12.2","nm":"Lottie Fixture","fr":\(rate),"w":320,"h":180,"ip":\(start),"op":\(end),
     "ddd":0,"layers":[\(layers)]\(extra)}
    """
}

struct LottieFixtureFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: url) }

    func importJSON(_ fixture: String) throws -> LottieImport {
        let file = url.appendingPathComponent("fixture.json")
        try Data(fixture.utf8).write(to: file)
        #expect(Lottie.isAnimation(at: file))
        return try load(file)
    }

    func load(_ file: URL) throws -> LottieImport {
        let output = try Lottie.importAnimation(at: file, mediaDirectory: url.appendingPathComponent("Extracted"))
        #expect(project(output).validate().isEmpty)
        return output
    }

    func project(_ result: LottieImport) -> Project {
        var project = Project()
        project.compositions = result.compositions
        project.assets = result.assets
        return project
    }

    func roundTrip(_ result: LottieImport, expectedWarnings: Bool = false) throws -> LottieImport {
        let file = url.appendingPathComponent("roundtrip.json")
        let warnings = try Lottie.export(compositionID: result.compositionID, project: project(result), to: file)
        if !expectedWarnings { #expect(warnings.isEmpty, Comment(rawValue: warnings.joined(separator: "\n"))) }
        let copy = try load(file)
        try sameModel(result, copy)
        return copy
    }

    func sameModel(_ original: LottieImport, _ copy: LottieImport) throws {
        #expect(original.compositions.count == copy.compositions.count)
        #expect(original.assets.count == copy.assets.count)
        let first = try snapshot(original)
        let second = try snapshot(copy)
        #expect(first == second)
    }

    private func snapshot(_ result: LottieImport) throws -> String {
        var ids: [String: String] = [:]
        for (index, comp) in result.compositions.enumerated() {
            ids[comp.id.uuidString] = "composition-\(index)"
            for (layerIndex, layer) in comp.layers.enumerated() {
                ids[layer.id.uuidString] = "layer-\(index)-\(layerIndex)"
            }
        }
        for (index, asset) in result.assets.enumerated() { ids[asset.id.uuidString] = "asset-\(index)" }
        func normalize(_ value: Any) -> Any {
            if let object = value as? [String: Any] {
                return object.filter { !["id", "url", "bookmark"].contains($0.key) }.mapValues(normalize)
            }
            if let list = value as? [Any] { return list.map(normalize) }
            if let string = value as? String { return ids[string] ?? string }
            if let number = value as? Double, number.isFinite, abs(number) < 1e8 {
                // Inverse division and multiplication can differ in the last few binary bits.
                return (number * 1e8).rounded() / 1e8
            }
            return value
        }
        let encoder = JSONEncoder()
        let comps = try JSONSerialization.jsonObject(with: encoder.encode(result.compositions))
        let assets = try JSONSerialization.jsonObject(with: encoder.encode(result.assets))
        let json = try JSONSerialization.data(withJSONObject: [normalize(comps), normalize(assets)], options: [.sortedKeys])
        return String(decoding: json, as: UTF8.self)
    }
}
