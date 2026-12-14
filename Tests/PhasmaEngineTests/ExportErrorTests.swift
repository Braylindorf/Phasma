import Darwin
import Foundation
import PhasmaCore
import PhasmaMedia
import PhasmaTestSupport
import Testing
@testable import PhasmaEngine

struct ExportErrorTests {
    @Test func missingAndUnwritableDestinationsNameTheOutputAndRecovery() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let missing = directory.appending(path: "missing").appending(path: "delivery.mp4")
        let missingError = try await failedExport(to: missing)
        #expect(missingError.contains("prepare the destination"))
        #expect(missingError.contains("existing destination folder"))

        let restricted = directory.appending(path: "restricted")
        try FileManager.default.createDirectory(at: restricted, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: restricted.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: restricted.path) }
        let permissionError = try await failedExport(to: restricted.appending(path: "delivery.mp4"))
        #expect(permissionError.contains("prepare the destination"))
        #expect(permissionError.contains("folder you can write to"))
    }

    @Test func writerSetupFailurePreservesAnExistingDelivery() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appending(path: "delivery.mp4")
        let existing = Data([12, 34, 56])
        try existing.write(to: target)
        let message = try await failedExport(to: target, settings: ExportSettings(videoBitRate: 0, includeAudio: false))
        #expect(message.contains("encode the movie"))
        #expect(message.contains("compatible codec or output size"))
        #expect(try Data(contentsOf: target) == existing)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [target.lastPathComponent])
    }

    @Test func nestedDiskFullErrorOmitsTheStagingPath() {
        let underlying = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC),
                                 userInfo: [NSFilePathErrorKey: "/private/tmp/.phasma-render-hidden/delivery.mp4"])
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
                              userInfo: [NSUnderlyingErrorKey: underlying])
        let problem = OutputWriteIssue.classify(wrapped)
        let error = problem.error(operation: "encode the movie", name: "delivery.mp4", recovery: "Try again.")
        #expect(error.description.contains("Free space"))
        #expect(error.description.contains("encode the movie “delivery.mp4”"))
        #expect(!error.description.contains(".phasma-render"))
    }

    private func failedExport(to url: URL, settings: ExportSettings = ExportSettings(includeAudio: false)) async throws -> String {
        let (project, id) = movingSquareProject()
        do {
            try await Exporter.export(compositionID: id, project: project, settings: settings, to: url, services: try EngineServices())
            Issue.record("Expected the export to fail")
            return ""
        } catch let issue as PhasmaError {
            #expect(issue.description.contains(url.lastPathComponent))
            #expect(!issue.description.contains(".phasma-render"))
            #expect(!issue.description.contains(url.deletingLastPathComponent().path))
            return issue.description
        }
    }
}
