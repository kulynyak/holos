import AppKit
import Combine

struct UpdateTrial {
    let source: ModelSource
    let assets: [ModelSource.Asset]
    let original: [String]
    let directory: URL
    let old: ModelScore
    let new: ModelScore
    var candidate: URL { directory.appendingPathComponent(source.target.lastPathComponent) }

    func verify() throws {
        guard try assets.map({ try $0.hash(in: source.target) }) == original,
            try assets.allSatisfy({ try $0.hash(in: candidate) == $0.digest })
        else { throw UpdateError("Після тесту файли змінилися. Перевірте модель знову.") }
    }

    static func check(
        _ source: ModelSource, benchmark: ModelBenchmark, skip: String?, executable: URL? = Bundle.main.executableURL,
        beforeBenchmark: @escaping @MainActor () async throws -> Void = {},
        progress: @escaping @MainActor (String) -> Void
    ) async throws -> UpdateTrial? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let assets = try await source.latest(using: session)
        let original = try assets.map { try $0.hash(in: source.target) }
        guard assets.map(\.digest) != original else { return nil }
        if skip == signature(assets, original) {
            throw UpdateError("Цю версію вже перевірено. Для повторного тесту натисніть «Перевірити зараз».")
        }
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            let candidate = folder.appendingPathComponent(source.target.lastPathComponent)
            let needed = assets.reduce(0) { $0 + $1.size }
            if let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage,
                free < Int64(needed) + 250_000_000
            {
                throw UpdateError("Бракує місця для тестової копії моделі.")
            }
            let bytes = zip(assets, original).reduce(0) { $0 + ($1.0.digest == $1.1 ? 0 : $1.0.size) }
            let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            await progress("Завантаження моделі (\(size))…")
            try await source.download(assets, to: candidate, using: session, existing: original)
            try await beforeBenchmark()
            await progress("Перевіряю поточну модель…")
            let old = try benchmark.run(source.target, executable: executable)
            await progress("Перевіряю нову модель…")
            let new = try benchmark.run(candidate, executable: executable)
            guard old.corpus == new.corpus, old.count == new.count, old.words == new.words, old.errors < old.words, new.errors < new.words
            else {
                throw UpdateError("Результати тестів непорівнянні. Поточна модель залишається.")
            }
            return UpdateTrial(source: source, assets: assets, original: original, directory: folder, old: old, new: new)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    static func signature(_ assets: [ModelSource.Asset], _ current: [String]) -> String {
        (current + assets.map(\.digest)).joined(separator: ":")
    }
}

@MainActor
final class ModelUpdates: ObservableObject {
    static let shared = ModelUpdates()
    private let settings = Settings.shared
    private let defaults = UserDefaults.standard
    private var subscriptions = Set<AnyCancellable>()
    private var operation: Task<Void, Never>?
    private var trial: UpdateTrial?
    private var source: ModelSource?
    private var automatic = false
    private var benchmarking = false
    private var stopping = false
    private var retryAfter = Date.distantPast
    private var idle: () -> Bool = { false }
    var activate: ((ModelSource, URL, UpdateTrial?, @escaping (String) -> Void) -> Void)?
    @Published private(set) var busy = false
    @Published private(set) var switching = false
    @Published private(set) var message = ""
    @Published private(set) var available = false
    @Published private(set) var backups = [URL]()
    @Published private(set) var checked: Date?
    @Published private(set) var notice = ""

    private var selected: ModelSource? { ModelSource(settings.activeModelPath, engine: settings.engine) }
    private var key: String { "modelCheck." + (source?.target.lastPathComponent ?? "") }

    private var testedKey: String {
        key + ".tested." + settings.modelPriority.rawValue + (settings.modelUseJournal ? ".journal" : "")
    }

    func start(idle: @escaping () -> Bool) {
        self.idle = idle
        Timer.publish(every: 60, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.schedule() }.store(in: &subscriptions)
        Publishers.CombineLatest3(settings.$engine, settings.$modelPath, settings.$parakeetModelPath)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.syncSelection() }.store(in: &subscriptions)
        settings.$modelPriority.receive(on: RunLoop.main).sink { [weak self] _ in self?.describe() }.store(in: &subscriptions)
        settings.$modelCheckInterval.receive(on: RunLoop.main).sink { [weak self] value in
            if value == .manual, self?.automatic == true { self?.operation?.cancel() }
        }.store(in: &subscriptions)
        Publishers.CombineLatest(settings.$modelUseJournal, settings.$journalPath).dropFirst()
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.invalidate() }.store(in: &subscriptions)
        syncSelection()
    }

    func prepareToQuit() -> Bool {
        stopping = true
        operation?.cancel()
        if !busy { discard() }
        return !busy
    }

    func finishBeforeQuit() async {
        await operation?.value
        while switching { try? await Task.sleep(for: .milliseconds(50)) }
        discard()
    }

    func recordingStarted() {
        if benchmarking {
            retryAfter = Date().addingTimeInterval(900)
            operation?.cancel()
        }
    }

    private func awaitIdle() async throws {
        while !idle() {
            message = "Чекаю завершення диктування…"
            try await Task.sleep(for: .seconds(1))
        }
        try Task.checkCancellation()
        benchmarking = true
    }

    private func syncSelection() {
        guard selected != source || source == nil else { return }
        invalidate()
        source = selected
        checked = defaults.object(forKey: key) as? Date
        refreshBackups()
        if source == nil { message = "Автоматичне оновлення доступне для стандартних моделей Holos у теці models." }
    }

    func refreshBackups() {
        backups = source.map { ModelArchive(target: $0.target).backups() } ?? []
    }

    private func invalidate() {
        operation?.cancel()
        if !switching { discard() }
        notice = ""
        message = ""
    }

    private func schedule() {
        guard !stopping, Date() >= retryAfter, !busy, !available, idle(), source != nil, settings.modelCheckInterval.due(last: checked)
        else { return }
        check(automatically: true)
    }

    func check(automatically: Bool = false) {
        syncSelection()
        guard !stopping, !busy, let source else { return }
        guard idle() else {
            message = "Завершіть диктування, дочекайтеся моделі й перевірте файли налаштувань."
            return
        }
        discard()
        automatic = automatically
        busy = true
        notice = ""
        message = "Перевіряю файли на Hugging Face…"
        let benchmark = ModelBenchmark(
            engine: source.engine, journal: settings.modelUseJournal ? settings.journalDirectory : nil,
            language: settings.language)
        let skip = automatically ? defaults.string(forKey: testedKey) : nil
        operation = Task {
            defer {
                benchmarking = false
                busy = false
                operation = nil
            }
            do {
                let result = try await UpdateTrial.check(
                    source, benchmark: benchmark, skip: skip, beforeBenchmark: { try await self.awaitIdle() }
                ) { text in
                    if !Task.isCancelled { self.message = text }
                }
                guard !Task.isCancelled, source == selected else {
                    if let result { try? FileManager.default.removeItem(at: result.directory) }
                    throw CancellationError()
                }
                trial = result
                if result != nil {
                    describe()
                } else {
                    message = "Установлено актуальну модель."
                }
            } catch {
                guard self.source == source else { return }
                message = Task.isCancelled ? "Перевірку скасовано." : error.localizedDescription
                if Task.isCancelled { return }
            }
            checked = Date()
            defaults.set(checked, forKey: key)
        }
    }

    func cancel() {
        retryAfter = Date().addingTimeInterval(86400)
        operation?.cancel()
    }

    private func describe() {
        guard let trial else { return }
        available = settings.modelPriority.recommends(trial.new, over: trial.old)
        notice = available ? "Модель пройшла тест краще — переглянути…" : "Заміна моделі не дає переваги — переглянути…"
        if !available { defaults.set(UpdateTrial.signature(trial.assets, trial.original), forKey: testedKey) }
        message = """
            \(trial.old.count) записів, \(trial.old.words) слів. Менше — краще.
            Поточна модель — \(trial.old.summary)
            Нова модель — \(trial.new.summary)
            \(available ? "Рекомендуємо оновити модель." : "За вибраним пріоритетом заміна не дає переваги.")
            """
    }

    func discard() {
        if let trial { try? FileManager.default.removeItem(at: trial.directory) }
        trial = nil
        available = false
        notice = ""
    }

    func decline() {
        if let trial { defaults.set(UpdateTrial.signature(trial.assets, trial.original), forKey: testedKey) }
        discard()
        message = "Залишено поточну модель."
    }

    func confirm(backup: URL? = nil) {
        guard !stopping, let source, !busy, let activate, let url = backup ?? trial?.candidate else { return }
        let retention = settings.modelRetention
        let alert = NSAlert()
        alert.messageText = backup == nil ? "Установити перевірену модель?" : "Повернути попередню модель?"
        let warning: String
        switch retention {
        case .none: warning = "Поточну модель і резервні копії буде видалено."
        case .one: warning = "Залишиться лише одна резервна копія — поточна версія."
        case .all: warning = "Поточна версія стане резервною."
        }
        alert.informativeText = InstalledModel.title(for: source.target.lastPathComponent) + ". " + warning
        alert.addButton(withTitle: "Скасувати")
        alert.addButton(withTitle: backup == nil ? "Установити" : "Повернути")
        guard alert.runModal() == .alertSecondButtonReturn, source == selected, !busy, retention == settings.modelRetention,
            backup != nil || (available && trial?.candidate == url)
        else { return }
        guard idle() else {
            message = "Завершіть диктування й повторіть спробу."
            return
        }
        busy = true
        switching = true
        message = "Перемикаю модель…"
        activate(source, url, backup == nil ? trial : nil) { [weak self] result in
            guard let self else { return }
            switching = false
            busy = false
            discard()
            refreshBackups()
            if self.source == source { message = result }
        }
    }
}
