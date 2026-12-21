import Foundation

/// Журнал диктувань для аналізу помилок (Settings.keepJournal, за замовчуванням вимкнено): аудіо, яке чула
/// модель розпізнавання, і текст на кожному кроці — що вона розпізнала, що після замін, що вставлено.
/// Лише на цьому Mac, у вибраній теці (Settings.journalPath); щоб видалити все — видалити теку. Записане аудіо —
/// заодно й тест на справжньому голосі: будь-яку зміну (заміни, іншу модель, параметри) можна прогнати через нього.
final class Journal {
    /// Дозвіл фіксуємо на початку диктування. Повторне ввімкнення діє лише для нових записів.
    struct Session {
        private var directory: URL?
        private(set) var recordingDirectory: URL?
        private(set) var lastID: String?

        mutating func configure(enabled: Bool, path: String) {
            directory = enabled ? URL(fileURLWithPath: path, isDirectory: true) : nil
            recordingDirectory = nil
            lastID = nil
        }

        mutating func beginRecording() {
            recordingDirectory = directory
        }

        mutating func entryID(at date: Date, hasText: Bool) -> String? {
            guard recordingDirectory != nil else { return nil }
            let id = Journal.id(for: date)
            if hasText { lastID = id }
            return id
        }
    }

    /// Одне диктування — рядок у journal.jsonl
    struct Entry: Encodable {
        /// Час запису; він же назва аудіофайлу в audio/
        let id: String
        let date: Date
        let audioSeconds: Double
        let engine: String
        let model: String
        let language: String
        let recognizeSeconds: Double
        /// Що видала модель розпізнавання
        let recognized: String
        /// Після замін
        let replaced: String
        /// Що вставлено
        var inserted = ""
    }

    static var defaultDirectory: URL {
        Settings.supportDirectory.appendingPathComponent("Journal", isDirectory: true)
    }

    private static func file(in directory: URL) -> URL { directory.appendingPathComponent("journal.jsonl") }

    private let queue = DispatchQueue(label: "holos.journal", qos: .utility)

    static func id(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss-SSS"
        return formatter.string(from: date)
    }

    /// У фоні: вставка тексту на диск не чекає. Аудіо — у `audio/<id>.wav`, текст — рядком у journal.jsonl
    func save(_ entry: Entry, samples: [Float], in directory: URL) {
        queue.async {
            do {
                // Голос і тексти — лише для власника: інші користувачі цього Mac не прочитають їх навіть
                // у теці, відкритій для всіх. Теку, яку вибрав користувач, не чіпаємо — лише ту, що створюємо самі.
                let manager = FileManager.default
                let audio = directory.appendingPathComponent("audio", isDirectory: true)
                try manager.createDirectory(at: audio, withIntermediateDirectories: true, attributes: Self.ownerOnlyDirectory)
                // І тека аудіо з давніших версій, де файли ще 644
                try manager.setAttributes(Self.ownerOnlyDirectory, ofItemAtPath: audio.path)
                let wav = audio.appendingPathComponent(entry.id + ".wav")
                guard manager.createFile(atPath: wav.path, contents: Self.wav(samples), attributes: Self.ownerOnlyFile) else {
                    throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: wav.path])
                }
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = .sortedKeys
                var line = try encoder.encode(entry)
                line.append(0x0A)
                let file = Self.file(in: directory)
                if let handle = try? FileHandle(forWritingTo: file) {
                    try handle.seekToEnd()
                    try handle.write(contentsOf: line)
                    try handle.close()
                    try manager.setAttributes(Self.ownerOnlyFile, ofItemAtPath: file.path)
                } else if !manager.createFile(atPath: file.path, contents: line, attributes: Self.ownerOnlyFile) {
                    throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
                }
            } catch {
                Log.app.error("Журнал диктувань: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Виправлення тексту користувачем (вікно редагування): рядок {id, corrected} у corrections.jsonl
    func appendCorrection(id: String, text: String, in directory: URL) {
        queue.async {
            do {
                var line = try JSONEncoder().encode(["id": id, "corrected": text])
                line.append(0x0A)
                // Перша правка може надійти раніше за перше збереження аудіо.
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true,
                    attributes: Self.ownerOnlyDirectory)
                let file = directory.appendingPathComponent("corrections.jsonl")
                if let handle = try? FileHandle(forWritingTo: file) {
                    try handle.seekToEnd()
                    try handle.write(contentsOf: line)
                    try handle.close()
                } else if !FileManager.default.createFile(atPath: file.path, contents: line, attributes: Self.ownerOnlyFile) {
                    throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
                }
            } catch {
                Log.app.error("Виправлення в журнал: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Хмара, з якою синхронізується тека (iCloud, Dropbox…), — туди потрапить і журнал; nil — лише цей Mac.
    /// iCloud (зокрема синхронізовані «Документи» й «Робочий стіл») macOS позначає сама,
    /// решта хмар — теки в ~/Library/CloudStorage або старі теки на кшталт ~/Dropbox.
    static func cloudService(for directory: URL) -> String? {
        let manager = FileManager.default
        let url = directory.standardizedFileURL.resolvingSymlinksInPath()
        let home = manager.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        let path = url.path
        let cloudStorage = home + "/Library/CloudStorage/"
        if path.hasPrefix(cloudStorage) {
            // Теки там звуться «Постачальник-обліковий запис»: Dropbox-Personal, GoogleDrive-…
            let folder = path.dropFirst(cloudStorage.count).prefix { $0 != "/" }
            let provider = String(folder.prefix { $0 != "-" })
            return ["GoogleDrive": "Google Drive", "iCloudDrive": "iCloud"][provider] ?? (provider.isEmpty ? "хмарою" : provider)
        }
        for legacy in ["Dropbox", "Google Drive", "OneDrive", "Box", "pCloud Drive"] {
            let root = home + "/" + legacy
            if path == root || path.hasPrefix(root + "/") { return legacy }
        }
        // Теки журналу ще може не бути — для iCloud дивимося на найближчу наявну батьківську
        var existing = url
        while !manager.fileExists(atPath: existing.path), existing.pathComponents.count > 1 {
            existing.deleteLastPathComponent()
        }
        return manager.isUbiquitousItem(at: existing) ? "iCloud" : nil
    }

    /// rwx------ і rw-------: лише власник
    static let ownerOnlyDirectory: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
    static let ownerOnlyFile: [FileAttributeKey: Any] = [.posixPermissions: 0o600]

    /// Скільки диктувань записано в теці
    static func count(in directory: URL) -> Int {
        guard let data = try? Data(contentsOf: file(in: directory)) else { return 0 }
        return data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
    }

    /// 16-бітний PCM WAV, моно, з частотою запису — так, як чула модель розпізнавання
    static func wav(_ samples: [Float]) -> Data {
        let rate = UInt32(AudioRecorder.sampleRate)
        let size = UInt32(samples.count * 2)
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); append(36 + size)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16))
        append(UInt16(1)); append(UInt16(1)); append(rate); append(rate * 2); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(size)
        for sample in samples {
            append(Int16((max(-1, min(1, sample)) * Float(Int16.max)).rounded()))
        }
        return data
    }
}
