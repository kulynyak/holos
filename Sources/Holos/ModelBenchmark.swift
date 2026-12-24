import CryptoKit
import Foundation

enum UpdateInterval: String, Codable, CaseIterable {
    case daily, weekly, monthly, manual
    var title: String {
        switch self {
        case .daily: return "Щодня"
        case .weekly: return "Щотижня"
        case .monthly: return "Кожні 30 днів"
        case .manual: return "Лише вручну"
        }
    }

    func due(last: Date?, now: Date = Date()) -> Bool {
        guard self != .manual else { return false }
        guard let last, last <= now else { return true }
        return now.timeIntervalSince(last) >= 86400 * (self == .daily ? 1 : self == .weekly ? 7 : 30)
    }
}

enum ModelPriority: String, Codable, CaseIterable {
    case balanced, accuracy, speed
    var title: String {
        switch self {
        case .balanced: return "Збалансований"
        case .accuracy: return "Точність"
        case .speed: return "Швидкість"
        }
    }

    func recommends(_ new: ModelScore, over old: ModelScore) -> Bool {
        guard old.words > 0, old.words == new.words, old.count == new.count,
            old.seconds > 0, new.seconds > 0, new.errors < new.words
        else { return false }
        let gain = 100 * Double(old.errors - new.errors) / Double(old.words)
        let ratio = new.seconds / old.seconds
        switch self {
        case .balanced: return (gain >= 1 && ratio <= 1.05) || (gain >= 0 && ratio <= 0.9)
        case .accuracy: return gain >= 1
        case .speed: return ratio <= 0.9 && gain >= -1
        }
    }
}

struct ModelScore: Codable {
    let errors: Int
    let words: Int
    let seconds: Double
    let count: Int
    var corpus = ""
    var rate: Double { 100 * Double(errors) / Double(words) }
    var summary: String { String(format: "%.1f %% помилок · %.2f с", rate, seconds) }

    static func tokens(_ text: String) -> [String] {
        text.lowercased().filter { !"'’ʼ".contains($0) }.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func distance(_ reference: [String], _ result: [String]) -> Int {
        var row = Array(0...result.count)
        for (i, word) in reference.enumerated() {
            var next = [i + 1]
            for (j, other) in result.enumerated() {
                next.append(min(row[j + 1] + 1, next[j] + 1, row[j] + (word == other ? 0 : 1)))
            }
            row = next
        }
        return row[result.count]
    }
}

struct ModelBenchmark: Codable {
    let engine: SpeechEngineKind
    let journal: URL?
    let language: String

    struct Sample: Decodable {
        let audio: String
        let text: String
        let language: String?
        let status: String?
    }

    static func samples(at root: URL, personal: Bool) throws -> [(URL, Sample)] {
        let data = try String(contentsOf: root.appendingPathComponent("reference.jsonl"), encoding: .utf8)
        var result = [(URL, Sample)]()
        for line in data.split(whereSeparator: \.isNewline) {
            let sample = try JSONDecoder().decode(Sample.self, from: Data(line.utf8))
            if personal && sample.status != "ok" { continue }
            let url = root.appendingPathComponent(sample.audio)
            let parent = personal ? root.appendingPathComponent("audio") : root
            guard url.pathExtension == "wav",
                url.resolvingSymlinksInPath().deletingLastPathComponent().path == parent.standardizedFileURL.path,
                !ModelScore.tokens(sample.text).isEmpty, sample.text.count <= 2000,
                let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size < 8_000_000
            else { continue }
            result.append((url, sample))
            if personal && result.count == 10 { break }
        }
        guard personal ? !result.isEmpty : result.count == 9 else { throw UpdateError("Бракує тестових записів.") }
        return result
    }

    func measure(path: String) throws -> ModelScore {
        let root = Bundle.main.resourceURL!.appendingPathComponent("Benchmarks")
        var cases = try Self.samples(at: root, personal: false)
        if let journal { cases += try Self.samples(at: journal, personal: true) }
        let model: SpeechEngine = engine == .parakeet ? ParakeetEngine() : Transcriber()
        defer { model.unload() }
        try model.load(path: path)
        model.warmUp()
        var corpus = SHA256()
        var errors = 0
        var words = 0
        var seconds = 0.0
        for (url, sample) in cases {
            guard let audio = SelfTest.samples(from: url.path), !audio.isEmpty else { throw UpdateError("Не вдалося прочитати аудіо.") }
            corpus.update(data: Data(sample.text.utf8))
            audio.withUnsafeBytes { corpus.update(bufferPointer: $0) }
            let reference = ModelScore.tokens(sample.text)
            var times = [Double]()
            for pass in 0..<3 {
                let start = ProcessInfo.processInfo.systemUptime
                let text = model.transcribe(audio, prompt: "", language: sample.language ?? language, options: .init())
                times.append(ProcessInfo.processInfo.systemUptime - start)
                if pass == 0 {
                    words += reference.count
                    errors += ModelScore.distance(reference, ModelScore.tokens(text))
                }
            }
            seconds += times.sorted()[1]
        }
        return ModelScore(
            errors: errors, words: words, seconds: seconds, count: cases.count, corpus: Data(corpus.finalize()).base64EncodedString())
    }

    // Isolate model loading from the live dictation process, including native loader crashes.
    func run(_ url: URL, executable: URL? = Bundle.main.executableURL) throws -> ModelScore {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--benchmark-model", url.path]
        process.qualityOfService = .utility
        let input = Pipe()
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: output, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: output) }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        process.standardInput = input
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        let request = try JSONEncoder().encode(self)
        try process.run()
        input.fileHandleForWriting.write(request)
        input.fileHandleForWriting.closeFile()
        let deadline = ProcessInfo.processInfo.systemUptime + 900
        while process.isRunning {
            if Task.isCancelled || ProcessInfo.processInfo.systemUptime > deadline {
                process.terminate()
                for _ in 0..<20 where process.isRunning { Thread.sleep(forTimeInterval: 0.05) }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
                throw UpdateError("Тест перервано.")
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        guard process.terminationStatus == 0,
            let score = try? JSONDecoder().decode(ModelScore.self, from: Data(contentsOf: output))
        else { throw UpdateError("Не вдалося протестувати модель. Перевірте сумісність і наявність розмічених записів.") }
        return score
    }
}
