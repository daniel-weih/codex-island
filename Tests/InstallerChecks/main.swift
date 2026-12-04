import Darwin
import Foundation

@main
enum InstallerChecks {
    static func main() throws {
        let fm = FileManager.default
        guard CommandLine.arguments.count == 2 else { print("Expected a temporary fixture directory"); exit(1) }
        // The shell runner owns this directory and removes it even if a check exits early.
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        var passed = 0

        func fixture(_ app: URL, marker: String, id: String = AppInstaller.bundleIdentifier,
                     executableName: String = AppInstaller.executableName) throws {
            let macOS = app.appendingPathComponent("Contents/MacOS")
            try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: [
                "CFBundleIdentifier": id, "CFBundlePackageType": "APPL", "CFBundleExecutable": executableName,
                "CFBundleVersion": "1"
            ], format: .xml, options: 0)
            try data.write(to: app.appendingPathComponent("Contents/Info.plist"))
            let executable = macOS.appendingPathComponent(executableName)
            try Data(marker.utf8).write(to: executable)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        }
        func marker(_ app: URL, executableName: String = AppInstaller.executableName) -> String? {
            try? String(contentsOf: app.appendingPathComponent("Contents/MacOS/\(executableName)"), encoding: .utf8)
        }
        func require(_ condition: Bool, _ message: String) {
            guard condition else { print("FAIL: \(message)"); exit(1) }
        }
        func expectFailure(_ body: () throws -> Void) {
            do { try body(); print("FAIL: Expected installation to fail"); exit(1) } catch {}
        }
        func scenario(_ name: String, existing: Bool = true,
                      _ test: (URL, URL, inout AppInstaller) throws -> Void) throws {
            print("Checking \(name)")
            let directory = root.appendingPathComponent(name)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let source = directory.appendingPathComponent("source/x-island.app")
            let destination = directory.appendingPathComponent(AppInstaller.appName)
            try fixture(source, marker: "new")
            if existing { try fixture(destination, marker: "old") }
            var installer = AppInstaller()
            installer.validate = { _ = try AppInstaller.bundleExecutable($0) }
            installer.checkResources = { _ in }
            try test(source, destination, &installer)
            passed += 1
        }
        let injected = InstallationError(message: "Injected failure")
        try scenario("destination-inside-source", existing: false) { source, _, installer in
            var validated = false
            installer.validate = { _ in validated = true; throw injected }
            let alias = source.deletingLastPathComponent().appendingPathComponent("payload-alias")
            try fm.createSymbolicLink(at: alias, withDestinationURL: source.appendingPathComponent("Contents"))
            guard let resolved = realpath(source.path, nil) else {
                throw InstallationError(message: "Could not resolve the fixture source")
            }
            defer { free(resolved) }
            let physicalSource = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            var parents = [source, source.appendingPathComponent("nested"),
                           physicalSource.appendingPathComponent("missing/nested"), alias.appendingPathComponent("missing/nested")]
            let otherCase = physicalSource.deletingLastPathComponent().appendingPathComponent(source.lastPathComponent.lowercased())
            if fm.fileExists(atPath: otherCase.path) {
                parents.append(otherCase.appendingPathComponent("missing/nested"))
            }
            for parent in parents {
                expectFailure { try installer.install(from: source, to: parent.appendingPathComponent(AppInstaller.appName)) }
            }
            require(!validated, "a destination inside its payload is rejected before staging or validation")
            require(marker(source) == "new", "an invalid destination preserves the source bundle")
        }
        try scenario("fresh", existing: false) { source, destination, installer in
            try installer.install(from: source, to: destination)
            require(marker(destination) == "new", "fresh installation")
            require(marker(source) == "new", "source is untouched")
        }
        try scenario("rename-previous-app", existing: false) { source, destination, installer in
            let previous = destination.deletingLastPathComponent().appendingPathComponent(AppInstaller.previousAppName)
            try fixture(previous, marker: "previous", executableName: AppInstaller.previousExecutableName)
            var stopped = false
            installer.stopApplication = { url in
                require(url.standardizedFileURL.path == previous.standardizedFileURL.path, "stop the app at its original path")
                require(marker(previous, executableName: AppInstaller.previousExecutableName) == "previous",
                        "previous app is available until the replacement has been validated")
                stopped = true
            }
            try installer.install(from: source, to: destination)
            require(stopped && marker(destination) == "new", "install under the new name")
            require(!fm.fileExists(atPath: previous.path), "remove the previous application path after upgrading")
            require(marker(source) == "new", "renaming the installation preserves the payload")
        }
        try scenario("rollback-previous-name", existing: false) { source, destination, installer in
            let previous = destination.deletingLastPathComponent().appendingPathComponent(AppInstaller.previousAppName)
            try fixture(previous, marker: "previous", executableName: AppInstaller.previousExecutableName)
            installer.rename = { from, to, flags in
                if flags == UInt32(RENAME_EXCL) && to.standardizedFileURL.path == destination.standardizedFileURL.path {
                    throw injected
                }
                try AppInstaller.renameItem(from, to, flags)
            }
            expectFailure { try installer.install(from: source, to: destination) }
            require(marker(previous, executableName: AppInstaller.previousExecutableName) == "previous",
                    "a failed move restores the previous app at its original path")
            require(!fm.fileExists(atPath: destination.path), "a failed move leaves no duplicate app")
        }
        try scenario("unrelated-previous-name", existing: false) { source, destination, installer in
            let previous = destination.deletingLastPathComponent().appendingPathComponent(AppInstaller.previousAppName)
            try fixture(previous, marker: "unrelated", id: "example.other", executableName: AppInstaller.previousExecutableName)
            try installer.install(from: source, to: destination)
            require(marker(destination) == "new", "a different bundle does not block installation")
            require(marker(previous, executableName: AppInstaller.previousExecutableName) == "unrelated",
                    "a different bundle at the legacy name is preserved")
        }
        try scenario("update") { source, destination, installer in
            var stopped = false
            installer.stopApplication = { _ in
                require(marker(destination) == "old", "old app stays installed until termination")
                stopped = true
            }
            try installer.install(from: source, to: destination)
            require(stopped && marker(destination) == "new", "update stops and replaces old app")
            let identity = try AppInstaller.identity(destination)
            installer.stopApplication = { _ in fatalError("A repeated install must not stop the running app") }
            installer.rename = { _, _, _ in fatalError("A repeated install must not replace the app") }
            require(try installer.install(from: source, to: destination) == .alreadyInstalled, "repeat is a no-op")
            require(try AppInstaller.identity(destination) == identity, "repeat keeps the installed bundle in place")
        }
        try scenario("identical-install") { source, destination, installer in
            try fm.removeItem(at: destination)
            try fm.copyItem(at: source, to: destination)
            let identity = try AppInstaller.identity(destination)
            installer.stopApplication = { _ in fatalError("An identical app must not be terminated") }
            installer.rename = { _, _, _ in fatalError("An identical app must not be replaced") }
            require(try installer.install(from: source, to: destination) == .alreadyInstalled, "identical payload skips installation")
            require(try AppInstaller.identity(destination) == identity, "identical install preserves inode")
        }
        try scenario("same-version-new-code") { source, destination, installer in
            require(try installer.install(from: source, to: destination) == .installed, "same version with different code still updates")
            require(marker(destination) == "new", "same-version update installs new executable")
        }
        try scenario("same-version-new-resource") { source, destination, installer in
            try fm.removeItem(at: destination)
            try fm.copyItem(at: source, to: destination)
            let resource = "Contents/resource.txt"
            try Data("new resource".utf8).write(to: source.appendingPathComponent(resource))
            try Data("old resource".utf8).write(to: destination.appendingPathComponent(resource))
            require(try installer.install(from: source, to: destination) == .installed, "resource changes still update")
            require(try Data(contentsOf: destination.appendingPathComponent(resource)) == Data("new resource".utf8), "resource replaced")
        }
        try scenario("identical-bytes-invalid-permissions") { source, destination, installer in
            try fm.removeItem(at: destination)
            try fm.copyItem(at: source, to: destination)
            let executable = destination.appendingPathComponent("Contents/MacOS/x-island")
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: executable.path)
            require(try installer.install(from: source, to: destination) == .installed, "invalid installed app is repaired despite identical bytes")
            require(fm.isExecutableFile(atPath: executable.path), "executable permissions restored")
        }
        try scenario("identical-target-changed") { source, destination, installer in
            try fm.removeItem(at: destination)
            try fm.copyItem(at: source, to: destination)
            installer.validate = { app in
                _ = try AppInstaller.bundleExecutable(app)
                if app.resolvingSymlinksInPath().path == destination.resolvingSymlinksInPath().path {
                    try fm.moveItem(at: destination, to: destination.appendingPathExtension("moved"))
                    try fixture(destination, marker: "other")
                }
            }
            installer.stopApplication = { _ in fatalError("An intervening app must not be stopped") }
            expectFailure { try installer.install(from: source, to: destination) }
            require(marker(destination) == "other", "no-op check detects a changed target")
        }
        try scenario("repair-missing-executable") { source, destination, installer in
            try fm.removeItem(at: destination.appendingPathComponent("Contents/MacOS/x-island"))
            try installer.install(from: source, to: destination)
            require(marker(destination) == "new", "repairs an incomplete previous installation")
        }
        try scenario("invalid-source") { source, destination, installer in
            installer.validate = { _ in throw injected }
            installer.stopApplication = { _ in fatalError("Invalid payload must not stop the app") }
            expectFailure { try installer.install(from: source, to: destination) }
            require(marker(destination) == "old", "invalid payload preserves old app")
        }
        try scenario("invalid-copy") { source, destination, installer in
            installer.validate = { if $0.resolvingSymlinksInPath().path != source.resolvingSymlinksInPath().path { throw injected } }
            installer.stopApplication = { _ in fatalError("Invalid staged payload must not stop the app") }
            expectFailure { try installer.install(from: source, to: destination) }
            require(marker(destination) == "old", "invalid copy preserves old app")
        }
        try scenario("resource-check-failure") { source, destination, installer in
            var checked = false
            installer.checkResources = { candidate in
                require(candidate != source && candidate != destination,
                        "the resource check runs on the staged payload")
                require(marker(candidate) == "new", "the validated candidate contains the new app")
                checked = true
                throw injected
            }
            installer.stopApplication = { _ in fatalError("A failed resource check must not stop the app") }
            expectFailure { try installer.install(from: source, to: destination) }
            require(checked, "the resource check is part of installation")
            require(marker(destination) == "old", "a failed resource check preserves the running version")
        }
        try scenario("payload-fingerprint") { source, _, _ in
            let executable = try AppInstaller.bundleExecutable(source)
            try Data("abc".utf8).write(to: executable)
            let fingerprint = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
            try AppInstaller.verifyPayloadSHA256(executable, expected: fingerprint)
            expectFailure { try AppInstaller.verifyPayloadSHA256(executable, expected: nil) }
            expectFailure {
                try AppInstaller.verifyPayloadSHA256(executable, expected: String(repeating: "0", count: 64))
            }
        }
        try scenario("cannot-quit") { source, destination, installer in
            installer.stopApplication = { _ in throw injected }
            expectFailure { try installer.install(from: source, to: destination) }
            require(marker(destination) == "old", "quit failure preserves old app")
        }
        try scenario("cannot-swap") { source, destination, installer in
            installer.rename = { _, _, _ in throw injected }
            expectFailure { try installer.install(from: source, to: destination) }
            require(marker(destination) == "old", "commit failure preserves old app")
        }
        try scenario("rollback") { source, destination, installer in
            installer.validate = { if $0.resolvingSymlinksInPath().path == destination.resolvingSymlinksInPath().path { throw injected } }
            expectFailure { try installer.install(from: source, to: destination) }
            require(marker(destination) == "old", "post-install failure rolls back")
        }
        try scenario("fresh-rollback", existing: false) { source, destination, installer in
            installer.validate = { if $0.resolvingSymlinksInPath().path == destination.resolvingSymlinksInPath().path { throw injected } }
            expectFailure { try installer.install(from: source, to: destination) }
            require(!fm.fileExists(atPath: destination.path), "fresh install rolls back invalid app")
        }
        try scenario("fresh-target-changed-after-validation", existing: false) { source, destination, installer in
            installer.validate = { app in
                _ = try AppInstaller.bundleExecutable(app)
                if app.standardizedFileURL == destination.standardizedFileURL {
                    try fm.moveItem(at: destination, to: destination.appendingPathExtension("moved"))
                    try fixture(destination, marker: "other")
                }
            }
            expectFailure { try installer.install(from: source, to: destination) }
            require(marker(destination) == "other", "fresh installation detects but does not remove an intervening app")
        }
        try scenario("target-race", existing: false) { source, destination, installer in
            installer.rename = { from, to, flags in
                try fixture(destination, marker: "other")
                try AppInstaller.renameItem(from, to, flags)
            }
            expectFailure { try installer.install(from: source, to: destination) }
            require(marker(destination) == "other", "no-clobber commit preserves an intervening app")
        }
        try scenario("target-changed") { source, destination, installer in
            installer.stopApplication = { _ in
                try fm.moveItem(at: destination, to: destination.appendingPathExtension("moved"))
                try fixture(destination, marker: "other")
            }
            expectFailure { try installer.install(from: source, to: destination) }
            require(marker(destination) == "other", "identity check detects a concurrent update")
        }
        try scenario("unrelated-target") { source, destination, installer in
            try fixture(destination, marker: "other", id: "com.example.other")
            expectFailure { try installer.install(from: source, to: destination) }
            require(marker(destination) == "other", "unrelated bundle preserved")
        }
        try scenario("symlink-target", existing: false) { source, destination, installer in
            try fm.createSymbolicLink(at: destination, withDestinationURL: source)
            expectFailure { try installer.install(from: source, to: destination) }
            require(marker(source) == "new", "symlink target preserved")
        }
        try scenario("symlink-source") { source, destination, installer in
            let link = source.deletingLastPathComponent().appendingPathComponent("link.app")
            try fm.createSymbolicLink(at: link, withDestinationURL: source)
            expectFailure { try installer.install(from: link, to: destination) }
            require(marker(destination) == "old", "symlink source refused")
        }
        // Every normal success/failure above must remove its own staging directory.
        let leftovers = fm.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        require(!leftovers.contains { $0.lastPathComponent.hasPrefix(".codex-island-install-") }, "temporary files cleaned")

        try scenario("rollback-failed") { source, destination, installer in
            installer.validate = { if $0.resolvingSymlinksInPath().path == destination.resolvingSymlinksInPath().path { throw injected } }
            var renames = 0
            installer.rename = { from, to, flags in
                renames += 1
                if renames == 2 { throw injected }
                try AppInstaller.renameItem(from, to, flags)
            }
            expectFailure { try installer.install(from: source, to: destination) }
            let staging = try fm.contentsOfDirectory(at: destination.deletingLastPathComponent(), includingPropertiesForKeys: nil)
                .first { $0.lastPathComponent.hasPrefix(".codex-island-install-") }
            require(staging != nil && marker(staging!.appendingPathComponent(AppInstaller.appName)) == "old",
                    "failed recovery retains the old app")
        }
        func waitUntil(_ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(2)
            while !condition(), Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            require(condition(), "launch handoff completes within its deadline")
        }
        func handoffScenario(_ name: String, error: Error? = nil, omitCallback: Bool = false) {
            print("Checking \(name)")
            let handoff = InstallerLaunchHandoff(timeout: 0.05)
            var results: [InstallerLaunchHandoff.Outcome] = []
            var callback: ((Error?) -> Void)?
            var opens = 0
            var cleanups = 0
            handoff.start(open: { completion in
                opens += 1
                callback = completion
                if !omitCallback { completion(error) }
            }, onOpened: { cleanups += 1 }, completion: { results.append($0) })
            handoff.start(open: { _ in opens += 1 }, onOpened: { fatalError("Duplicate cleanup") },
                          completion: { _ in fatalError("Duplicate handoff") })
            waitUntil { !results.isEmpty }
            switch results[0] {
            case .opened: require(!omitCallback && error == nil, "successful launch result")
            case .failed: require(error != nil, "failed launch result")
            case .timedOut: require(omitCallback, "missing callback is bounded")
            }
            // A callback arriving after the deadline, or delivered twice by the
            // launcher, must not reopen alerts or repeat termination.
            callback?(nil)
            callback?(injected)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            require(results.count == 1 && opens == 1, "one launch and one completion only")
            require(cleanups == (!omitCallback && error == nil ? 1 : 0),
                    "disk image cleanup runs exactly once after a successful launch and never on failure or timeout")
            passed += 1
        }
        handoffScenario("launch-success")
        handoffScenario("launch-failure", error: injected)
        handoffScenario("launch-callback-missing", omitCallback: true)
        print("Checking launch-result-validation")
        let installedURL = root.appendingPathComponent("installed/x-island.app")
        let wrongURL = root.appendingPathComponent("old/x-island.app")
        require(InstalledApplication.openingError(destination: installedURL, applicationURL: installedURL,
                isTerminated: false, underlyingError: nil) == nil, "the installed running application is accepted")
        let equivalentURL = installedURL.deletingLastPathComponent().appendingPathComponent("unused/../x-island.app")
        require(InstalledApplication.openingError(destination: installedURL, applicationURL: equivalentURL,
                isTerminated: false, underlyingError: nil) == nil, "equivalent normalized paths are accepted")
        for (path, terminated) in [(wrongURL as URL?, false), (nil, false), (installedURL as URL?, true)] {
            let error = InstalledApplication.openingError(destination: installedURL, applicationURL: path,
                                                         isTerminated: terminated, underlyingError: nil)
            require(error != nil, "a wrong, missing, or terminated launch result is rejected")
            let handoff = InstallerLaunchHandoff()
            var finished = false
            handoff.start(open: { $0(error) }, onOpened: { fatalError("Invalid launch must not eject the image") },
                          completion: { _ in finished = true })
            waitUntil { finished }
        }
        require((InstalledApplication.openingError(destination: installedURL, applicationURL: installedURL,
                 isTerminated: false, underlyingError: injected) as? InstallationError)?.message == injected.message,
                "the original launch error is preserved")
        passed += 1
        let imageMount = URL(fileURLWithPath: "/Volumes/x-island 2")
        let installerURL = imageMount.appendingPathComponent("Install x-island.app")
        let destination = URL(fileURLWithPath: "/Applications/x-island.app")
        let uuid = UUID().uuidString
        let imageInfo: [String: Any] = ["BusProtocol": "Disk Image", "Ejectable": true,
                                      "MountPoint": imageMount.path, "VolumeUUID": uuid]
        func ejectTarget(_ info: [String: Any], source: URL? = nil, installed: URL? = nil) throws -> InstallerDiskImageEjector.Target? {
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            return InstallerDiskImageEjector.target(installerURL: source ?? installerURL,
                                                    destination: installed ?? destination, information: data)
        }
        print("Checking eject-source-image")
        require(try ejectTarget(imageInfo) == .init(mountPoint: imageMount, volumeUUID: uuid),
                "ejection identifies the source image even when its mount name has a suffix")
        passed += 1
        print("Checking eject-unrelated-volumes")
        require(try ejectTarget(imageInfo, source: URL(fileURLWithPath: "/Volumes/x-island/Install x-island.app")) == nil,
                "another similarly named image is never ejected")
        require(try ejectTarget(imageInfo, installed: imageMount.appendingPathComponent("x-island.app")) == nil,
                "the installed application's volume is never ejected")
        require(try ejectTarget(imageInfo, source: URL(fileURLWithPath: "/example/Downloads/Install x-island.app")) == nil,
                "a locally copied installer does not eject an unrelated mounted image")
        passed += 1
        print("Checking eject-physical-and-system-volumes")
        var physicalInfo = imageInfo
        physicalInfo["BusProtocol"] = "USB"
        require(try ejectTarget(physicalInfo) == nil, "physical disks are excluded")
        var systemInfo = imageInfo
        systemInfo["SystemImage"] = true
        require(try ejectTarget(systemInfo) == nil, "system images are excluded")
        var incompleteInfo = imageInfo
        incompleteInfo.removeValue(forKey: "VolumeUUID")
        require(try ejectTarget(incompleteInfo) == nil, "missing volume identity prevents ejection")
        passed += 1
        print("All \(passed) installer checks passed (idempotence, lifecycle, replacement, rollback, races, cleanup)")
    }
}
