import PhasmaCore

/// Delivery options that extend the Core movie settings without changing the project format.
public struct RenderSettings: Hashable, Codable, Sendable {
    public enum ImageFormat: String, Hashable, Codable, Sendable {
        case png8, png16, tiff, jpeg, openEXR

        public var fileExtension: String {
            switch self {
            case .png8, .png16: "png"
            case .tiff: "tiff"
            case .jpeg: "jpg"
            case .openEXR: "exr"
            }
        }
    }

    public enum AudioFormat: String, Hashable, Codable, Sendable {
        case wav, aiff, aac
    }

    public enum Destination: Hashable, Codable, Sendable {
        case movie
        case imageSequence(ImageFormat)
        case still(ImageFormat)
        case gif
        case audio(AudioFormat)
    }

    public enum Resolution: Hashable, Codable, Sendable {
        /// Original composition size, or `movie.size` when specified.
        case full
        case half
        /// Fits the composition, centered, with its aspect ratio preserved.
        case custom(PixelSize)
    }

    public var movie: ExportSettings
    public var destination: Destination
    public var resolution: Resolution

    public init(movie: ExportSettings = ExportSettings(), destination: Destination = .movie, resolution: Resolution = .full) {
        self.movie = movie
        self.destination = destination
        self.resolution = resolution
    }
}

/// Common render queue deliveries.
public enum RenderPresets {
    public static let h264 = RenderSettings()
    public static let hevc10 = RenderSettings(movie: ExportSettings(container: .mov, videoCodec: .hevc10))
    public static let proRes422 = RenderSettings(movie: ExportSettings(container: .mov, videoCodec: .proRes422, audioCodec: .pcm24))
    public static let proRes4444 = RenderSettings(movie: ExportSettings(container: .mov, videoCodec: .proRes4444, audioCodec: .pcm24))
    public static let png = RenderSettings(destination: .imageSequence(.png8))
    public static let gif = RenderSettings(destination: .gif, resolution: .half)
    public static let wave = RenderSettings(movie: ExportSettings(audioCodec: .pcm24, includeVideo: false), destination: .audio(.wav))
}
