import Foundation

public enum DiskyErrorKind: Sendable, Equatable {
    case notInstalled, unsupportedVersion(String), launchFailed(String),
         generic, usage, io, notFound, partialScan, lockHeld, decode(String), cancelled
}

/// What the app shows when disky (or the attempt to run it) fails. For a non-zero exit it is
/// built from the exit code (`disky schema`: 1 generic … 6 lock-held) and the RFC 9457 JSON
/// disky prints on stderr.
public struct DiskyError: Error, Sendable, Equatable {
    public let kind: DiskyErrorKind
    public let title: String
    public let detail: String
    public let exitCode: Int32?
    public let retryable: Bool

    public init(kind: DiskyErrorKind, title: String, detail: String = "",
                exitCode: Int32? = nil, retryable: Bool = false) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.exitCode = exitCode
        self.retryable = retryable
    }

    public static let cancelled = DiskyError(kind: .cancelled, title: "cancelled")

    static func decode(_ message: String) -> DiskyError {
        DiskyError(kind: .decode(message), title: "unexpected disky output", detail: message)
    }

    static func launchFailed(_ binary: URL, _ error: any Error) -> DiskyError {
        DiskyError(kind: .launchFailed(error.localizedDescription), title: "cannot run disky",
                   detail: "\(binary.path): \(error.localizedDescription)")
    }

    /// The error for a finished process with `exitCode != 0`.
    public static func fromExit(_ exitCode: Int32, stderr: String) -> DiskyError {
        let kind: DiskyErrorKind
        switch exitCode {
        case 2: kind = .usage
        case 3: kind = .io
        case 4: kind = .notFound
        case 5: kind = .partialScan
        case 6: kind = .lockHeld
        default: kind = .generic
        }
        let problem = Problem.lastIn(stderr)
        let tail = stderr.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        return DiskyError(
            kind: kind,
            title: problem?.title ?? "disky exited with code \(exitCode)",
            detail: problem?.detail ?? tail,
            exitCode: exitCode,
            retryable: problem?.retryable ?? (kind == .io || kind == .lockHeld)
        )
    }

    /// RFC 9457 problem document as disky prints it.
    private struct Problem: Decodable {
        let title: String?
        let detail: String?
        let retryable: Bool?

        /// The last stderr line that is a problem document (progress events precede it).
        static func lastIn(_ stderr: String) -> Problem? {
            for line in stderr.split(whereSeparator: \.isNewline).reversed() {
                guard line.first == "{",
                      let p = try? JSONDecoder().decode(Problem.self, from: Data(line.utf8)),
                      p.title != nil else { continue }
                return p
            }
            return nil
        }
    }
}
