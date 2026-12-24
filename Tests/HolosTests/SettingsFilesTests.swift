import XCTest

@testable import Holos

final class SettingsFilesTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let suite = "HolosTests." + UUID().uuidString

    override func tearDownWithError() throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    func testModelRetentionDefaultsAndLegacyLocalFile() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let settings = Settings(defaults: defaults)
        XCTAssertEqual(settings.modelRetention, .one)
        let files = SettingsFiles(settings: settings, directory: directory)
        let path = directory.appendingPathComponent("local.json")
        files.sync()
        for choice in ModelRetention.allCases {
            settings.modelRetention = choice
            files.sync()
            XCTAssertNil(files.problem)
            let data = try Data(contentsOf: path)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(json["modelRetention"] as? String, choice.rawValue)
            XCTAssertEqual(Settings(defaults: defaults).modelRetention, choice)
        }
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any])
        legacy.removeValue(forKey: "modelRetention")
        try JSONSerialization.data(withJSONObject: legacy).write(to: path)
        files.sync()
        XCTAssertNil(files.problem)
        XCTAssertEqual(settings.modelRetention, .one)
        legacy["modelRetention"] = "invalid"
        try JSONSerialization.data(withJSONObject: legacy).write(to: path)
        files.sync()
        XCTAssertNotNil(files.problem)
        XCTAssertEqual(settings.modelRetention, .one)
    }

    func testUpdatePreferencesAndLegacyDefaults() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let settings = Settings(defaults: defaults)
        let files = SettingsFiles(settings: settings, directory: directory)
        files.sync()
        let url = directory.appendingPathComponent("local.json")
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        settings.modelCheckInterval = .manual
        settings.modelPriority = .speed
        settings.modelUseJournal = true
        files.sync()
        let restored = Settings(defaults: defaults)
        XCTAssertEqual(restored.modelCheckInterval, .manual)
        XCTAssertEqual(restored.modelPriority, .speed)
        XCTAssertTrue(restored.modelUseJournal)
        for field in ["modelCheckInterval", "modelPriority", "modelUseJournal"] {
            legacy.removeValue(forKey: field)
        }
        try JSONSerialization.data(withJSONObject: legacy).write(to: url)
        files.sync()
        XCTAssertNil(files.problem)
        XCTAssertEqual(settings.modelCheckInterval, .daily)
        XCTAssertEqual(settings.modelPriority, .balanced)
        XCTAssertFalse(settings.modelUseJournal)
    }

    func testMigrationReloadAndInvalidInput() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set("uk-en", forKey: "language")
        defaults.set("device", forKey: "microphoneName")
        let settings = Settings(defaults: defaults)
        settings.addRule(from: "тест", to: "Test")
        let files = SettingsFiles(settings: settings, directory: directory)
        files.sync()
        XCTAssertNil(files.problem)
        let config = directory.appendingPathComponent("config.json")
        let contents = try String(contentsOf: config, encoding: .utf8)
        XCTAssertTrue(contents.contains("uk-en"))
        XCTAssertFalse(contents.contains("device"))
        XCTAssertFalse(contents.contains("тест"))
        XCTAssertTrue(try String(contentsOf: directory.appendingPathComponent("local.json"), encoding: .utf8).contains("device"))
        for broken in ["{", "{}", contents.replacingOccurrences(of: "uk-en", with: "invalid")] {
            try Data(broken.utf8).write(to: config, options: .atomic)
            files.sync()
            XCTAssertNotNil(files.problem)
            XCTAssertEqual(settings.language, "uk-en")
            XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), broken)
        }
        try Data(contents.replacingOccurrences(of: "uk-en", with: "en").utf8).write(to: config, options: .atomic)
        files.sync()
        XCTAssertNil(files.problem)
        XCTAssertEqual(settings.language, "en")
        XCTAssertEqual(defaults.string(forKey: "language"), "en")
    }

    func testLinkedDictionarySurvivesRepeatedSavesAndReload() throws {
        let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let files = SettingsFiles(settings: settings, directory: directory)
        let target = directory.appendingPathComponent("shared.json")
        let link = directory.appendingPathComponent("replacements.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "shared.json")
        let rules = Data(#"[{"from":"тест","to":"Test"}]"#.utf8)
        try rules.write(to: target)
        files.sync()
        XCTAssertEqual(settings.replacements.apply(to: "тест"), "Test")
        settings.addRule(from: "голос", to: "Holos")
        files.sync()
        XCTAssertTrue(try String(contentsOf: target, encoding: .utf8).contains("Holos"))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "shared.json")
        try Data("[{}]".utf8).write(to: target, options: .atomic)
        files.sync()
        XCTAssertNotNil(files.problem)
        XCTAssertEqual(settings.replacementRules.count, 2)
        try rules.write(to: target, options: .atomic)
        files.sync()
        XCTAssertNil(files.problem)
        XCTAssertEqual(settings.replacementRules.count, 1)
    }

    func testAutomaticReloadAndSave() throws {
        let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let files = SettingsFiles(settings: settings, directory: directory)
        files.start {}
        let path = directory.appendingPathComponent("replacements.json")
        try Data(#"[{"from":"тест","to":"Test"}]"#.utf8).write(to: path, options: .atomic)
        let deadline = Date().addingTimeInterval(4)
        while settings.replacementRules.isEmpty && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(settings.replacementRules.first?.to, "Test")
        settings.addRule(from: "другий", to: "Two")
        while try !String(contentsOf: path, encoding: .utf8).contains("Two") && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(try String(contentsOf: path, encoding: .utf8).contains("Two"))
        XCTAssertNil(files.problem)
    }

    func testConcurrentChangesDoNotOverwriteDisk() throws {
        let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let files = SettingsFiles(settings: settings, directory: directory)
        files.sync()
        let path = directory.appendingPathComponent("replacements.json")
        let external = Data(#"[{"from":"тест","to":"Test"}]"#.utf8)
        try external.write(to: path, options: .atomic)
        settings.addRule(from: "тест", to: "Local")
        files.sync()
        XCTAssertNotNil(files.problem)
        XCTAssertEqual(try Data(contentsOf: path), external)
        XCTAssertEqual(settings.replacementRules.first?.to, "Local")
        settings.addRule(from: "тест", to: "Test")
        files.sync()
        XCTAssertNil(files.problem)
    }

    func testInvalidLocalSettingsAndUnknownKeysArePreserved() throws {
        let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let files = SettingsFiles(settings: settings, directory: directory)
        files.sync()
        let local = directory.appendingPathComponent("local.json")
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: local)) as? [String: Any])
        for (key, value) in ["microphoneGains": ["id": 25], "journalPath": "relative", "unknown": true] as [String: Any] {
            var invalid = original
            invalid["microphoneName"] = "changed"
            invalid[key] = value
            let data = try JSONSerialization.data(withJSONObject: invalid)
            try data.write(to: local, options: .atomic)
            files.sync()
            XCTAssertNotNil(files.problem, key)
            XCTAssertTrue(settings.microphoneName.isEmpty)
            XCTAssertEqual(try Data(contentsOf: local), data)
        }
    }
}
