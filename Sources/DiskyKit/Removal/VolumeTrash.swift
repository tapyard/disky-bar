import Foundation

/// Where an item's own volume keeps the person's Trash (`~/.Trash` on the startup volume,
/// `<mount>/.Trashes/<uid>` on others). A fake in tests.
public protocol VolumeTrash: Sendable {
    func trashDirectory(for item: URL) throws -> URL
}

/// The system's answer, created when missing.
public struct SystemVolumeTrash: VolumeTrash {
    public init() {}

    public func trashDirectory(for item: URL) throws -> URL {
        try FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: item, create: true)
    }
}
