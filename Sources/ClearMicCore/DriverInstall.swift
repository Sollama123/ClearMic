import Foundation

/// Pure helpers for locating ClearMic's bundled virtual microphone driver and constructing the
/// macOS administrator-prompt install script. Kept free of AppKit and Process execution so they
/// can be unit-tested directly without admin privileges or a driver bundle on disk.
public enum DriverInstall {
    public static let bundleName = "ClearMicVirtualMic.driver"
    public static let destinationDirectory = "/Library/Audio/Plug-Ins/HAL"
    public static let destinationPath = "/Library/Audio/Plug-Ins/HAL/ClearMicVirtualMic.driver"
    public static let defaultPrompt =
        "ClearMic wants to install its own virtual microphone driver (one-time; nothing is downloaded)."
    public static let uninstallPrompt = "ClearMic wants to remove its virtual microphone driver."

    /// Candidate locations for ClearMic's driver bundle, in lookup priority order:
    ///   1. Embedded inside the app (`Contents/Resources/ClearMicVirtualMic.driver`).
    ///   2. Next to the app in a release folder (`driver/ClearMicVirtualMic.driver`).
    ///   3. Directly next to the app (`ClearMicVirtualMic.driver`).
    ///   4. Source checkout (`build/Driver/ClearMicVirtualMic.driver`), relative to
    ///      `.../build/DerivedData/Build/Products/<config>/ClearMic.app`.
    public static func candidateSourceURLs(bundleURL: URL, resourceURL: URL?) -> [URL] {
        var candidates: [URL] = []
        if let resourceURL {
            candidates.append(resourceURL.appendingPathComponent(bundleName))
        }
        let parent = bundleURL.deletingLastPathComponent()
        candidates.append(parent.appendingPathComponent("driver/\(bundleName)"))
        candidates.append(parent.appendingPathComponent(bundleName))
        // Walk from .../build/DerivedData/Build/Products/<config>/ClearMic.app up to .../build/.
        var buildRoot = bundleURL
        for _ in 0..<5 {
            buildRoot = buildRoot.deletingLastPathComponent()
        }
        candidates.append(buildRoot.appendingPathComponent("Driver/\(bundleName)"))
        return candidates
    }

    /// Returns the first candidate driver URL that exists according to `fileExists`.
    public static func findSourceURL(
        bundleURL: URL,
        resourceURL: URL?,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> URL? {
        candidateSourceURLs(bundleURL: bundleURL, resourceURL: resourceURL)
            .first { fileExists($0.path) }
    }

    /// Single-quotes a string for POSIX `sh`, escaping embedded single quotes safely.
    public static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Escapes backslashes and double quotes for embedding inside an AppleScript string literal.
    public static func appleScriptEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Builds the privileged shell command that copies `sourcePath` to `destinationPath`, fixes
    /// ownership and permissions, and restarts `coreaudiod`.
    public static func installShellCommand(
        sourcePath: String,
        destinationPath: String = DriverInstall.destinationPath
    ) -> String {
        let destDir = (destinationPath as NSString).deletingLastPathComponent
        let qDestDir = shellQuoted(destDir.isEmpty ? destinationDirectory : destDir)
        let qDest = shellQuoted(destinationPath)
        let qSrc = shellQuoted(sourcePath)
        // `&&`, not `;`: a failed copy must not be reported as a successful install.
        return [
            "mkdir -p \(qDestDir)",
            "rm -rf \(qDest)",
            "ditto \(qSrc) \(qDest)",
            "chown -R root:wheel \(qDest)",
            "chmod -R go-w \(qDest)",
            "{ killall coreaudiod || true; }",
        ].joined(separator: " && ")
    }

    /// Removes only ClearMic's own driver bundle and restarts `coreaudiod`.
    public static func uninstallShellCommand(destinationPath: String = DriverInstall.destinationPath) -> String {
        "rm -rf \(shellQuoted(destinationPath)) && { killall coreaudiod || true; }"
    }

    public static func uninstallAppleScript() -> String {
        adminAppleScript(command: uninstallShellCommand(), prompt: uninstallPrompt)
    }

    private static func adminAppleScript(command: String, prompt: String) -> String {
        "do shell script \"\(appleScriptEscaped(command))\" with administrator privileges with prompt \"\(appleScriptEscaped(prompt))\""
    }

    /// Wraps `installShellCommand` in an AppleScript `do shell script ... with administrator privileges`
    /// statement suitable for `/usr/bin/osascript -e`.
    public static func installAppleScript(
        sourcePath: String,
        destinationPath: String = DriverInstall.destinationPath,
        prompt: String = DriverInstall.defaultPrompt
    ) -> String {
        adminAppleScript(command: installShellCommand(sourcePath: sourcePath, destinationPath: destinationPath),
                         prompt: prompt)
    }

    /// True when `osascript`'s stderr indicates the user dismissed/cancelled the admin dialog.
    public static func isUserCancellation(stderr: String) -> Bool {
        stderr.contains("User canceled") || stderr.contains("-128")
    }

    /// Produces a user-facing error message for a failed driver install invocation.
    public static func failureMessage(exitStatus: Int32, stderr: String) -> String {
        let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if isUserCancellation(stderr: trimmed) {
            return "Cancelled. Nothing was changed."
        }
        let detail = trimmed.isEmpty ? "osascript exited \(exitStatus)" : trimmed
        return "The virtual microphone driver could not be changed: \(detail)"
    }
}
