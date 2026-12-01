// swift-tools-version: 6.2
//
// Swift 6 language mode (the default for tools 6.x): strict data-race checking is on for every target.
// Building needs Xcode 26 / Swift 6.2, which also provides the macOS 26 SDK the Liquid Glass UI is compiled
// against; the app still deploys back to macOS 14.
//
// TetherKitNext's graphical interface.
//
// Why SwiftPM rather than CMake or an Xcode project:
//   - CMake's Swift support exists only under the Ninja / Xcode generators, while this repository uses Unix
//     Makefiles, and switching generators would disturb the C++ build flow.
//   - An Xcode project file is hand-written XML that is unreadable in review and invites merge conflicts.
//   - SwiftPM needs only a Package.swift and `swift build`, which is also consistent with building from source.
//
// SwiftPM produces only the executables. The .app bundle is assembled by Scripts/build-gui.sh, which puts
// together the Info.plist, icon and embedded dylib.
//
// Finding libtetherkitnext: build the C++ side first; its products are in <repo>/build/lib. The path is passed
// through an environment variable:
//
//   export TETHERKITNEXT_LIB_DIR=$PWD/build/lib
//   swift build --package-path gui
//
// Scripts/build-gui.sh sets it up. When unset it falls back to the repository default build/lib, so a direct
// `swift build` inside the repository also works.
import Foundation
import PackageDescription

/// The directory where libtetherkitnext lives.
///
/// An absolute path is used: SwiftPM's working directory varies with how it is invoked, and a relative path
/// would give different results between `swift build --package-path gui` and `cd gui && swift build`.
let libraryDirectory: String = {
    if let fromEnvironment = ProcessInfo.processInfo.environment["TETHERKITNEXT_LIB_DIR"],
       !fromEnvironment.isEmpty {
        return fromEnvironment
    }
    // Package.swift is located in <repo>/gui, so ../build/lib is the default product directory.
    let packageDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    return packageDirectory
        .deletingLastPathComponent()
        .appendingPathComponent("build/lib")
        .path
}()

/// All the flags needed to link libtetherkitnext.
///
/// unsafeFlags is needed because SwiftPM has no safe interface for "add a library search path". This package
/// is the root package and is not depended on by others, so the restriction on unsafeFlags does not apply.
let tetherkitnextLinkerSettings: [LinkerSetting] = [
    .unsafeFlags([
        "-L\(libraryDirectory)",
        // rpath must be passed to the linker one segment at a time with -Xlinker. The gcc style "-Wl,-rpath,..."
        // would be taken by swiftc as its own argument and rejected with "unknown argument" at the driver level.
        //
        // The three rpaths each have a purpose, and the order matters (dyld tries them in declaration order):
        //   1. ../Frameworks: where the dylib is after being embedded in the .app;
        //   2. next to the executable: the helper is a bare executable with the dylib right beside it;
        //   3. the build product directory: so that `swift run` works directly during development.
        //
        // The build directory must come last: it is an absolute path that exists on the build machine. Earlier, the
        // packaged .app on that machine would still load the copy in the build directory, and the embedded copy
        // would never be verified; the problem would only show on another machine. (Scripts/build-gui.sh also
        // removes this rpath completely from release products.)
        "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
        "-Xlinker", "-rpath", "-Xlinker", "@executable_path",
        "-Xlinker", "-rpath", "-Xlinker", libraryDirectory,
    ]),
    .linkedLibrary("tetherkitnext"),
]

let package = Package(
    name: "TetherKitNextGUI",
    // macOS 14: @Observable and ContentUnavailableView need it. The command-line part still supports 13.3; the
    // two are independent products and need not be aligned.
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "TetherKitNextApp", targets: ["TetherKitNextApp"]),
        .executable(name: "tetherkitnext-helper", targets: ["TetherKitNextHelper"]),
    ],
    dependencies: [
        // Self-update (Sparkle 2): EdDSA-signed appcast, user-confirmed install and relaunch.
        // Pinned exactly; SwiftPM checks the binary's checksum from Sparkle's own manifest.
        // build-gui.sh embeds and re-signs Sparkle.framework; see SoftwareUpdater.swift.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        // The C ABI's module map. The header is a symbolic link to include/tetherkitnext/capi/tetherkitnext_c.h, so it
        // is always in sync with the C++ side and needs no generation step.
        .target(name: "CTetherKitNext"),

        // The XPC protocol and data models shared by the app and the helper. Both sides stay consistent through the
        // same source code instead of each copying its own.
        .target(name: "TetherKitNextIPC"),

        // The C ABI's Swift wrapper: translates tk_* into Swift types and errors.
        .target(name: "TetherKitNextCore",
                dependencies: ["CTetherKitNext", "TetherKitNextIPC"],
                linkerSettings: tetherkitnextLinkerSettings),

        // The privileged helper running as root.
        .executableTarget(name: "TetherKitNextHelper",
                          dependencies: ["TetherKitNextCore", "TetherKitNextIPC"]),

        // The SwiftUI app that users see (running as an ordinary user).
        .executableTarget(name: "TetherKitNextApp",
                          dependencies: ["TetherKitNextCore", "TetherKitNextIPC",
                                         "TetherKitNextUIModel",
                                         .product(name: "Sparkle", package: "Sparkle")]),

        // UI logic that deserves unit tests: sidebar composition and persisted-selection rules, interface traffic
        // sampling. A library of its own because an executable target cannot be @testable-imported. It has no
        // libtetherkitnext dependency, so its tests run without the C++ build.
        .target(name: "TetherKitNextUIModel", dependencies: ["TetherKitNextIPC"]),

        // Tests cover the pure-logic layers (TetherKitNextIPC, TetherKitNextUIModel): no hardware, no root.
        // Tests of sessions and interface configuration are on the C++ side (tests/test_capi.cc) and not repeated here.
        .testTarget(name: "TetherKitNextIPCTests", dependencies: ["TetherKitNextIPC"]),
        .testTarget(name: "TetherKitNextUIModelTests", dependencies: ["TetherKitNextUIModel"]),
    ])
