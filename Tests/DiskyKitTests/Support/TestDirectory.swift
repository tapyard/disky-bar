import Foundation

/// A scratch folder under the repository's git-ignored `tmp/` (not `$TMPDIR`), removed afterwards.
struct TestDirectory {
    let url: URL

    static var repositoryRoot: URL {
        // <root>/Tests/DiskyKitTests/Support/TestDirectory.swift
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    init() throws {
        url = Self.repositoryRoot.appending(path: "tmp/test-run/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: url) }

    /// Runs `body` with a fresh folder and removes the folder afterwards.
    static func with<T>(_ body: (URL) throws -> T) throws -> T {
        let dir = try TestDirectory()
        defer { dir.remove() }
        return try body(dir.url)
    }

    static func with<T>(_ body: (URL) async throws -> T) async throws -> T {
        let dir = try TestDirectory()
        defer { dir.remove() }
        return try await body(dir.url)
    }
}
