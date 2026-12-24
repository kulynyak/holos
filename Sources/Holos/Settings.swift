import AppKit
import Combine
import ServiceManagement

enum TriggerKey: String, Codable, CaseIterable, Identifiable {
    case rightOption, rightCommand, rightControl, fn

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rightOption: return "Правий ⌥ Option"
        case .rightCommand: return "Правий ⌘ Command"
        case .rightControl: return "Правий ⌃ Control"
        case .fn: return "fn / 🌐"
        }
    }

    var shortTitle: String {
        switch self {
        case .rightOption: return "правий ⌥"
        case .rightCommand: return "правий ⌘"
        case .rightControl: return "правий ⌃"
        case .fn: return "fn"
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .rightOption: return 61
        case .rightCommand: return 54
        case .rightControl: return 62
        case .fn: return 63
        }
    }

    // Біти конкретної (правої) клавіші з IOKit: NX_DEVICERALTKEYMASK тощо
    func isPressed(_ flags: NSEvent.ModifierFlags) -> Bool {
        switch self {
        case .rightOption: return flags.rawValue & 0x40 != 0
        case .rightCommand: return flags.rawValue & 0x10 != 0
        case .rightControl: return flags.rawValue & 0x2000 != 0
        case .fn: return flags.contains(.function)
        }
    }
}

enum ModelRetention: String, Codable, CaseIterable {
    case one, all, none

    var title: String {
        switch self {
        case .one: return "Одну попередню"
        case .all: return "Усі попередні"
        case .none: return "Не зберігати"
        }
    }
}

final class Settings: ObservableObject {
    static let shared = Settings()

    static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Holos", isDirectory: true)
    }

    static var modelsDirectory: URL {
        supportDirectory.appendingPathComponent("models", isDirectory: true)
    }

    /// Тека Core ML-моделі Parakeet: ultra, якщо завантажена (точніша), інакше v3
    static var defaultParakeetModelPath: String {
        let ultra = modelsDirectory.appendingPathComponent("parakeet-ultra-coreml").path
        return FileManager.default.fileExists(atPath: ultra)
            ? ultra
            : modelsDirectory.appendingPathComponent("parakeet-tdt-0.6b-v3-coreml").path
    }

    static var defaultModelPath: String {
        // Повна large-v3 помітно точніша для української, ніж turbo; turbo — удвічі швидша
        modelsDirectory.appendingPathComponent("ggml-large-v3-q5_0.bin").path
    }

    private let defaults: UserDefaults
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var livePreview: Bool {
        didSet { defaults.set(livePreview, forKey: "livePreview") }
    }
    @Published var voiceCommands: Bool {
        didSet { defaults.set(voiceCommands, forKey: "voiceCommands") }
    }
    @Published var overlayPosition: OverlayPosition {
        didSet { defaults.set(overlayPosition.rawValue, forKey: "overlayPosition") }
    }
    @Published var profiles: [String: AppProfile] {
        didSet { defaults.set(try? JSONEncoder().encode(profiles), forKey: "appProfiles") }
    }

    func profile(for app: NSRunningApplication?) -> AppProfile {
        app?.bundleIdentifier.flatMap { profiles[$0] } ?? AppProfile()
    }

    @Published var triggerKey: TriggerKey {
        didSet { defaults.set(triggerKey.rawValue, forKey: "triggerKey") }
    }

    /// Код мови whisper («uk», «en», …) або «auto»
    @Published var language: String {
        didSet { defaults.set(language, forKey: "language") }
    }

    /// UID мікрофона з CoreAudio; порожній рядок — «Автоматично» (див. AudioDevices.resolve)
    @Published var microphoneUID: String {
        didSet {
            defaults.set(microphoneUID, forKey: "microphoneUID")
            // Назву запам'ятовуємо, щоб показати, який саме мікрофон від'єднано
            if let device = AudioDevices.inputs().first(where: { $0.uid == microphoneUID }) { microphoneName = device.name }
        }
    }

    @Published var microphoneName: String {
        didSet { defaults.set(microphoneName, forKey: "microphoneName") }
    }

    /// Підсилення в Holos, дБ, окремо для кожного мікрофона (UID → дБ). Застосовується до вже записаного
    /// звуку, тож системна гучність мікрофона й інші програми не змінюються.
    @Published var microphoneGains: [String: Double] {
        didSet { defaults.set(microphoneGains, forKey: "microphoneGains") }
    }

    static let gainRange: ClosedRange<Double> = -12...24

    func gain(for uid: String) -> Double {
        microphoneGains[uid] ?? 0
    }

    /// Подвійне натискання клавіші — запис без утримання
    @Published var handsFree: Bool {
        didSet { defaults.set(handsFree, forKey: "handsFree") }
    }

    /// Після завантаження моделі розпізнати секунду тиші, щоб перше диктування не було повільнішим
    @Published var warmUpModel: Bool {
        didSet { defaults.set(warmUpModel, forKey: "experimentalWarmUp") }
    }

    /// Whisper: без повторних спроб розпізнавання з вищою «температурою»
    @Published var noFallback: Bool {
        didSet { defaults.set(noFallback, forKey: "experimentalNoFallback") }
    }

    var transcriberOptions: Transcriber.Options {
        Transcriber.Options(noFallback: noFallback)
    }

    /// Заміни після розпізнавання (див. Replacements)
    @Published var replacementRules: [ReplacementRule] {
        didSet { defaults.set(try? JSONEncoder().encode(replacementRules), forKey: "replacementRules") }
    }

    var replacements: Replacements { Replacements(replacementRules) }

    /// Додає заміну нагору списку без повторів: така сама фраза («Модель пише», без урахування регістру)
    /// вдруге не з'являється — у наявної лише оновлюється «Замінити на».
    func addRule(from: String, to: String) {
        let key = from.trimmingCharacters(in: .whitespaces).lowercased()
        guard !key.isEmpty else { return }
        if let index = replacementRules.firstIndex(where: { $0.from.trimmingCharacters(in: .whitespaces).lowercased() == key }) {
            replacementRules[index].to = to
        } else {
            replacementRules.insert(ReplacementRule(from: from, to: to), at: 0)
        }
    }

    /// Запускати Holos знову, якщо він аварійно завершився (див. Watchdog)
    @Published var restartAfterCrash: Bool {
        didSet { defaults.set(restartAfterCrash, forKey: "restartAfterCrash") }
    }

    @Published var modelCheckInterval: UpdateInterval {
        didSet { defaults.set(modelCheckInterval.rawValue, forKey: "modelCheckInterval") }
    }

    @Published var modelPriority: ModelPriority {
        didSet { defaults.set(modelPriority.rawValue, forKey: "modelPriority") }
    }

    @Published var modelUseJournal: Bool {
        didSet { defaults.set(modelUseJournal, forKey: "modelUseJournal") }
    }

    @Published var modelRetention: ModelRetention {
        didSet { defaults.set(modelRetention.rawValue, forKey: "modelRetention") }
    }

    /// Файл моделі whisper
    @Published var modelPath: String {
        didSet { defaults.set(modelPath, forKey: "modelPath") }
    }

    /// Рушій розпізнавання; Parakeet — експериментальний
    @Published var engine: SpeechEngineKind {
        didSet { defaults.set(engine.rawValue, forKey: "engine") }
    }

    @Published var parakeetModelPath: String {
        didSet { defaults.set(parakeetModelPath, forKey: "parakeetModelPath") }
    }

    /// Модель рушія, який зараз вибрано
    var activeModelPath: String {
        engine == .parakeet ? parakeetModelPath : modelPath
    }

    /// Вибір моделі сам перемикає рушій
    func use(_ path: String, engine: SpeechEngineKind) {
        if engine == .parakeet {
            parakeetModelPath = path
        } else {
            modelPath = path
        }
        self.engine = engine
    }

    /// Вибраної моделі на диску немає, а інша встановлена — беремо її: спершу того самого рушія.
    /// Так працює будь-яка завантажена модель, наприклад лише Parakeet, хоча за замовчуванням стоїть whisper.
    /// Повертає модель, на яку перемкнулися.
    @discardableResult
    func useInstalledModelIfMissing() -> InstalledModel? {
        let path = activeModelPath
        let exists = engine == .parakeet ? ParakeetEngine.isModelDirectory(path) : FileManager.default.fileExists(atPath: path)
        guard !exists else { return nil }
        let installed = InstalledModel.scan()
        func best(_ kind: SpeechEngineKind) -> InstalledModel? {
            let models = installed.filter { $0.engine == kind }
            return models.first { [Settings.defaultModelPath, Settings.defaultParakeetModelPath].contains($0.path) } ?? models.first
        }
        guard let model = best(engine) ?? best(engine == .whisper ? .parakeet : .whisper) else { return nil }
        use(model.path, engine: model.engine)
        return model
    }

    /// Підказка для whisper: імена, терміни, бажаний стиль
    @Published var prompt: String {
        didSet { defaults.set(prompt, forKey: "prompt") }
    }

    @Published var playSounds: Bool {
        didSet { defaults.set(playSounds, forKey: "playSounds") }
    }

    /// Зберігати аудіо й текст кожного диктування на цьому Mac для аналізу помилок (див. Journal)
    @Published var keepJournal: Bool {
        didSet { defaults.set(keepJournal, forKey: "keepJournal") }
    }

    /// Тека журналу диктувань
    @Published var journalPath: String {
        didSet { defaults.set(journalPath, forKey: "journalPath") }
    }

    var journalDirectory: URL { URL(fileURLWithPath: journalPath, isDirectory: true) }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        livePreview = defaults.object(forKey: "livePreview") as? Bool ?? true
        voiceCommands = defaults.object(forKey: "voiceCommands") as? Bool ?? true
        overlayPosition = OverlayPosition(rawValue: defaults.string(forKey: "overlayPosition") ?? "") ?? .caret
        profiles = defaults.data(forKey: "appProfiles").flatMap { try? JSONDecoder().decode([String: AppProfile].self, from: $0) } ?? [:]
        triggerKey = TriggerKey(rawValue: defaults.string(forKey: "triggerKey") ?? "") ?? .rightOption
        language = defaults.string(forKey: "language") ?? DictationLanguage.defaultCode
        microphoneUID = defaults.string(forKey: "microphoneUID") ?? ""
        microphoneName = defaults.string(forKey: "microphoneName") ?? ""
        microphoneGains = defaults.dictionary(forKey: "microphoneGains") as? [String: Double] ?? [:]
        modelCheckInterval = UpdateInterval(rawValue: defaults.string(forKey: "modelCheckInterval") ?? "") ?? .daily
        modelPriority = ModelPriority(rawValue: defaults.string(forKey: "modelPriority") ?? "") ?? .balanced
        modelUseJournal = defaults.bool(forKey: "modelUseJournal")
        modelRetention = ModelRetention(rawValue: defaults.string(forKey: "modelRetention") ?? "") ?? .one
        modelPath = defaults.string(forKey: "modelPath") ?? Settings.defaultModelPath
        engine = SpeechEngineKind(rawValue: defaults.string(forKey: "engine") ?? "") ?? .whisper
        parakeetModelPath = defaults.string(forKey: "parakeetModelPath") ?? Settings.defaultParakeetModelPath
        prompt = defaults.string(forKey: "prompt") ?? ""
        playSounds = defaults.object(forKey: "playSounds") as? Bool ?? true
        keepJournal = defaults.bool(forKey: "keepJournal")
        journalPath = defaults.string(forKey: "journalPath") ?? Journal.defaultDirectory.path
        handsFree = defaults.object(forKey: "handsFree") as? Bool ?? true
        warmUpModel = defaults.bool(forKey: "experimentalWarmUp")
        noFallback = defaults.bool(forKey: "experimentalNoFallback")
        // Налаштування, які прибрано
        for key in ["keepMicrophoneWarm", "experimentalFastLongPhrases", "correctionServer", "correctionModel",
                    "correctionEnabled", "correctionEndpoint"] {
            defaults.removeObject(forKey: key)
        }
        if let data = defaults.data(forKey: "replacementRules"),
           let rules = try? JSONDecoder().decode([ReplacementRule].self, from: data) {
            replacementRules = rules
        } else {
            // Раніше заміни були текстом «що → на що» по рядку
            let migrated = Replacements.parse(defaults.string(forKey: "replacements") ?? "")
            replacementRules = migrated
            defaults.set(try? JSONEncoder().encode(migrated), forKey: "replacementRules")
            defaults.removeObject(forKey: "replacements")
        }
        restartAfterCrash = defaults.object(forKey: "restartAfterCrash") as? Bool ?? true
        // Для мікрофона, вибраного до появи microphoneName
        if microphoneName.isEmpty, !microphoneUID.isEmpty,
           let device = AudioDevices.inputs().first(where: { $0.uid == microphoneUID }) {
            microphoneName = device.name
        }
    }
}

/// Модель розпізнавання на диску — для списку на вкладці «Розпізнавання»
struct InstalledModel: Identifiable, Hashable {
    let path: String
    let engine: SpeechEngineKind
    let title: String

    var id: String { path }

    /// Файли ggml-*.bin (whisper) і теки Core ML (Parakeet) у теці моделей; недокачані (.part) пропускаються
    static func scan() -> [InstalledModel] {
        let directory = Settings.modelsDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.sorted().compactMap { name in
            let path = directory.appendingPathComponent(name).path
            if name.hasPrefix("ggml-") && name.hasSuffix(".bin") {
                return InstalledModel(path: path, engine: .whisper, title: title(for: name))
            }
            if !name.hasSuffix(".part") && ParakeetEngine.isModelDirectory(path) {
                return InstalledModel(path: path, engine: .parakeet, title: title(for: name))
            }
            return nil
        }
    }

    static func title(for name: String) -> String {
        switch name {
        case "ggml-large-v3-q5_0.bin": return "Whisper large-v3"
        case "ggml-large-v3-turbo-q8_0.bin": return "Whisper large-v3 turbo"
        case "parakeet-ultra-coreml": return "Parakeet ultra"
        case "parakeet-tdt-0.6b-v3-coreml": return "Parakeet v3"
        default: return name
        }
    }
}

enum ModelState: Equatable {
    case loading
    case ready(loadSeconds: Double)
    case failed(String)
}

/// Стан, який показує вікно налаштувань
final class AppStatus: ObservableObject {
    static let shared = AppStatus()

    @Published var model: ModelState = .loading
    @Published var microphoneAllowed = false
    @Published var accessibilityAllowed = false
}
