import Darwin
import Foundation

public enum PruneError: Error, Sendable, Equatable {
    /// Not directly inside this root's folder of the snapshot store, or the store folder, the
    /// root's folder or the way to them is a symlink (nothing is deleted through a symlink).
    case outsideStore
    /// Not a regular file with a final snapshot name (`yyyy-MM-dd_HH-mm-ss[-N].db`).
    case notAFinalSnapshot
    /// The newest snapshot of the root is never deleted.
    case newest
    /// Nothing was deleted (the `.wal` goes first, so a failure leaves the snapshot whole).
    case failed(String)
}

/// Deletes old snapshot files the person chose in the Review sheet (R6). Only the app's own
/// final-name `.db` files of one root (and a `.db.wal` beside them), never the root's newest;
/// every rule is re-checked for each file right before it is deleted, and the deletion is
/// relative to the root's folder opened without following symlinks. The only removal code
/// that deletes; the caller (`SnapshotAccess`) keeps queries off the files meanwhile.
public struct SnapshotPruner: Sendable {
    private let store: SnapshotStore

    public init(store: SnapshotStore) { self.store = store }

    public func prune(_ files: [SnapshotFile], root: URL) -> [Result<SnapshotFile, PruneError>] {
        files.map { file in
            do {
                try delete(file, root: root)
                return .success(file)
            } catch let error as PruneError {
                return .failure(error)
            } catch SnapshotStoreError.notARealDirectory {
                return .failure(.outsideStore)
            } catch {
                return .failure(.failed(error.localizedDescription))
            }
        }
    }

    private func delete(_ file: SnapshotFile, root: URL) throws {
        let folder = store.directory(for: root)
        let url = file.url.standardizedFileURL
        guard url.deletingLastPathComponent().path.utf8.elementsEqual(folder.standardizedFileURL.path.utf8) else {
            throw PruneError.outsideStore
        }
        let name = url.lastPathComponent
        guard SnapshotStore.parse(fileName: name) != nil else { throw PruneError.notAFinalSnapshot }

        // The store folder and the root's folder, each opened without following a symlink.
        let baseFD = open(store.base.path, O_SEARCH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard baseFD >= 0 else { throw PruneError.outsideStore }
        defer { close(baseFD) }
        let dirFD = openat(baseFD, folder.lastPathComponent, O_SEARCH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else { throw PruneError.outsideStore }
        defer { close(dirFD) }

        var info = stat()
        guard fstatat(dirFD, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw PruneError.notAFinalSnapshot
        }
        guard let newest = try store.snapshots(root: root).first, newest.url.lastPathComponent != name else {
            throw PruneError.newest
        }

        // The `.wal` first: if it cannot go, the snapshot stays whole and the result says so.
        let wal = name + ".wal"
        if fstatat(dirFD, wal, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG else { throw PruneError.failed("\(wal) is not a file") }
            guard unlinkat(dirFD, wal, 0) == 0 else { throw PruneError.failed("\(wal): \(String(cString: strerror(errno)))") }
        } else if errno != ENOENT {
            throw PruneError.failed("\(wal): \(String(cString: strerror(errno)))")
        }
        guard unlinkat(dirFD, name, 0) == 0 else { throw PruneError.failed("\(name): \(String(cString: strerror(errno)))") }
    }
}
