import Foundation
import Security

/// Locates `adb` and `scrcpy` strictly in trusted locations:
///  1. Bundled inside `DroidLink.app/Contents/Helpers` (verified against macOS code signature),
///  2. Apple Silicon / Intel Homebrew (`/opt/homebrew/` or `/usr/local/Homebrew/`).
/// Never searches `$PATH`.
enum ToolLocator {

    static let trustedPrefixes = ["/opt/homebrew/", "/usr/local/Cellar/", "/usr/local/Caskroom/", "/usr/local/bin/"]

    struct BuiltInTools {
        let helpers: URL
        let engineFiles: URL
        let usable: Bool

        init(appAt app: URL) {
            helpers = app.appendingPathComponent("Contents/Helpers", isDirectory: true).resolvingSymlinksInPath()
            engineFiles = app.appendingPathComponent("Contents/Resources/Engine", isDirectory: true)
                .resolvingSymlinksInPath()
            usable = FileManager.default.fileExists(atPath: helpers.path) && BuiltInTools.isExactlyAsSigned(app)
        }

        static func isExactlyAsSigned(_ app: URL) -> Bool {
            var code: SecStaticCode?
            guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
            let checks = SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
            return SecStaticCodeCheckValidity(code, checks, nil) == errSecSuccess
        }

        func tool(_ name: String) -> URL? {
            guard usable else { return nil }
            return ToolLocator.verifiedExecutable(atPath: helpers.appendingPathComponent(name).path,
                                                  allowedPrefixes: [helpers.path + "/"])
        }

        var environment: [String: String] {
            let server = engineFiles.appendingPathComponent("scrcpy-server")
            guard tool("scrcpy") != nil, FileManager.default.fileExists(atPath: server.path) else { return [:] }
            return ["SCRCPY_SERVER_PATH": server.path, "SCRCPY_ICON_DIR": engineFiles.path]
        }
    }

    static let builtIn = BuiltInTools(appAt: Bundle.main.bundleURL)
    static let builtInEnvironment = builtIn.environment
    static var usesBuiltInScrcpy: Bool { !builtInEnvironment.isEmpty }

    static func findScrcpy() -> URL? {
        builtIn.tool("scrcpy") ?? firstTrusted(["/opt/homebrew/bin/scrcpy", "/usr/local/bin/scrcpy"])
    }

    static func findPing() -> URL? {
        verifiedExecutable(atPath: "/sbin/ping", allowedPrefixes: ["/sbin/"])
    }

    static func findADB() -> URL? {
        if let included = builtIn.tool("adb") { return included }
        var candidates = ["/opt/homebrew/bin/adb", "/usr/local/bin/adb"]

        for caskRoot in ["/opt/homebrew/Caskroom/android-platform-tools",
                         "/usr/local/Caskroom/android-platform-tools"] {
            if let versions = try? FileManager.default.contentsOfDirectory(atPath: caskRoot) {
                let newestFirst = versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                for version in newestFirst {
                    candidates.append("\(caskRoot)/\(version)/platform-tools/adb")
                }
            }
        }
        return firstTrusted(candidates)
    }

    private static func firstTrusted(_ paths: [String]) -> URL? {
        for path in paths {
            if let url = verifiedExecutable(atPath: path) { return url }
        }
        return nil
    }

    static func verifiedExecutable(atPath path: String,
                                   allowedPrefixes: [String] = trustedPrefixes) -> URL? {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let realPath = resolved.path
        guard allowedPrefixes.contains(where: { realPath.hasPrefix($0) }) else { return nil }

        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: realPath, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              fm.isExecutableFile(atPath: realPath) else { return nil }

        if let attributes = try? fm.attributesOfItem(atPath: realPath),
           let permissions = attributes[.posixPermissions] as? NSNumber,
           permissions.intValue & 0o002 != 0 {
            return nil
        }
        return resolved
    }
}
