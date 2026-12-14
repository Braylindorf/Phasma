import Foundation

extension MediaLibrary {
    /// True once active decodes, read-ahead, conforming, thumbnails, and proxy jobs have returned.
    package var isQuiescent: Bool {
        pictures.isIdle && sound.isIdle && proxyQueue.isIdle && thumbnailWork.wait(timeout: .now()) == .success
    }
}
