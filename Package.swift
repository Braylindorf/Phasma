// swift-tools-version: 6.2
import PackageDescription

// Phasma — an Apple silicon–native motion graphics and compositing app.
// Module graph (arrows = "depends on"):
//   PhasmaApp → PhasmaUI → PhasmaEngine → { PhasmaEval, PhasmaRender, PhasmaAudio, PhasmaMedia } → PhasmaCore
//   PhasmaEval → { PhasmaVector, PhasmaExpressions } → PhasmaCore
// PhasmaEval, PhasmaRender, PhasmaAudio and PhasmaMedia are siblings: none of them imports another.
// PhasmaVector and PhasmaExpressions import only PhasmaCore. PrismColor is the suite's first-party color engine.
let prismCore = Target.Dependency.product(name: "PrismColorCore", package: "PrismColor")
let prismMetal = Target.Dependency.product(name: "PrismColorMetal", package: "PrismColor")
let prismVideo = Target.Dependency.product(name: "PrismColorVideo", package: "PrismColor")

let engine: [Target.Dependency] = ["PhasmaCore", "PhasmaVector", "PhasmaExpressions", "PhasmaEval", "PhasmaMedia",
                                   "PhasmaRender", "PhasmaAudio", "PhasmaEngine"]

let package = Package(
    name: "Phasma",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Phasma", targets: ["PhasmaApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Braylindorf/PrismColor", exact: "1.0.0"),
    ],
    targets: [
        .target(name: "PhasmaCore", dependencies: [prismCore]),
        .target(name: "PhasmaVector", dependencies: ["PhasmaCore"]),
        .target(name: "PhasmaExpressions", dependencies: ["PhasmaCore"]),
        .target(name: "PhasmaEval", dependencies: ["PhasmaCore", "PhasmaVector", "PhasmaExpressions"]),
        .target(name: "PhasmaMedia", dependencies: ["PhasmaCore", prismCore, prismVideo]),
        // Metal shader sources live in Swift string literals and are compiled at launch,
        // so the app needs no resource bundle.
        .target(name: "PhasmaRender", dependencies: ["PhasmaCore", prismCore, prismMetal, prismVideo]),
        .target(name: "PhasmaAudio", dependencies: ["PhasmaCore"]),
        .target(name: "PhasmaEngine", dependencies: ["PhasmaCore", "PhasmaEval", "PhasmaMedia", "PhasmaRender", "PhasmaAudio"]),
        .target(
            name: "PhasmaUI",
            dependencies: engine,
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .executableTarget(
            name: "PhasmaApp",
            dependencies: ["PhasmaUI"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        // Synthetic movies, stills and tones for tests (written with AVFoundation directly, so it
        // depends on no workstream's code). Never linked into the app.
        .target(name: "PhasmaTestSupport", dependencies: ["PhasmaCore"]),

        .testTarget(name: "PhasmaCoreTests", dependencies: ["PhasmaCore"]),
        .testTarget(name: "PhasmaVectorTests", dependencies: ["PhasmaCore", "PhasmaVector"]),
        .testTarget(name: "PhasmaExpressionsTests", dependencies: ["PhasmaCore", "PhasmaExpressions"]),
        .testTarget(name: "PhasmaEvalTests", dependencies: ["PhasmaCore", "PhasmaVector", "PhasmaExpressions", "PhasmaEval"]),
        .testTarget(name: "PhasmaMediaTests", dependencies: ["PhasmaCore", "PhasmaMedia", "PhasmaTestSupport"]),
        .testTarget(name: "PhasmaRenderTests", dependencies: ["PhasmaCore", "PhasmaRender", "PhasmaTestSupport", prismCore, prismVideo]),
        .testTarget(name: "PhasmaAudioTests", dependencies: ["PhasmaCore", "PhasmaAudio", "PhasmaTestSupport"]),
        .testTarget(name: "PhasmaEngineTests", dependencies: engine + ["PhasmaTestSupport"]),
        .testTarget(name: "PhasmaUITests", dependencies: engine + ["PhasmaUI", "PhasmaTestSupport"]),
        // End to end: build a composition, animate, preview, save, reopen and export through the
        // public API of every module.
        .testTarget(name: "PhasmaIntegrationTests", dependencies: engine + ["PhasmaUI", "PhasmaTestSupport"]),
    ]
)
