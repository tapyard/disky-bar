import Darwin
import Foundation

public enum RemovalOutcome: Sendable, Equatable {
    case trashed(original: String, trashURL: URL)
    /// Something else than the checked folder was moved: it is in the Trash (recoverable), the
    /// person should look there.
    case changedDuringMove(original: String, trashURL: URL)
    case rejected(String, RemovalRejection)
    /// Not moved; the reason in plain words. Nothing else was tried.
    case failed(String, String)
}

/// Moves checked cleanup folders into the Trash of their own volume (R5b), one by one. Each item
/// is re-checked (R5a) first; the move is one `renameatx_np` relative to a parent directory pinned
/// by descriptors walked from the scan root without following symlinks. There is no fallback:
/// any error fails the item and leaves it where it is. This file never deletes anything.
public actor Remover {
    private let check: RemovalCheck
    private let trash: any VolumeTrash
    private let clock: @Sendable () -> Date
    private let beforeMove: (@Sendable (RemovalCandidate) -> Void)?

    public init(check: RemovalCheck, trash: any VolumeTrash, clock: @escaping @Sendable () -> Date) {
        self.init(check: check, trash: trash, clock: clock, beforeMove: nil)
    }

    /// `beforeMove` runs between the item's `fstatat` and its rename: tests use it to race the move.
    init(check: RemovalCheck, trash: any VolumeTrash, clock: @escaping @Sendable () -> Date,
         beforeMove: (@Sendable (RemovalCandidate) -> Void)?) {
        self.check = check
        self.trash = trash
        self.clock = clock
        self.beforeMove = beforeMove
    }

    public func remove(_ items: [RemovalCandidate]) async -> [RemovalOutcome] {
        items.map(move)
    }

    private func move(_ c: RemovalCandidate) -> RemovalOutcome {
        if let rejection = check.verify(c, now: clock()) { return .rejected(c.path, rejection) }
        func failed(_ what: String, _ code: Int32? = nil) -> RemovalOutcome {
            .failed(c.path, code.map { "\(what): \(String(cString: strerror($0)))" } ?? what)
        }

        // 1. The Trash folder of the item's volume, pinned.
        let trashURL: URL
        do { trashURL = try trash.trashDirectory(for: URL(fileURLWithPath: c.path)) } catch {
            return failed("no Trash folder for this volume: \(error.localizedDescription)")
        }
        let trashFD = open(trashURL.path, O_SEARCH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard trashFD >= 0 else { return failed("cannot open the Trash folder", errno) }
        defer { close(trashFD) }
        var trashInfo = stat()
        guard fstat(trashFD, &trashInfo) == 0 else { return failed("cannot read the Trash folder", errno) }

        // 2. From the scan root to the item's parent, one component at a time, no symlinks.
        let rootPrefix = RemovalCheck.childPrefix(c.scanRoot.path)
        guard RemovalCheck.isStrictlyInside(c.path, c.scanRoot.path) else { return .rejected(c.path, .notInsideRoot) }
        let relative = String(decoding: c.path.utf8.dropFirst(rootPrefix.utf8.count), as: UTF8.self)
        var components = RemovalCheck.components(relative)
        let name = components.removeLast()
        var parentFD = open(c.scanRoot.path, O_SEARCH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parentFD >= 0 else { return failed("cannot open the scanned folder", errno) }
        for component in components {
            let next = openat(parentFD, component, O_SEARCH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let code = errno
            close(parentFD)
            guard next >= 0 else { return failed("a folder on the way changed (\(component))", code) }
            parentFD = next
        }
        defer { close(parentFD) }

        // 3. The item itself: a directory on the Trash's device.
        var before = stat()
        guard fstatat(parentFD, name, &before, AT_SYMLINK_NOFOLLOW) == 0 else { return failed("cannot read the folder", errno) }
        guard before.st_mode & S_IFMT == S_IFDIR else { return failed("it is no longer a folder") }
        guard before.st_dev == trashInfo.st_dev else { return failed("the Trash folder is on another volume") }

        beforeMove?(c)

        // 4. One atomic rename on one volume; never over an existing name.
        let stamp = Self.stamp(clock())
        for n in 1...1000 {
            let trashName = name + " " + stamp + (n > 1 ? " \(n)" : "")
            guard renameatx_np(parentFD, name, trashFD, trashName, UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST { continue }
                return failed("could not move to the Trash", errno)
            }
            // 5. What arrived is what was checked.
            let moved = trashURL.appending(path: trashName, directoryHint: .notDirectory)
            var after = stat()
            guard fstatat(trashFD, trashName, &after, AT_SYMLINK_NOFOLLOW) == 0,
                  after.st_dev == before.st_dev, after.st_ino == before.st_ino
            else { return .changedDuringMove(original: c.path, trashURL: moved) }
            return .trashed(original: c.path, trashURL: moved)
        }
        return failed("could not move to the Trash", EEXIST)
    }

    /// `2026-12-11 20.04.02`, local time: the trash name says when the item was moved.
    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter.string(from: date)
    }
}
