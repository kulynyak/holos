import XCTest

@testable import Holos

final class ModelUpdatesTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testScheduleAndPriorities() {
        let now = Date()
        XCTAssertFalse(UpdateInterval.manual.due(last: nil))
        XCTAssertTrue(UpdateInterval.daily.due(last: nil))
        for (interval, days) in [(UpdateInterval.daily, 1), (.weekly, 7), (.monthly, 30)] {
            let last = now.addingTimeInterval(-Double(days * 86400))
            XCTAssertTrue(interval.due(last: last, now: now))
            XCTAssertFalse(interval.due(last: last.addingTimeInterval(1), now: now))
        }
        let old = ModelScore(errors: 5, words: 100, seconds: 1, count: 9)
        let precise = ModelScore(errors: 3, words: 100, seconds: 1.2, count: 9)
        let fast = ModelScore(errors: 6, words: 100, seconds: 0.8, count: 9)
        XCTAssertTrue(ModelPriority.speed.recommends(fast, over: old))
        XCTAssertTrue(ModelPriority.accuracy.recommends(precise, over: old))
        for value in [old, fast, precise] { XCTAssertFalse(ModelPriority.balanced.recommends(value, over: old)) }
        XCTAssertTrue(ModelPriority.balanced.recommends(ModelScore(errors: 3, words: 100, seconds: 1, count: 9), over: old))
        XCTAssertTrue(ModelPriority.balanced.recommends(ModelScore(errors: 5, words: 100, seconds: 0.8, count: 9), over: old))
    }

    func testWordsAndSamples() throws {
        let tokens = ModelScore.tokens("П’ять, слів у GitHub!")
        XCTAssertEqual(ModelScore.distance(tokens, ModelScore.tokens("п'ять фраз на github")), 2)
        XCTAssertEqual(ModelScore.distance(tokens, []), 4)
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Benchmarks")
        XCTAssertEqual(try ModelBenchmark.samples(at: directory, personal: false).count, 9)
        let ref = root.appendingPathComponent("reference.jsonl")
        try Data(#"{"status":"ok","audio":"../private.wav","text":"Test"}"#.utf8).write(to: ref)
        XCTAssertThrowsError(try ModelBenchmark.samples(at: root, personal: true))
    }

    func testArchiveAndRecovery() throws {
        for directory in [false, true] {
            let target = root.appendingPathComponent(directory ? "model" : "model.bin")
            let pending = root.appendingPathComponent("pending")
            let archive = ModelArchive(target: target)
            func content(_ url: URL) -> URL { directory ? url.appendingPathComponent("weights") : url }
            func write(_ text: String, to url: URL) throws {
                if directory { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
                try Data(text.utf8).write(to: content(url))
            }
            try write("initial", to: target)
            try write("new", to: pending)
            XCTAssertThrowsError(try archive.apply(pending, restoring: false, retention: .none) { throw UpdateError("test") })
            XCTAssertEqual(try Data(contentsOf: content(target)), Data("initial".utf8))
            XCTAssertTrue(archive.backups().isEmpty)
            XCTAssertTrue(try archive.apply(pending, restoring: false, retention: .one) {})
            let first = try XCTUnwrap(archive.backups().first)
            XCTAssertEqual(try Data(contentsOf: content(first)), Data("initial".utf8))
            try write("third", to: pending)
            XCTAssertTrue(try archive.apply(pending, restoring: false, retention: .all) {})
            XCTAssertEqual(archive.backups().count, 2)
            XCTAssertTrue(try archive.apply(first, restoring: true, retention: .one) {})
            XCTAssertEqual(archive.backups().count, 1)
            XCTAssertEqual(try Data(contentsOf: content(target)), Data("initial".utf8))
            XCTAssertTrue(try archive.apply(first, restoring: true, retention: .none) {})
            XCTAssertTrue(archive.backups().isEmpty)
            XCTAssertEqual(try Data(contentsOf: content(target)), Data("third".utf8))
        }
    }

    func testRecoveryFailurePreservesBackup() throws {
        let target = root.appendingPathComponent("model")
        let pending = root.appendingPathComponent("staged")
        let archive = ModelArchive(target: target)
        try Data("original".utf8).write(to: target)
        try Data("other".utf8).write(to: pending)
        XCTAssertThrowsError(
            try archive.apply(pending, restoring: false, retention: .none) {
                try FileManager.default.moveItem(at: target, to: pending)
                throw UpdateError("load failed")
            }
        ) { XCTAssertTrue($0 is ModelArchive.RecoveryFailure) }
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(archive.backups().first)), Data("original".utf8))
    }

    func testManifestAndStaleCandidate() throws {
        let name = "ggml-large-v3-q5_0.bin"
        let target = root.appendingPathComponent(name)
        XCTAssertNil(ModelSource(target.path, engine: .whisper))
        let model = try XCTUnwrap(ModelSource(target.path, engine: .whisper, directory: root))
        let sha = String(repeating: "a", count: 40)
        let file = ModelSource.Manifest.File(rfilename: name, size: 3, blobId: "f2ba8f84ab5c1bce84a7b441cb1959cfc7093b7f", lfs: nil)
        XCTAssertThrowsError(try model.assets(.init(sha: "../bad", siblings: [file])))
        XCTAssertThrowsError(try model.assets(.init(sha: sha, siblings: [])))
        XCTAssertThrowsError(try model.assets(.init(sha: sha, siblings: [file, file])))
        let assets = try model.assets(.init(sha: sha, siblings: [file]))
        try Data("old".utf8).write(to: target)
        let score = ModelScore(errors: 1, words: 10, seconds: 1, count: 1)
        let trial = UpdateTrial(
            source: model, assets: assets, original: try assets.map { try $0.hash(in: target) },
            directory: root.appendingPathComponent("stage"), old: score, new: score)
        try FileManager.default.createDirectory(at: trial.directory, withIntermediateDirectories: false)
        try Data("abc".utf8).write(to: trial.candidate)
        try trial.verify()
        try Data("bad".utf8).write(to: trial.candidate)
        XCTAssertThrowsError(try trial.verify())
        try Data("abc".utf8).write(to: trial.candidate)
        try Data("changed".utf8).write(to: target)
        XCTAssertThrowsError(try trial.verify())
    }

    func testLiveTrialOnTemporaryCopy() async throws {
        guard ProcessInfo.processInfo.environment["HOLOS_LIVE_MODELS"] == "1" else {
            throw XCTSkip("Requires local Parakeet and built app")
        }
        let name = "parakeet-ultra-coreml"
        let installed = Settings.modelsDirectory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: installed.path) else { throw XCTSkip("Parakeet not installed") }
        let copy = root.appendingPathComponent(name)
        try FileManager.default.copyItem(at: installed, to: copy)
        let vocab = copy.appendingPathComponent("parakeet_vocab.json")
        let original = try Data(contentsOf: vocab)
        try (original + Data(" ".utf8)).write(to: vocab, options: .atomic)
        let source = try XCTUnwrap(ModelSource(copy.path, engine: .parakeet, directory: root))
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("build/Holos.app/Contents/MacOS/Holos")
        let request = ModelBenchmark(engine: .parakeet, journal: nil, language: "uk-en")
        let cancelled = Task.detached { try request.run(copy, executable: app) }
        try await Task.sleep(for: .milliseconds(300))
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("Benchmark ignored cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError || error.localizedDescription == "Тест перервано.")
        }
        let result = try await UpdateTrial.check(source, benchmark: request, skip: nil, executable: app) { _ in }
        let trial = try XCTUnwrap(result)
        defer { try? FileManager.default.removeItem(at: trial.directory) }
        try trial.verify()
        XCTAssertEqual(trial.old.words, 131)
        XCTAssertEqual(trial.new.count, 9)
        print("Parakeet trial:", trial.old.summary, trial.new.summary)
        let archive = ModelArchive(target: copy)
        XCTAssertTrue(
            try archive.apply(trial.candidate, restoring: false, retention: .one) {
                XCTAssertEqual(try Data(contentsOf: vocab), original)
            })
        let backup = try XCTUnwrap(archive.backups().first)
        XCTAssertTrue(try archive.apply(backup, restoring: true, retention: .one) {})
        XCTAssertEqual(try Data(contentsOf: vocab), original + Data(" ".utf8))
    }

    func testPublicRepositories() async throws {
        guard ProcessInfo.processInfo.environment["HOLOS_LIVE_MODELS"] == "1" else { throw XCTSkip("Requires Hugging Face") }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        for name in ["parakeet-ultra-coreml", "parakeet-tdt-0.6b-v3-coreml", "ggml-large-v3-q5_0.bin", "ggml-large-v3-turbo-q8_0.bin"] {
            let path = Settings.modelsDirectory.appendingPathComponent(name)
            let model = try XCTUnwrap(ModelSource(path.path, engine: name.hasPrefix("ggml") ? .whisper : .parakeet))
            let assets = try await model.latest(using: session)
            XCTAssertEqual(assets.count, model.paths.count)
            if name == "parakeet-ultra-coreml" {
                try await model.download(assets.filter { $0.size < 200000 }, to: root, using: session)
                if FileManager.default.fileExists(atPath: path.path) {
                    print("Different assets:", try assets.filter { try $0.hash(in: path) != $0.digest }.count)
                }
            }
        }
    }
}
