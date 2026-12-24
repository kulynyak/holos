import Darwin
import Foundation

struct ModelArchive {
    struct RecoveryFailure: LocalizedError {
        var errorDescription: String? { "Не вдалося відновити модель. Перевірте резервні копії в теці .previous." }
    }
    let target: URL
    private let files = FileManager.default
    private var root: URL {
        target.deletingLastPathComponent().appendingPathComponent(".previous").appendingPathComponent(target.lastPathComponent)
    }

    func backups() -> [URL] {
        guard root.resolvingSymlinksInPath().path == root.path,
            let names = try? files.contentsOfDirectory(atPath: root.path)
        else { return [] }
        let folders = names.map { root.appendingPathComponent($0, isDirectory: true) }
        return folders.filter {
            UUID(uuidString: $0.lastPathComponent) != nil && $0.resolvingSymlinksInPath().path == $0.path
                && (try? files.contentsOfDirectory(atPath: $0.path)) == [target.lastPathComponent]
        }.sorted { date($0) > date($1) }.map { $0.appendingPathComponent(target.lastPathComponent) }
    }

    private func date(_ folder: URL) -> Date {
        (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    private func exchange(_ other: URL) throws {
        guard renamex_np(other.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    // Called only on the serial recognition queue. Do not discard any backup until load succeeds.
    func apply(_ incoming: URL, restoring: Bool, retention: ModelRetention, load: () throws -> Void) throws -> Bool {
        let old = backups()
        guard [incoming, target, root].allSatisfy({ $0.resolvingSymlinksInPath().path == $0.path }),
            !restoring || old.contains(where: { $0.path == incoming.path })
        else { throw UpdateError("Розташування моделі змінилося.") }
        let slot: URL
        if restoring {
            slot = incoming
        } else {
            let folder = root.appendingPathComponent(UUID().uuidString)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            slot = folder.appendingPathComponent(target.lastPathComponent)
            do { try files.moveItem(at: incoming, to: slot) } catch {
                _ = rmdir(folder.path)
                throw error
            }
        }
        do { try exchange(slot) } catch {
            if !restoring {
                try files.moveItem(at: slot, to: incoming)
                _ = rmdir(slot.deletingLastPathComponent().path)
            }
            throw error
        }
        do { try load() } catch {
            do { try exchange(slot) } catch { throw RecoveryFailure() }
            if !restoring {
                try? files.moveItem(at: slot, to: incoming)
                _ = rmdir(slot.deletingLastPathComponent().path)
            }
            throw error
        }
        var clean = true
        if retention != .all {
            for backup in backups() where retention == .none || backup.path != slot.path {
                do {
                    try files.removeItem(at: backup)
                    _ = rmdir(backup.deletingLastPathComponent().path)
                } catch { clean = false }
            }
        }
        return clean
    }
}
