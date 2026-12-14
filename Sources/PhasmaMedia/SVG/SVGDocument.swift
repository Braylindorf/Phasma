import Foundation
import PhasmaCore

final class SVGElement {
    let name: String
    let attributes: [String: String]
    weak var parent: SVGElement?
    var children: [SVGElement] = []
    var text = ""
    let attributeBytes: Int

    init(_ name: String, _ attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
        attributeBytes = attributes.values.reduce(0) { $0 + $1.utf8.count }
    }

    var id: String? { attributes["id"] }
    var href: String? { attributes["href"] ?? attributes["xlink:href"] }
    var description: String {
        id.map { "<\(name)> with id “\($0.prefix(80))”" } ?? "<\(name)>"
    }

    func displayName(_ fallback: String) -> String {
        let title = children.first { $0.name == "title" }?.text
        return [attributes["inkscape:label"], attributes["data-name"], id, title]
            .compactMap { $0?.svgTrimmed }.first { !$0.isEmpty } ?? fallback
    }
}

final class SVGDocument: NSObject, XMLParserDelegate {
    private static let namespace = "http://www.w3.org/2000/svg"
    private static let byteLimit = 16 * 1024 * 1024
    private var stack: [SVGElement] = []
    private var namespaces: [String: [String]] = [:]
    private var root: SVGElement?
    private var count = 0
    private var failure: PhasmaError?

    static func read(_ url: URL) throws -> SVGElement {
        guard url.isFileURL, (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let file = try? FileHandle(forReadingFrom: url) else {
            throw PhasmaError("The SVG file could not be opened.")
        }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: byteLimit + 1), !data.isEmpty else {
            throw PhasmaError("The SVG file is empty or could not be read.")
        }
        guard data.count <= byteLimit else { throw PhasmaError("The SVG file is too large to import.") }
        try checkProlog(data)

        let reader = SVGDocument()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let complete = parser.parse()
        if let failure = reader.failure { throw failure }
        guard complete, let root = reader.root else {
            throw PhasmaError("The SVG file contains malformed or incomplete XML.")
        }
        return root
    }

    // Keep historical external SVG doctypes (their declarations are never loaded), but refuse
    // internal subsets before XMLParser can see entity declarations or perform any expansion.
    private static func checkProlog(_ data: Data) throws {
        let head = Array(data.prefix(4))
        let encoding: String.Encoding
        if head.starts(with: [0xff, 0xfe, 0, 0]) || head.starts(with: [0, 0, 0xfe, 0xff])
            || head.starts(with: [0, 0, 0, 60]) || head.starts(with: [60, 0, 0, 0]) {
            throw PhasmaError("The SVG file uses an unsupported XML encoding.")
        } else if head.starts(with: [0xff, 0xfe]) || head.starts(with: [60, 0]) {
            encoding = .utf16LittleEndian
        } else if head.starts(with: [0xfe, 0xff]) || head.starts(with: [0, 60]) {
            encoding = .utf16BigEndian
        } else {
            encoding = .utf8
        }
        guard let decoded = String(data: data, encoding: encoding), !decoded.utf8.contains(0) else {
            throw PhasmaError("The SVG file uses an unsupported or invalid XML encoding.")
        }
        var rest = decoded[...]
        while true {
            rest = rest.drop(while: { $0.isWhitespace || $0 == "\u{feff}" })
            if rest.hasPrefix("<?"), let end = rest.range(of: "?>") {
                if rest.hasPrefix("<?xml"), rest.dropFirst(5).first?.isWhitespace == true,
                   let match = rest[..<end.lowerBound].range(
                    of: #"encoding\s*=\s*["'][^"']+["']"#, options: .regularExpression
                ) {
                    let declaration = rest[match]
                    if let quotation = declaration.firstIndex(where: { $0 == "\"" || $0 == "'" }) {
                        let name = declaration[declaration.index(after: quotation)...].dropLast().lowercased()
                        guard ["utf-8", "utf-16", "utf-16le", "utf-16be", "us-ascii"].contains(name) else {
                            throw PhasmaError("The SVG file uses an unsupported XML encoding.")
                        }
                    }
                }
                rest = rest[end.upperBound...]
            }
            else if rest.hasPrefix("<!--"), let end = rest.range(of: "-->") { rest = rest[end.upperBound...] }
            else if rest.hasPrefix("<!DOCTYPE") {
                var quote: Character?
                var end = rest.startIndex
                for index in rest.indices {
                    let character = rest[index]
                    if let active = quote {
                        if character == active { quote = nil }
                    } else if character == "\"" || character == "'" { quote = character }
                    else if character == "[" { throw PhasmaError("The SVG file contains an XML entity declaration.") }
                    else if character == ">" { end = rest.index(after: index); break }
                }
                guard end != rest.startIndex else { return }
                rest = rest[end...]
            } else { return }
        }
    }

    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        namespaces[prefix, default: []].append(namespaceURI)
    }

    func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
        _ = namespaces[prefix]?.popLast()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        let isSVG = namespaceURI == nil || namespaceURI == "" || namespaceURI == Self.namespace
        if root == nil, elementName != "svg" || !isSVG {
            failure = PhasmaError("The file does not contain an SVG document.")
            parser.abortParsing()
            return
        }
        count += 1
        guard count <= 50_000, stack.count < 64 else {
            failure = PhasmaError("The SVG file has too many elements or is nested too deeply.")
            parser.abortParsing()
            return
        }
        let foreignName = qualifiedName.flatMap { $0.contains(":") ? $0 : nil } ?? "foreign \(elementName)"
        var normalized = attributes
        for (key, value) in attributes {
            guard let colon = key.firstIndex(of: ":"), let namespace = namespaces[String(key[..<colon])]?.last else { continue }
            let localName = key[key.index(after: colon)...]
            if namespace == "http://www.w3.org/1999/xlink", localName == "href" { normalized["xlink:href"] = value }
            if namespace == "http://www.inkscape.org/namespaces/inkscape", localName == "label" {
                normalized["inkscape:label"] = value
            }
        }
        let node = SVGElement(isSVG ? elementName : foreignName, normalized)
        if let parent = stack.last {
            node.parent = parent
            parent.children.append(node)
        } else { root = node }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        _ = stack.popLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if let node = stack.last, node.name == "title" || node.name == "style" { node.text += string }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let text = String(data: CDATABlock, encoding: .utf8) { self.parser(parser, foundCharacters: text) }
    }
}

extension StringProtocol {
    var svgTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
