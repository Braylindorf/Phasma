import AVFoundation
import Darwin
import Foundation
import PhasmaCore

/// An output error phrased without a system diagnostic that might name a temporary file.
package enum OutputWriteIssue: Sendable {
    case space, permissions, missingFolder, other

    package static func classify(_ error: any Error) -> Self {
        if let issue = error as? MovieWriteIssue { return issue.issue }
        var candidate: NSError? = error as NSError
        for _ in 0..<8 {
            guard let issue = candidate else { break }
            switch (issue.domain, issue.code) {
            case (NSPOSIXErrorDomain, Int(ENOSPC)), (NSPOSIXErrorDomain, Int(EDQUOT)),
                 (AVFoundationErrorDomain, AVError.Code.diskFull.rawValue),
                 (NSCocoaErrorDomain, CocoaError.fileWriteOutOfSpace.rawValue):
                return .space
            case (NSPOSIXErrorDomain, Int(EACCES)), (NSPOSIXErrorDomain, Int(EPERM)), (NSPOSIXErrorDomain, Int(EROFS)),
                 (NSCocoaErrorDomain, CocoaError.fileWriteNoPermission.rawValue),
                 (NSCocoaErrorDomain, CocoaError.fileWriteVolumeReadOnly.rawValue):
                return .permissions
            case (NSPOSIXErrorDomain, Int(ENOENT)), (NSPOSIXErrorDomain, Int(ENOTDIR)),
                 (NSCocoaErrorDomain, CocoaError.fileNoSuchFile.rawValue),
                 (NSCocoaErrorDomain, CocoaError.fileReadNoSuchFile.rawValue):
                return .missingFolder
            default: candidate = issue.userInfo[NSUnderlyingErrorKey] as? NSError
            }
        }
        return .other
    }

    package func error(operation: String, name: String, recovery: String) -> PhasmaError {
        let action = switch self {
        case .space: "Free space on the destination volume or choose another folder."
        case .permissions: "Choose a folder you can write to."
        case .missingFolder: "Choose an existing destination folder."
        case .other: recovery
        }
        return PhasmaError("Couldn’t \(operation) “\(name)”. \(action)")
    }
}

/// Retains the recovery category for the staged export while keeping direct MovieWriter callers' errors readable.
struct MovieWriteIssue: LocalizedError, Sendable {
    let issue: OutputWriteIssue
    let operation: String
    let name: String

    var errorDescription: String? {
        issue.error(operation: operation, name: name, recovery: "Choose a compatible codec or smaller output size and try again.").description
    }
}
