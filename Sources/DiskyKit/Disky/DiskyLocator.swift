import Foundation

/// Finds a usable `disky` (R7). An app started from Finder has no `~/.cargo/bin` on its PATH,
/// so well-known places and the login shell are tried.
public enum DiskyLocator {
    static let minimumVersion = (major: 0, minor: 11)
    static let shellTimeout: TimeInterval = 5

    /// Order: the saved path, `~/.cargo/bin`, Homebrew (arm64, Intel), `$SHELL -lc 'command -v disky'`.
    /// A candidate counts when `--version` is `disky X.Y.Z` with X.Y ≥ 0.11 and
    /// `schema --format json` says `schema_version` 1.
    public static func locate(saved: String?, environment: [String: String],
                              runner: any DiskyProcessRunning) async -> Result<DiskyBinary, DiskyError> {
        let home = environment["HOME"] ?? NSHomeDirectory()
        let fixed = [saved, home + "/.cargo/bin/disky", "/opt/homebrew/bin/disky", "/usr/local/bin/disky"]
            .compactMap { $0 }.filter { !$0.isEmpty }
        var unsupported: String?
        var tried: Set<String> = []
        func consider(_ path: String) async -> DiskyBinary? {
            guard tried.insert(path).inserted else { return nil }
            switch await probe(URL(fileURLWithPath: path), runner: runner) {
            case .usable(let binary): return binary
            case .unsupported(let version): unsupported = unsupported ?? version
            case .unusable: break
            }
            return nil
        }
        for path in fixed {
            if let binary = await consider(path) { return .success(binary) }
        }
        if let path = await shellLookup(environment: environment, runner: runner),
           let binary = await consider(path) { return .success(binary) }
        if let unsupported {
            return .failure(DiskyError(kind: .unsupportedVersion(unsupported), title: "unsupported disky version",
                                       detail: "disky \(unsupported) found; 0.11 or newer is required"))
        }
        return .failure(DiskyError(kind: .notInstalled, title: "disky not found",
                                   detail: "Install it with `cargo install disky` or choose the binary in Settings."))
    }

    private enum Probe { case usable(DiskyBinary), unsupported(String), unusable }

    private static func probe(_ url: URL, runner: any DiskyProcessRunning) async -> Probe {
        guard let version = await run(runner, url, ["--version", "--format", "json"]), version.exitCode == 0,
              let text = parseVersion(String(decoding: version.stdout, as: UTF8.self)) else { return .unusable }
        let supported = (text.major, text.minor) >= (minimumVersion.major, minimumVersion.minor)
        guard supported, let schema = await run(runner, url, ["schema", "--format", "json"]), schema.exitCode == 0,
              schemaVersion(schema.stdout) == 1 else { return .unsupported(text.string) }
        return .usable(DiskyBinary(url: url, version: text.string))
    }

    /// "disky 0.11.0" → (0, 11, "0.11.0").
    static func parseVersion(_ output: String) -> (major: Int, minor: Int, string: String)? {
        let words = output.split(whereSeparator: \.isWhitespace)
        guard words.count >= 2, words[0] == "disky" else { return nil }
        let parts = words[1].split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, let major = Int(parts[0]), let minor = Int(parts[1]) else { return nil }
        return (major, minor, String(words[1]))
    }

    private static func schemaVersion(_ stdout: Data) -> Int? {
        (try? JSONSerialization.jsonObject(with: stdout) as? [String: Any])?["schema_version"] as? Int
    }

    /// `$SHELL -lc 'command -v disky'`: the person's PATH as their terminal sees it.
    private static func shellLookup(environment: [String: String],
                                    runner: any DiskyProcessRunning) async -> String? {
        let shell = URL(fileURLWithPath: environment["SHELL"] ?? "/bin/zsh")
        guard let result = await run(runner, shell, ["-lc", "command -v disky"]), result.exitCode == 0 else { return nil }
        // A login shell may print noise before the answer; the answer is the last absolute path.
        return String(decoding: result.stdout, as: UTF8.self).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.last { $0.hasPrefix("/") }
    }

    /// One bounded run: SIGINT after `shellTimeout`, SIGKILL a second later. nil if it cannot start.
    private static func run(_ runner: any DiskyProcessRunning, _ url: URL, _ args: [String]) async -> ProcessResult? {
        let signal = CancellationSignal(killAfter: 1)
        let timer = Task {
            try? await Task.sleep(for: .seconds(shellTimeout))
            signal.cancel()
        }
        defer { timer.cancel() }
        return try? await runner.run(url, args, stderrLine: nil, cancel: signal)
    }
}
