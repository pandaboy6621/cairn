import Foundation
import Testing
@testable import CairnCore

@Suite struct CLIInstallerTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("cairn-cli-\(UUID().uuidString)", isDirectory: true)
    var home: URL { root.appendingPathComponent("home", isDirectory: true) }
    var bin: URL { root.appendingPathComponent("usr-local-bin", isDirectory: true) }
    var paths: URL { root.appendingPathComponent("paths") }
    var app: URL { root.appendingPathComponent("Applications/Cairn.app/Contents/MacOS/cairn") }

    func setUp(systemBinOnPath: Bool = false) throws -> CLIInstaller {
        let fm = FileManager.default
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createDirectory(at: app.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: app, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app.path)
        try ((systemBinOnPath ? bin.path + "\n" : "") + "/usr/bin\n").write(to: paths, atomically: true, encoding: .utf8)
        return CLIInstaller(home: home, shell: "/bin/zsh", systemBin: bin, etcPaths: paths)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    @Test func usesLocalBinWhenTheShellAlreadyHasIt() throws {
        defer { cleanUp() }
        let i = try setUp(systemBinOnPath: true)
        try "export PATH=\"$HOME/.local/bin:$PATH\"\n".write(to: home.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        let done = try i.install(target: app)
        #expect(done.link == home.appendingPathComponent(".local/bin/cairn"))
        #expect(done.addedPathTo == nil)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: done.link.path) == app.path)
        #expect(i.state() == .installed(link: done.link, target: app.path, broken: false))
    }

    @Test func usesUsrLocalBinWhenWritableAndOnPath() throws {
        defer { cleanUp() }
        let i = try setUp(systemBinOnPath: true)
        #expect(try i.install(target: app).link == bin.appendingPathComponent("cairn"))
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".zprofile").path))
    }

    @Test func addsAPathLineOnceAndRemovesIt() throws {
        defer { cleanUp() }
        let i = try setUp()
        let zprofile = home.appendingPathComponent(".zprofile")
        try "eval \"$(/opt/homebrew/bin/brew shellenv)\"\n".write(to: zprofile, atomically: true, encoding: .utf8)
        let done = try i.install(target: app)
        #expect(done.addedPathTo == zprofile)
        _ = try i.install(target: app) // again: no second line
        let text = try String(contentsOf: zprofile, encoding: .utf8)
        #expect(text.components(separatedBy: CLIInstaller.marker).count == 2)
        #expect(text.hasPrefix("eval"))

        try i.remove()
        #expect(i.state() == .notInstalled)
        let after = try String(contentsOf: zprofile, encoding: .utf8)
        #expect(!after.contains(CLIInstaller.marker) && !after.contains(".local/bin"))
        #expect(after.contains("brew shellenv"))
    }

    @Test func leavesSomeoneElsesCairnAlone() throws {
        defer { cleanUp() }
        let i = try setUp(systemBinOnPath: true)
        try "other".write(to: bin.appendingPathComponent("cairn"), atomically: true, encoding: .utf8)
        #expect(throws: CLIInstaller.InstallError.self) { try i.install(target: app) }
        #expect(i.autoInstall(app: app.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent(), enabled: true) == nil)
        #expect(try String(contentsOf: bin.appendingPathComponent("cairn"), encoding: .utf8) == "other")
    }

    @Test func autoInstallRepairsALinkWhoseAppMoved() throws {
        defer { cleanUp() }
        let i = try setUp(systemBinOnPath: true)
        let gone = root.appendingPathComponent("Old/Cairn.app/Contents/MacOS/cairn")
        try FileManager.default.createSymbolicLink(atPath: bin.appendingPathComponent("cairn").path, withDestinationPath: gone.path)
        let appBundle = app.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        #expect(i.autoInstall(app: appBundle, enabled: false) == nil)
        #expect(i.autoInstall(app: appBundle, enabled: true)?.link == bin.appendingPathComponent("cairn"))
        #expect(i.state() == .installed(link: bin.appendingPathComponent("cairn"), target: app.path, broken: false))
        #expect(i.autoInstall(app: appBundle, enabled: true) == nil) // already fine
    }
}
