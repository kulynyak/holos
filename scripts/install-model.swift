// Викликається download-model.sh лише після перевірки всіх контрольних сум.
import Darwin
import Foundation

private struct Policy: Decodable {
    enum Retention: String, Decodable { case one, all, none }
    let modelRetention: Retention?
}

private let files = FileManager.default

private func install(_ target: URL, settings: URL) throws {
    let staged = target.appendingPathExtension("part")
    let policy: Policy.Retention
    do {
        let data = try Data(contentsOf: settings)
        policy = try JSONDecoder().decode(Policy.self, from: data).modelRetention ?? .one
    } catch CocoaError.fileReadNoSuchFile {
        policy = .one
    }

    guard files.fileExists(atPath: target.path) else {
        try files.moveItem(at: staged, to: target)
        return
    }
    let root = target.deletingLastPathComponent().appendingPathComponent(".previous", isDirectory: true)
    let archive = root.appendingPathComponent(target.lastPathComponent, isDirectory: true)
    for url in [target, staged, root, archive] {
        if (try? files.destinationOfSymbolicLink(atPath: url.path)) != nil {
            throw CocoaError(.fileWriteNoPermission)
        }
    }
    try files.createDirectory(at: archive, withIntermediateDirectories: true)
    let previous = try files.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil).filter {
        UUID(uuidString: $0.lastPathComponent) != nil
    }
    let backup = archive.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try files.createDirectory(at: backup, withIntermediateDirectories: false)
    let old = backup.appendingPathComponent(target.lastPathComponent)

    // Після атомарного обміну стара версія вже за резервним шляхом.
    // Перерване оновлення не лишає робочу модель під іменем .part.
    try files.moveItem(at: staged, to: old)
    guard renamex_np(old.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
        let code = POSIXErrorCode(rawValue: errno) ?? .EIO
        try files.moveItem(at: old, to: staged)
        _ = rmdir(backup.path)
        throw POSIXError(code)
    }

    guard policy != .all else { return }
    // Видаляємо лише власні копії цієї моделі. Сторонні файли в архіві не чіпаємо.
    for folder in previous + (policy == .none ? [backup] : []) {
        guard (try? files.destinationOfSymbolicLink(atPath: folder.path)) == nil,
            let contents = try? files.contentsOfDirectory(atPath: folder.path),
            contents == [target.lastPathComponent]
        else { continue }
        do {
            try files.removeItem(at: folder.appendingPathComponent(target.lastPathComponent))
            _ = rmdir(folder.path)
        } catch {
            print("Модель оновлено, але не вдалося прибрати копію у \(folder.path).")
        }
    }
}

guard CommandLine.arguments.count == 3 else { exit(2) }
do {
    try install(URL(fileURLWithPath: CommandLine.arguments[1]), settings: URL(fileURLWithPath: CommandLine.arguments[2]))
} catch {
    FileHandle.standardError.write(Data("Не вдалося завершити оновлення моделі: \(error.localizedDescription)\n".utf8))
    exit(1)
}
