import ClearMicCore
import Foundation
import XCTest

final class DriverInstallTests: XCTestCase {
    func testShellQuotedHandlesPlainSpacesAndSingleQuotes() {
        XCTAssertEqual(DriverInstall.shellQuoted(""), "''")
        XCTAssertEqual(DriverInstall.shellQuoted("/Applications/ClearMic.app"), "'/Applications/ClearMic.app'")
        XCTAssertEqual(
            DriverInstall.shellQuoted("/Users/Jane Doe/My Apps/ClearMic.app"),
            "'/Users/Jane Doe/My Apps/ClearMic.app'"
        )
        XCTAssertEqual(
            DriverInstall.shellQuoted("/Users/O'Brien/ClearMic.app"),
            "'/Users/O'\\''Brien/ClearMic.app'"
        )
        XCTAssertEqual(DriverInstall.shellQuoted("a'b'c"), "'a'\\''b'\\''c'")
    }

    func testAppleScriptEscapedHandlesBackslashesAndQuotes() {
        XCTAssertEqual(DriverInstall.appleScriptEscaped("plain"), "plain")
        XCTAssertEqual(DriverInstall.appleScriptEscaped("a\\b"), "a\\\\b")
        XCTAssertEqual(DriverInstall.appleScriptEscaped("say \"hi\""), "say \\\"hi\\\"")
        XCTAssertEqual(DriverInstall.appleScriptEscaped("c:\\\"x\""), "c:\\\\\\\"x\\\"")
    }

    func testInstallShellCommandContainsExpectedStepsAndQuotesPaths() {
        let src = "/Users/O'Brien/My Apps/ClearMic.app/Contents/Resources/ClearMicVirtualMic.driver"
        let cmd = DriverInstall.installShellCommand(sourcePath: src)
        XCTAssertTrue(cmd.contains("mkdir -p '/Library/Audio/Plug-Ins/HAL'"))
        XCTAssertTrue(cmd.contains("rm -rf '/Library/Audio/Plug-Ins/HAL/ClearMicVirtualMic.driver'"))
        XCTAssertTrue(cmd.contains("ditto '/Users/O'\\''Brien/My Apps/ClearMic.app/Contents/Resources/ClearMicVirtualMic.driver' '/Library/Audio/Plug-Ins/HAL/ClearMicVirtualMic.driver'"))
        XCTAssertTrue(cmd.contains("chown -R root:wheel '/Library/Audio/Plug-Ins/HAL/ClearMicVirtualMic.driver'"))
        XCTAssertTrue(cmd.contains("chmod -R go-w '/Library/Audio/Plug-Ins/HAL/ClearMicVirtualMic.driver'"))
        XCTAssertTrue(cmd.hasSuffix("{ killall coreaudiod || true; }"))
        XCTAssertFalse(cmd.contains(";" + " ditto"), "steps must be chained with && so a failed copy is reported")
        XCTAssertEqual(DriverInstall.uninstallShellCommand(),
                       "rm -rf '/Library/Audio/Plug-Ins/HAL/ClearMicVirtualMic.driver' && { killall coreaudiod || true; }")
    }

    func testInstallAppleScriptWrapsEscapedCommandAndPrompt() {
        let src = "/tmp/O'Brien dir/ClearMicVirtualMic.driver"
        let script = DriverInstall.installAppleScript(
            sourcePath: src,
            destinationPath: "/Library/Audio/Plug-Ins/HAL/ClearMicVirtualMic.driver",
            prompt: "Install \"ClearMic\" driver\\now?"
        )
        XCTAssertTrue(script.hasPrefix("do shell script \""))
        XCTAssertTrue(script.contains("with administrator privileges with prompt \"Install \\\"ClearMic\\\" driver\\\\now?\""))
        XCTAssertTrue(script.contains("ditto '/tmp/O'\\\\''Brien dir/ClearMicVirtualMic.driver'"))
        XCTAssertTrue(script.hasSuffix("\""))
    }

    func testCandidateSourceURLsFollowPriorityOrderAndWalkUpToBuildRoot() {
        let appURL = URL(fileURLWithPath: "/repo/build/DerivedData/Build/Products/Release/ClearMic.app")
        let resURL = appURL.appendingPathComponent("Contents/Resources")
        let candidates = DriverInstall.candidateSourceURLs(bundleURL: appURL, resourceURL: resURL)
        XCTAssertEqual(candidates.map(\.path), [
            "/repo/build/DerivedData/Build/Products/Release/ClearMic.app/Contents/Resources/ClearMicVirtualMic.driver",
            "/repo/build/DerivedData/Build/Products/Release/driver/ClearMicVirtualMic.driver",
            "/repo/build/DerivedData/Build/Products/Release/ClearMicVirtualMic.driver",
            "/repo/build/Driver/ClearMicVirtualMic.driver",
        ])

        let withoutResources = DriverInstall.candidateSourceURLs(bundleURL: appURL, resourceURL: nil)
        XCTAssertEqual(withoutResources.count, 3)
        XCTAssertEqual(withoutResources.last?.path, "/repo/build/Driver/ClearMicVirtualMic.driver")
    }

    func testFindSourceURLRespectsPriorityAndReturnsNilWhenMissing() {
        let appURL = URL(fileURLWithPath: "/repo/build/DerivedData/Build/Products/Debug/ClearMic.app")
        let resURL = appURL.appendingPathComponent("Contents/Resources")
        let siblingDriver = "/repo/build/DerivedData/Build/Products/Debug/driver/ClearMicVirtualMic.driver"
        let checkoutDriver = "/repo/build/Driver/ClearMicVirtualMic.driver"

        XCTAssertNil(DriverInstall.findSourceURL(bundleURL: appURL, resourceURL: resURL, fileExists: { _ in false }))
        XCTAssertEqual(
            DriverInstall.findSourceURL(
                bundleURL: appURL,
                resourceURL: resURL,
                fileExists: { $0 == checkoutDriver }
            )?.path,
            checkoutDriver
        )
        XCTAssertEqual(
            DriverInstall.findSourceURL(
                bundleURL: appURL,
                resourceURL: resURL,
                fileExists: { $0 == siblingDriver || $0 == checkoutDriver }
            )?.path,
            siblingDriver
        )
    }

    func testFindSourceURLWithTemporaryFilesystem() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("clearmic-driver-test-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }

        let appURL = root.appendingPathComponent("ClearMic.app")
        let resURL = appURL.appendingPathComponent("Contents/Resources")
        let embedded = resURL.appendingPathComponent(DriverInstall.bundleName)
        let sibling = root.appendingPathComponent("driver/\(DriverInstall.bundleName)")
        try fm.createDirectory(at: sibling, withIntermediateDirectories: true)

        XCTAssertEqual(DriverInstall.findSourceURL(bundleURL: appURL, resourceURL: resURL)?.path, sibling.path)

        try fm.createDirectory(at: embedded, withIntermediateDirectories: true)
        XCTAssertEqual(DriverInstall.findSourceURL(bundleURL: appURL, resourceURL: resURL)?.path, embedded.path)
    }

    func testCancellationDetectionAndFailureFormatting() {
        XCTAssertTrue(DriverInstall.isUserCancellation(stderr: "execution error: User canceled. (-128)"))
        XCTAssertTrue(DriverInstall.isUserCancellation(stderr: "User canceled"))
        XCTAssertTrue(DriverInstall.isUserCancellation(stderr: "error -128"))
        XCTAssertFalse(DriverInstall.isUserCancellation(stderr: "permission denied"))
        XCTAssertFalse(DriverInstall.isUserCancellation(stderr: ""))

        XCTAssertEqual(
            DriverInstall.failureMessage(exitStatus: 1, stderr: "  execution error: User canceled. (-128)\n"),
            "Cancelled. Nothing was changed."
        )
        XCTAssertEqual(
            DriverInstall.failureMessage(exitStatus: 2, stderr: "  ditto: Permission denied \n"),
            "The virtual microphone driver could not be changed: ditto: Permission denied"
        )
        XCTAssertEqual(
            DriverInstall.failureMessage(exitStatus: 127, stderr: "   "),
            "The virtual microphone driver could not be changed: osascript exited 127"
        )
    }
}

final class KeyEventFilterTests: XCTestCase {
    func testPlainLettersAreSwallowedWhenNotEditingText() {
        // 'a' (0), 's' (1), 'j' (38), 'm' (46) without modifiers
        for code: UInt16 in [0, 1, 38, 46] {
            XCTAssertTrue(
                KeyEventFilter.shouldSwallow(keyCode: code, hasShortcutModifier: false, isEditingText: false),
                "plain key code \(code) should be swallowed"
            )
        }
    }

    func testShortcutModifiersAlwaysPassThrough() {
        XCTAssertFalse(KeyEventFilter.shouldSwallow(keyCode: 46, hasShortcutModifier: true, isEditingText: false))
        XCTAssertFalse(KeyEventFilter.shouldSwallow(keyCode: 0, hasShortcutModifier: true, isEditingText: true))
    }

    func testEditingTextAlwaysPassesThrough() {
        XCTAssertFalse(KeyEventFilter.shouldSwallow(keyCode: 0, hasShortcutModifier: false, isEditingText: true))
        XCTAssertFalse(KeyEventFilter.shouldSwallow(keyCode: 46, hasShortcutModifier: false, isEditingText: true))
    }

    func testNavigationActivationAndFunctionKeysPassThrough() {
        for code in KeyEventFilter.passThroughKeyCodes {
            XCTAssertFalse(
                KeyEventFilter.shouldSwallow(keyCode: code, hasShortcutModifier: false, isEditingText: false),
                "pass-through key code \(code) must not be swallowed"
            )
        }
        // Spot-check Return (36), Tab (48), Space (49), Delete (51), Escape (53), Arrow Left (123).
        for code: UInt16 in [36, 48, 49, 51, 53, 123] {
            XCTAssertTrue(KeyEventFilter.passThroughKeyCodes.contains(code))
        }
    }
}
