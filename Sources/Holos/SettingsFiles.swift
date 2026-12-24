import Combine
import Foundation

/// Файли незалежні: можна поширювати лише заміни. Системні налаштування
/// залишаються локальною копією для першого запуску й відновлення.
final class SettingsFiles {
    static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/holos")
    private let settings: Settings
    private let directory: URL
    private var subscriptions = Set<AnyCancellable>()
    private(set) var problem: String?

    init(settings: Settings, directory: URL = SettingsFiles.defaultDirectory) {
        self.settings = settings
        self.directory = directory
    }

    func start(onChange: @escaping () -> Void) {
        sync()
        // Повторно відкриваємо шлях і після атомарної заміни файла або посилання.
        Timer.publish(every: 1, tolerance: 0.2, on: .main, in: .common).autoconnect()
            .map { _ in () }
            .merge(with: settings.objectWillChange.debounce(for: .milliseconds(250), scheduler: RunLoop.main))
            .sink { [weak self] in
                guard let self else { return }
                let previous = self.problem
                self.sync()
                if self.problem != previous { onChange() }
            }.store(in: &subscriptions)
    }

    private struct Snapshot {
        let disk: Data
        let app: Data
    }

    private var saved = [String: Snapshot]()

    func sync() {
        problem = nil
        update("config.json", current: Shared(settings)) { try $0.apply(to: settings) }
        update("local.json", current: Local(settings)) { try $0.apply(to: settings) }
        update("replacements.json", current: settings.replacementRules.map(ReplacementFile.Entry.init)) { rules in
            settings.replacementRules = rules.map(\.rule)
        }
    }

    private func update<Value: Codable>(_ name: String, current: Value, apply: (Value) throws -> Void) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let app = try encoder.encode(current)
            let path = directory.appendingPathComponent(name)
            let manager = FileManager.default
            let previous = saved[name]
            if previous == nil {
                try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            if previous == nil && !manager.fileExists(atPath: path.path) {
                // Не замінюємо пошкоджене посилання або файл, створений іншою програмою.
                try app.write(to: path, options: .withoutOverwriting)
                saved[name] = Snapshot(disk: app, app: app)
                return
            }
            let target = path.resolvingSymlinksInPath()
            let disk = try Data(contentsOf: target)
            if disk != previous?.disk {
                let value = try JSONDecoder().decode(Value.self, from: disk)
                // Не стираємо невідомі поля під час наступного збереження.
                let source = try JSONSerialization.jsonObject(with: disk)
                let canonical = try encoder.encode(value)
                let decoded = try JSONSerialization.jsonObject(with: canonical)
                guard (source as? NSObject)?.isEqual(decoded) == true else { throw CocoaError(.fileReadCorruptFile) }
                if canonical == app {
                    saved[name] = Snapshot(disk: disk, app: app)
                    return
                }
                guard previous == nil || previous?.app == app else {
                    problem = "Конфлікт змін у \(name). Узгодьте файл і налаштування."
                    return
                }
                try apply(value)
                saved[name] = Snapshot(disk: disk, app: canonical)
            } else if previous?.app != app {
                try app.write(to: target, options: .atomic)
                saved[name] = Snapshot(disk: app, app: app)
            }
        } catch {
            problem = "Перевірте ~/.config/holos/\(name) і права доступу"
        }
    }

    private struct Shared: Codable {
        let language: String
        let prompt: String
        let profiles: [String: AppProfile]
        let triggerKey: TriggerKey
        let overlayPosition: OverlayPosition
        let livePreview: Bool
        let voiceCommands: Bool
        let handsFree: Bool
        let playSounds: Bool
        let warmUpModel: Bool
        let noFallback: Bool

        init(_ settings: Settings) {
            language = settings.language
            prompt = settings.prompt
            profiles = settings.profiles
            triggerKey = settings.triggerKey
            overlayPosition = settings.overlayPosition
            livePreview = settings.livePreview
            voiceCommands = settings.voiceCommands
            handsFree = settings.handsFree
            playSounds = settings.playSounds
            warmUpModel = settings.warmUpModel
            noFallback = settings.noFallback
        }

        func apply(to settings: Settings) throws {
            let codes = Set(DictationLanguage.all.map(\.code) + [DictationLanguage.auto])
            guard codes.contains(language), profiles.values.allSatisfy({ $0.language.isEmpty || codes.contains($0.language) }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            if settings.language != language { settings.language = language }
            if settings.prompt != prompt { settings.prompt = prompt }
            if settings.profiles != profiles { settings.profiles = profiles }
            if settings.triggerKey != triggerKey { settings.triggerKey = triggerKey }
            if settings.overlayPosition != overlayPosition { settings.overlayPosition = overlayPosition }
            if settings.livePreview != livePreview { settings.livePreview = livePreview }
            if settings.voiceCommands != voiceCommands { settings.voiceCommands = voiceCommands }
            if settings.handsFree != handsFree { settings.handsFree = handsFree }
            if settings.playSounds != playSounds { settings.playSounds = playSounds }
            if settings.warmUpModel != warmUpModel { settings.warmUpModel = warmUpModel }
            if settings.noFallback != noFallback { settings.noFallback = noFallback }
        }
    }

    private struct Local: Codable {
        let microphoneUID: String
        let microphoneName: String
        let microphoneGains: [String: Double]
        let engine: SpeechEngineKind
        let modelPath: String
        let parakeetModelPath: String
        let journalPath: String
        let keepJournal: Bool
        let restartAfterCrash: Bool
        let launchAtLogin: Bool
        let modelCheckInterval: UpdateInterval?
        let modelPriority: ModelPriority?
        let modelUseJournal: Bool?
        let modelRetention: ModelRetention?  // У попередніх версіях цього поля немає.

        init(_ settings: Settings) {
            microphoneUID = settings.microphoneUID
            microphoneName = settings.microphoneName
            microphoneGains = settings.microphoneGains
            engine = settings.engine
            modelPath = settings.modelPath
            parakeetModelPath = settings.parakeetModelPath
            journalPath = settings.journalPath
            keepJournal = settings.keepJournal
            restartAfterCrash = settings.restartAfterCrash
            launchAtLogin = settings.launchAtLogin
            modelCheckInterval = settings.modelCheckInterval
            modelPriority = settings.modelPriority
            modelUseJournal = settings.modelUseJournal
            modelRetention = settings.modelRetention
        }

        func apply(to settings: Settings) throws {
            guard microphoneGains.values.allSatisfy(Settings.gainRange.contains),
                [modelPath, parakeetModelPath, journalPath].allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") })
            else {
                throw CocoaError(.fileReadCorruptFile)
            }
            if settings.microphoneUID != microphoneUID { settings.microphoneUID = microphoneUID }
            if settings.microphoneName != microphoneName { settings.microphoneName = microphoneName }
            if settings.microphoneGains != microphoneGains { settings.microphoneGains = microphoneGains }
            if settings.engine != engine { settings.engine = engine }
            if settings.modelPath != modelPath { settings.modelPath = modelPath }
            if settings.parakeetModelPath != parakeetModelPath { settings.parakeetModelPath = parakeetModelPath }
            if settings.journalPath != journalPath { settings.journalPath = journalPath }
            if settings.keepJournal != keepJournal { settings.keepJournal = keepJournal }
            if settings.restartAfterCrash != restartAfterCrash { settings.restartAfterCrash = restartAfterCrash }
            if settings.modelCheckInterval != (modelCheckInterval ?? .daily) { settings.modelCheckInterval = modelCheckInterval ?? .daily }
            if settings.modelPriority != (modelPriority ?? .balanced) { settings.modelPriority = modelPriority ?? .balanced }
            if settings.modelUseJournal != (modelUseJournal ?? false) { settings.modelUseJournal = modelUseJournal ?? false }
            let retention = modelRetention ?? .one
            if settings.modelRetention != retention { settings.modelRetention = retention }
            if settings.launchAtLogin != launchAtLogin { settings.launchAtLogin = launchAtLogin }
        }
    }
}
