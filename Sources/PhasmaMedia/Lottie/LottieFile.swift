import Foundation
import ImageIO
import PhasmaCore
import UniformTypeIdentifiers

struct LottieFile {
    let root: LottieObject
    let url: URL
    let archive: LottieArchive?
    let archiveWarnings: [String]
    static let maximumImageSize = 64 * 1024 * 1024

    init(_ url: URL) throws {
        self.url = url
        let scope = FileScope(url)
        defer { withExtendedLifetime(scope) {} }
        guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            throw PhasmaError("The Lottie file could not be opened.")
        }
        let json: Data
        var warnings: [String] = []
        if url.pathExtension.lowercased() == "lottie" {
            let zip = try LottieArchive(bytes)
            archive = zip
            guard let data = try zip.read("manifest.json", maximumSize: 1024 * 1024),
                  let manifest = try? JSONSerialization.jsonObject(with: data) as? LottieObject else {
                throw PhasmaError("The dotLottie archive has no readable manifest.")
            }
            let ids = manifest.objects("animations").compactMap { $0.string("id") }
            let preferred = manifest.object("initial")?.string("animation") ?? manifest.string("activeAnimationId")
            guard let id = preferred.flatMap({ ids.contains($0) ? $0 : nil }) ?? ids.first,
                  !id.isEmpty, !id.contains("/"), !id.contains("\\"),
                  let animation = try zip.read("a/\(id).json", maximumSize: Self.maximumImageSize)
                       ?? zip.read("animations/\(id).json", maximumSize: Self.maximumImageSize) else {
                throw PhasmaError("The dotLottie archive has no readable animation.")
            }
            json = animation
            if ids.count > 1 { warnings.append("The dotLottie archive contains other animations that were left out.") }
            if !manifest.objects("themes").isEmpty || !manifest.objects("stateMachines").isEmpty {
                warnings.append("The dotLottie archive's themes and state machines were left out.")
            }
        } else {
            archive = nil
            json = bytes
        }
        archiveWarnings = warnings
        guard let object = try? JSONSerialization.jsonObject(with: json) as? LottieObject,
              object["layers"] is [Any], let rate = object.number("fr").flatMap(lottieRate),
              Self.size(object) != nil, let start = object.number("ip"), let end = object.number("op"),
              end > start, let duration = LottieClock(rate: rate, origin: start).time(end), duration > .zero else {
            throw PhasmaError("The file does not contain a valid Lottie animation.")
        }
        root = object
    }

    static func size(_ object: LottieObject, width: String = "w", height: String = "h") -> PixelSize? {
        guard let w = object.integer(width), let h = object.integer(height),
              w > 0, h > 0, w <= Int(Int32.max), h <= Int(Int32.max) else { return nil }
        return PixelSize(width: w, height: h)
    }

    func image(_ object: LottieObject, rate: FrameRate, directory: URL?) throws -> MediaAsset? {
        guard let path = object.string("p"), !path.isEmpty else { return nil }
        let embedded: Data?
        let imageURL: URL?
        if path.hasPrefix("data:") {
            guard let comma = path.firstIndex(of: ","), path[..<comma].hasSuffix(";base64"),
                  path.utf8.count <= Self.maximumImageSize * 2 else { return nil }
            embedded = Data(base64Encoded: String(path[path.index(after: comma)...]))
            imageURL = nil
        } else {
            let prefix = object.string("u") ?? ""
            let separator = prefix.isEmpty || prefix.hasSuffix("/") ? "" : "/"
            guard let relative = (prefix + separator + path).removingPercentEncoding,
                  !relative.hasPrefix("/"), !relative.contains("\\"),
                  !relative.contains(":"), !relative.contains("\0"),
                  !relative.split(separator: "/").contains("..") else { return nil }
            if let archive {
                embedded = try archive.read(relative, maximumSize: Self.maximumImageSize)
                    ?? archive.read("i/" + path, maximumSize: Self.maximumImageSize)
                    ?? archive.read("images/" + path, maximumSize: Self.maximumImageSize)
                imageURL = nil
            } else {
                embedded = nil
                let base = url.deletingLastPathComponent().resolvingSymlinksInPath()
                let candidate = base.appendingPathComponent(relative).resolvingSymlinksInPath().standardizedFileURL
                guard candidate.pathComponents.starts(with: base.standardizedFileURL.pathComponents) else { return nil }
                imageURL = candidate
            }
        }
        let source: CGImageSource?
        if let embedded, embedded.count <= Self.maximumImageSize {
            source = CGImageSourceCreateWithData(embedded as CFData, nil)
        } else if let imageURL {
            source = CGImageSourceCreateWithURL(imageURL as CFURL, nil)
        } else { return nil }
        guard let source, let identifier = CGImageSourceGetType(source) as String?,
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = metadata[kCGImagePropertyPixelWidth] as? Int,
              let h = metadata[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        let destination: URL
        if let embedded {
            let folder = directory ?? url.deletingLastPathComponent()
                .appendingPathComponent(url.deletingPathExtension().lastPathComponent + " Media", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            destination = folder.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(LottieImageFormat(identifier)?.extensionName
                    ?? UTType(identifier)?.preferredFilenameExtension ?? "image")
            try embedded.write(to: destination, options: .atomic)
        } else if let imageURL { destination = imageURL }
        else { return nil }

        let size = PixelSize(width: w, height: h)
        let stream = VideoStreamInfo(encodedSize: size, displaySize: size, frameRate: rate,
                                     hasAlpha: metadata[kCGImagePropertyHasAlpha] as? Bool ?? false,
                                     color: .sRGB, isIntraOnly: true)
        let fileSize = embedded.map { Int64($0.count) }
            ?? Int64((try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let name = object.string("nm") ?? (path.hasPrefix("data:") ? object.string("id") ?? "Image" : (path as NSString).lastPathComponent)
        return MediaAsset(name: name, url: destination, kind: .image,
                          info: MediaInfo(duration: .zero, video: stream, fileSize: fileSize))
    }
}

/// ImageIO identifies these formats without asking the system for a type declaration.
enum LottieImageFormat: String {
    case png = "public.png"
    case jpeg = "public.jpeg"
    case gif = "com.compuserve.gif"
    case webp = "org.webmproject.webp"

    init?(_ identifier: String) { self.init(rawValue: identifier) }

    var extensionName: String {
        switch self {
        case .png: "png"
        case .jpeg: "jpg"
        case .gif: "gif"
        case .webp: "webp"
        }
    }

    var mime: String { self == .jpeg ? "image/jpeg" : "image/" + extensionName }
}
