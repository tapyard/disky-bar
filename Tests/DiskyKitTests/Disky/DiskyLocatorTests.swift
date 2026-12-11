import Foundation
import Testing
@testable import DiskyKit

@Suite struct DiskyLocatorTests {
    let environment = ["HOME": "/Users/me", "SHELL": "/bin/zsh"]

    /// A fake machine: `installed` maps a binary path to the version it prints.
    func runner(_ installed: [String: String], schemaVersion: Int = 1, shellAnswer: String? = nil) -> FakeRunner {
        FakeRunner { binary, args, _ in
            if binary.path == "/bin/zsh" {
                guard let shellAnswer else { return ProcessResult(stdout: Data(), stderr: "", exitCode: 1) }
                return ProcessResult(stdout: Data(shellAnswer.utf8), stderr: "", exitCode: 0)
            }
            guard let version = installed[binary.path] else {
                throw DiskyError(kind: .launchFailed("no such file"), title: "cannot run disky")
            }
            if args == ["--version", "--format", "json"] { return ProcessResult(stdout: Data("disky \(version)\n".utf8), stderr: "", exitCode: 0) }
            return ProcessResult(stdout: Data(#"{"schema_version":\#(schemaVersion),"commands":[]}"#.utf8), stderr: "", exitCode: 0)
        }
    }

    @Test func theSavedPathWinsWhenItRuns() async {
        let r = runner(["/opt/mine/disky": "0.12.1", "/Users/me/.cargo/bin/disky": "0.11.0"])
        let result = await DiskyLocator.locate(saved: "/opt/mine/disky", environment: environment, runner: r)
        #expect(result == .success(DiskyBinary(url: URL(fileURLWithPath: "/opt/mine/disky"), version: "0.12.1")))
        #expect(r.calls.map(\.binary) == ["/opt/mine/disky", "/opt/mine/disky"])  // --version, schema
    }

    @Test func aBrokenSavedPathFallsBackInOrder() async {
        let r = runner(["/usr/local/bin/disky": "0.11.0", "/opt/homebrew/bin/disky": "0.11.0"])
        let result = await DiskyLocator.locate(saved: "/gone/disky", environment: environment, runner: r)
        #expect(result.map(\.url.path) == .success("/opt/homebrew/bin/disky"))
        #expect(r.calls.filter { $0.args == ["--version", "--format", "json"] }.map(\.binary)
                == ["/gone/disky", "/Users/me/.cargo/bin/disky", "/opt/homebrew/bin/disky"])
    }

    @Test func theLoginShellIsTheLastResort() async {
        let r = runner(["/somewhere/bin/disky": "0.11.2"], shellAnswer: "Welcome\n/somewhere/bin/disky\n")
        let result = await DiskyLocator.locate(saved: nil, environment: environment, runner: r)
        #expect(result.map(\.url.path) == .success("/somewhere/bin/disky"))
        #expect(r.calls.contains(.init(binary: "/bin/zsh", args: ["-lc", "command -v disky"])))
    }

    @Test func nothingFoundIsNotInstalled() async {
        let result = await DiskyLocator.locate(saved: nil, environment: environment, runner: runner([:]))
        guard case .failure(let error) = result else { Issue.record("expected failure"); return }
        #expect(error.kind == .notInstalled)
    }

    @Test func anOldVersionIsUnsupported() async {
        let r = runner(["/Users/me/.cargo/bin/disky": "0.10.9"])
        let result = await DiskyLocator.locate(saved: nil, environment: environment, runner: r)
        guard case .failure(let error) = result else { Issue.record("expected failure"); return }
        #expect(error.kind == .unsupportedVersion("0.10.9"))
    }

    @Test func aNewerSchemaIsUnsupported() async {
        let r = runner(["/Users/me/.cargo/bin/disky": "0.11.0"], schemaVersion: 2)
        let result = await DiskyLocator.locate(saved: nil, environment: environment, runner: r)
        guard case .failure(let error) = result else { Issue.record("expected failure"); return }
        #expect(error.kind == .unsupportedVersion("0.11.0"))
    }

    @Test func aLaterUsableCandidateBeatsAnEarlierUnsupportedOne() async {
        let r = runner(["/Users/me/.cargo/bin/disky": "0.9.0", "/opt/homebrew/bin/disky": "0.11.0"])
        let result = await DiskyLocator.locate(saved: nil, environment: environment, runner: r)
        #expect(result.map(\.url.path) == .success("/opt/homebrew/bin/disky"))
    }

    @Test(arguments: [("disky 0.11.0", true), ("disky 0.11.0-rc1", true), ("disky 1.0.0", true), ("disky 0.10.9", true),
                      ("disky 0.9", true), ("disky", false), ("other 0.11.0", false), ("disky x.y", false), ("", false)])
    func versionParsing(text: String, parses: Bool) {
        #expect((DiskyLocator.parseVersion(text) != nil) == parses)
    }
}
