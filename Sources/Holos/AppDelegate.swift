import AppKit
import Carbon.HIToolbox
import Combine
import ServiceManagement
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    private enum Phase { case idle, recording, transcribing, reviewing }

    private let settings = Settings.shared
    private lazy var files = SettingsFiles(settings: settings)
    private let status = AppStatus.shared
    private let recorder = AudioRecorder()
    private let whisper = Transcriber()
    /// Експериментальний рушій (Settings.engine)
    private let parakeet = ParakeetEngine()
    /// Рушій, модель якого зараз завантажено чи вантажиться
    private lazy var engine: SpeechEngine = whisper
    private let journal = Journal()
    private let editPanel = EditPanel()
    /// Лівий ⌥ був натиснутий, коли запис закінчився: перед вставкою показати вікно редагування
    private var editRequested = false
    private var history = DictationHistory()
    private var journalSession = Journal.Session()
    private var journalEntry: (entry: Journal.Entry, samples: [Float])?
    private let hotkey = HotkeyMonitor()
    private let historyShortcut = GlobalShortcut()
    private let correctionsShortcut = GlobalShortcut()
    private var profile = AppProfile()
    private var dictationLanguage = ""
    private var commandsEnabled = true
    private var openHistory: NSMenu?
    private lazy var overlay = OverlayController(shortcutAvailable: historyShortcut.available) { [weak self] in
        self?.showHistory()
    }
    /// Уся робота з whisper — лише в цій черзі
    private let work = DispatchQueue(label: "holos.whisper", qos: .userInitiated)

    private var statusItem: NSStatusItem!
    private let stateMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let historyMenu = NSMenu()
    private let updateItem = NSMenuItem(title: "", action: #selector(openModelUpdates), keyEquivalent: "")
    private let historyPanel = HistoryPanel()
    private let microphoneMenu = NSMenu()
    private let languageMenu = NSMenu()
    private let triggerKeyMenu = NSMenu()
    private lazy var settingsWindow = SettingsWindowController()
    private var cancellables = Set<AnyCancellable>()
    private var permissionTimer: Timer?
    private var maxDurationTimer: Timer?
    private var previewTimer: Timer?
    private var previewBusy = false
    private var generation = 0

    private var terminationSignal: DispatchSourceSignal?

    private var phase = Phase.idle {
        didSet {
            if phase != .recording {
                previewTimer?.invalidate()
                previewTimer = nil
            }
            updateStatusItem()
        }
    }
    /// Поточний запис іде без утримання клавіші
    private var handsFree = false
    private var recordingStartedAt = Date()
    /// Чому зірвався останній запис; показується в меню до наступної спроби
    private var lastError: String?
    /// Повідомлення в меню до наступного диктування (наприклад, про перезапуск після збою)
    private var notice: String?

    private let minimumDuration = 0.3  // коротше — випадкове натискання
    private let maximumDuration = 180.0 // запобіжник, якщо подія відпускання загубилася
    private let silenceRMS: Float = 0.003
    /// Скільки ще слухати після відпускання клавіші: кінець останнього слова часто звучить уже після нього
    private let recordingTail = 0.15

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.app.notice("Holos \(Self.version, privacy: .public) запущено")
        Watchdog.markRunning()
        handleTerminationSignal()
        if CommandLine.arguments.contains(Watchdog.afterCrashArgument) {
            notice = "Holos перезапустився після збою"
            Log.app.notice("Запущено агентом після збою")
        }
        settings.$launchAtLogin.removeDuplicates().dropFirst().sink { [weak self] enabled in
            guard (SMAppService.mainApp.status == .enabled) != enabled else { return }
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                DispatchQueue.main.async {
                    self?.notice = "Не вдалося змінити автозапуск"
                    self?.settings.launchAtLogin = SMAppService.mainApp.status == .enabled
                    self?.updateStatusItem()
                }
            }
        }.store(in: &cancellables)
        files.start { [weak self] in self?.updateStatusItem() }
        settings.$restartAfterCrash.removeDuplicates().sink { enabled in
            Watchdog.sync(enabled: enabled)
        }.store(in: &cancellables)
        // Завантажили не ту модель, що вибрана (наприклад, лише Parakeet), — беремо ту, що є
        if let model = settings.useInstalledModelIfMissing() {
            Log.app.notice("Вибраної моделі немає, беру \(model.title, privacy: .public)")
        }
        setupStatusItem()

        hotkey.key = settings.triggerKey
        hotkey.handsFreeEnabled = settings.handsFree
        hotkey.onStart = { [weak self] in self?.startRecording() }
        hotkey.onFinish = { [weak self] in self?.finishRecording() }
        hotkey.onCancel = { [weak self] in self?.cancelRecording() }
        hotkey.onHandsFree = { [weak self] in self?.enterHandsFree() }
        hotkey.onEditLast = { [weak self] in self?.editLastDictation() }
        correctionsShortcut.register(letter: UInt32(kVK_ANSI_R)) { [weak self] in self?.learnCorrections() }
        historyShortcut.register(letter: UInt32(kVK_ANSI_H)) { [weak self] in self?.showHistory() }
        hotkey.start()

        // Вимкнення журналу чи зміна теки скасовує також незавершені записи й правки.
        settings.$keepJournal.combineLatest(settings.$journalPath)
            .removeDuplicates { $0.0 == $1.0 && $0.1 == $1.1 }
            .sink { [weak self] enabled, path in
                self?.journalSession.configure(enabled: enabled, path: path)
                self?.journalEntry = nil
            }.store(in: &cancellables)

        settings.$handsFree.dropFirst().sink { [weak self] enabled in
            self?.hotkey.handsFreeEnabled = enabled
        }.store(in: &cancellables)

        recorder.onLevel = { [weak self] rms in
            DispatchQueue.main.async { self?.overlay.model.push(rms: rms) }
        }
        recorder.onFailure = { [weak self] message in self?.recordingFailed(message) }

        settings.$triggerKey.dropFirst().sink { [weak self] key in
            self?.hotkey.key = key
            DispatchQueue.main.async { self?.updateStatusItem() }
        }.store(in: &cancellables)

        settings.$language.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateStatusItem() }
        }.store(in: &cancellables)

        // Перезавантажуємо лише тоді, коли змінився рушій чи модель саме вибраного рушія
        Publishers.CombineLatest3(settings.$engine, settings.$modelPath, settings.$parakeetModelPath)
            .map { engine, whisperPath, parakeetPath in "\(engine.rawValue):\(engine == .parakeet ? parakeetPath : whisperPath)" }
            .removeDuplicates()
            .dropFirst()
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.loadModel()
                self?.updateStatusItem()
            }
            .store(in: &cancellables)

        status.$model.receive(on: RunLoop.main).sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateStatusItem() }
        }.store(in: &cancellables)

        loadModel()
        ModelUpdates.shared.activate = { [weak self] source, url, trial, finish in
            self?.switchModel(source, incoming: url, trial: trial, finish: finish)
        }
        ModelUpdates.shared.start { [weak self] in
            guard let self, phase == .idle, status.model != .loading else { return false }
            return files.problem == nil
        }
        ModelUpdates.shared.$notice.receive(on: RunLoop.main).sink { [weak self] value in
            self?.updateItem.title = value
            self?.updateItem.isHidden = value.isEmpty
            self?.updateStatusItem()
        }.store(in: &cancellables)
        setupPermissions()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !ModelUpdates.shared.prepareToQuit() else { return .terminateNow }
        Task { @MainActor in
            await ModelUpdates.shared.finishBeforeQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        files.sync()
        Watchdog.markStopped()
        // У черзі розпізнавання: якщо воно якраз іде, дочекаємося його
        work.sync {
            whisper.unload()
            parakeet.unload()
        }
        Log.app.notice("Holos завершено")
    }

    /// SIGTERM (pkill, оновлення) — звичайний вихід, а не збій: інакше Watchdog запустив би Holos знову
    private func handleTerminationSignal() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        terminationSignal = source
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        guard let commit = info?["HolosCommit"] as? String else { return short }
        return "\(short) · \(commit)"
    }

    // MARK: - Дозволи

    private func setupPermissions() {
        refreshPermissions()
        if !Permissions.microphoneAllowed {
            Permissions.requestMicrophone { [weak self] _ in self?.refreshPermissions() }
        }
        if !Permissions.accessibilityAllowed {
            Permissions.requestAccessibility()
        }
        if !Permissions.microphoneAllowed || !Permissions.accessibilityAllowed {
            settingsWindow.show(.general)
        }
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.refreshPermissions()
        }
    }

    private func refreshPermissions() {
        let accessibility = Permissions.accessibilityAllowed
        if accessibility && !status.accessibilityAllowed {
            // Глобальні монітори, встановлені без дозволу, мовчать — перевстановлюємо
            hotkey.start()
        }
        if status.accessibilityAllowed != accessibility {
            status.accessibilityAllowed = accessibility
            Log.app.notice("Універсальний доступ: \(accessibility ? "так" : "ні", privacy: .public)")
        }
        let microphone = Permissions.microphoneAllowed
        if status.microphoneAllowed != microphone {
            status.microphoneAllowed = microphone
            Log.app.notice("Мікрофон: \(microphone ? "так" : "ні", privacy: .public)")
        }
        updateStatusItem()
    }

    // MARK: - Модель

    private func switchModel(_ source: ModelSource, incoming: URL, trial: UpdateTrial?, finish: @escaping (String) -> Void) {
        guard settings.activeModelPath == source.target.path, settings.engine == source.engine else {
            finish("Вибір моделі змінився.")
            return
        }
        status.model = .loading
        let retention = settings.modelRetention
        let warmUp = settings.warmUpModel
        let active: SpeechEngine = source.engine == .parakeet ? parakeet : whisper
        work.async { [weak self, status] in
            let start = Date()
            var state: ModelState
            var message: String
            do {
                try trial?.verify()
                let clean = try ModelArchive(target: source.target).apply(incoming, restoring: trial == nil, retention: retention) {
                    try active.load(path: source.target.path)
                }
                state = .ready(loadSeconds: Date().timeIntervalSince(start))
                message = trial == nil ? "Попередню модель повернено." : "Нову модель встановлено."
                if !clean { message += " Не всі зайві копії вдалося видалити." }
                if warmUp { active.warmUp() }
            } catch let error as ModelArchive.RecoveryFailure {
                message = error.localizedDescription
                state = .failed(message)
            } catch {
                message = "Помилка перемикання. " + error.localizedDescription
                do {
                    try active.load(path: source.target.path)
                    state = .ready(loadSeconds: Date().timeIntervalSince(start))
                } catch { state = .failed(error.localizedDescription) }
            }
            DispatchQueue.main.async { [weak self, state, message] in
                if self?.settings.activeModelPath == source.target.path { status.model = state }
                finish(message)
            }
        }
    }

    /// Модель вибраного рушія; модель іншого звільняється, щоб не тримати в пам'яті обидві
    private func loadModel() {
        status.model = .loading
        let kind = settings.engine
        let path = settings.activeModelPath
        let warmUp = settings.warmUpModel
        let (active, inactive): (SpeechEngine, SpeechEngine) = kind == .parakeet ? (parakeet, whisper) : (whisper, parakeet)
        engine = active
        work.async { [status] in
            inactive.unload()
            let start = Date()
            do {
                try active.load(path: path)
                let seconds = Date().timeIntervalSince(start)
                DispatchQueue.main.async { status.model = .ready(loadSeconds: seconds) }
                Log.app.info("Модель \(kind.rawValue, privacy: .public) завантажено за \(seconds, format: .fixed(precision: 1)) с")
            } catch {
                DispatchQueue.main.async { status.model = .failed(error.localizedDescription) }
                return
            }
            // Диктування, якщо почнеться зараз, почекає в цій самій черзі
            if warmUp {
                let warmStart = Date()
                active.warmUp()
                Log.app.info("Модель прогріто за \(Date().timeIntervalSince(warmStart), format: .fixed(precision: 1)) с")
            }
        }
    }

    // MARK: - Диктування

    private func startRecording() {
        guard phase == .idle else {
            hotkey.reset()
            return
        }
        guard case .ready = status.model else {
            hotkey.reset()
            NSSound.beep()
            return
        }
        lastError = nil
        notice = nil
        handsFree = false
        // Мікрофон відкривається у фоні: клавіша й анімація не чекають на нього
        profile = settings.profile(for: NSWorkspace.shared.frontmostApplication)
        dictationLanguage = profile.language.isEmpty ? settings.language : profile.language
        commandsEnabled = settings.voiceCommands
        journalSession.beginRecording()
        recorder.start(deviceUID: settings.microphoneUID, gains: settings.microphoneGains)
        recordingStartedAt = Date()
        phase = .recording
        DispatchQueue.main.async { ModelUpdates.shared.recordingStarted() }
        generation += 1
        overlay.model.correctionsAvailable = correctionsShortcut.available
        overlay.model.previewEnabled = settings.livePreview
        overlay.show(.recording)
        if settings.livePreview {
            previewTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.previewRecording() }
        }
        playSound("Tink")
        maxDurationTimer = Timer(timeInterval: maximumDuration, repeats: false) { [weak self] _ in
            self?.hotkey.reset()
            self?.finishRecording()
        }
        if let maxDurationTimer { RunLoop.main.add(maxDurationTimer, forMode: .common) }
    }

    private func previewRecording() {
        guard phase == .recording, !previewBusy, settings.livePreview, case .ready = status.model else { return }
        let audio = recorder.recentAudio()
        guard Transcriber.rms(audio) >= silenceRMS else { return }
        previewBusy = true
        let request = generation
        let language = dictationLanguage
        let prompt = settings.prompt
        work.async { [weak self, engine] in
            let draft = engine.transcribe(audio, prompt: prompt, language: language, options: Transcriber.Options(noFallback: true))
            DispatchQueue.main.async {
                guard let self else { return }
                self.previewBusy = false
                guard self.phase == .recording, self.generation == request, self.settings.livePreview else { return }
                let raw = self.commandsEnabled ? VoiceCommands.process(draft) : draft
                self.overlay.model.preview = self.profile.format(self.settings.replacements.apply(to: raw))
            }
        }
    }

    private func enterHandsFree() {
        guard phase == .recording else { return }
        handsFree = true
        overlay.show(.handsFree)
        updateStatusItem()
    }

    private func cancelRecording() {
        guard phase == .recording else { return }
        openHistory?.cancelTracking()
        maxDurationTimer?.invalidate()
        recorder.stop { _ in }
        phase = .idle
        overlay.hide()
    }

    /// Мікрофон не відкрився або замовк посеред запису — кажемо про це, а не мовчимо
    private func recordingFailed(_ message: String) {
        guard phase == .recording else { return }
        openHistory?.cancelTracking()
        maxDurationTimer?.invalidate()
        hotkey.reset()
        recorder.stop { _ in }
        showFailure(message)
    }

    private func showFailure(_ message: String) {
        Log.dictation.error("Запис не вдався: \(message, privacy: .public)")
        lastError = message
        phase = .idle
        overlay.show(.failed)
        overlay.hide(after: 1.5)
        NSSound.beep()
    }

    private func finishRecording() {
        guard phase == .recording else { return }
        openHistory?.cancelTracking()
        maxDurationTimer?.invalidate()
        editRequested = hotkey.optionHeld || hotkey.editModifierHeld(NSEvent.modifierFlags)
        Log.dictation.info("Завершення запису, ⌥ для редагування: \(self.editRequested, privacy: .public)")
        let duration = Date().timeIntervalSince(recordingStartedAt)
        // Поки дописується хвіст і сесія віддає семпли, нового запису не починаємо
        phase = .transcribing
        DispatchQueue.main.asyncAfter(deadline: .now() + recordingTail) { [self] in
            recorder.stop { [weak self] samples in
                self?.transcribe(samples, duration: duration)
            }
        }
    }

    private func transcribe(_ samples: [Float], duration: TimeInterval) {
        guard duration >= minimumDuration else {
            phase = .idle
            overlay.hide()
            return
        }
        // Справжній мікрофон ніколи не дає рівно нулів — так звучить вимкнений,
        // наприклад вбудований при закритій кришці
        if !samples.isEmpty && !samples.contains(where: { $0 != 0 }) {
            showFailure("Мікрофон передає лише тишу")
            return
        }
        guard Transcriber.rms(samples) >= silenceRMS else {
            phase = .idle
            overlay.hide()
            return
        }
        playSound("Pop")
        overlay.show(.transcribing)

        let prompt = settings.prompt
        let language = dictationLanguage
        let commands = commandsEnabled
        let formatting = profile
        let replacements = settings.replacements
        let options = settings.transcriberOptions
        let seconds = Double(samples.count) / AudioRecorder.sampleRate
        let started = Date()
        let engineName = settings.engine.rawValue
        let modelName = InstalledModel.title(for: (settings.activeModelPath as NSString).lastPathComponent)
        work.async { [weak self, engine] in
            let recognized = engine.transcribe(samples, prompt: prompt, language: language, options: options)
            let reviewLanguage = language == DictationLanguage.bilingual && Bilingual(prompt: prompt).needsReview(recognized)
            let raw = commands ? VoiceCommands.process(recognized) : recognized
            let text = formatting.format(replacements.apply(to: raw))
            let recognizeSeconds = Date().timeIntervalSince(started)
            DispatchQueue.main.async {
                guard let self else { return }
                self.openHistory?.cancelTracking()
                Log.dictation.info("Розпізнано \(seconds, format: .fixed(precision: 1)) с аудіо за \(recognizeSeconds, format: .fixed(precision: 1)) с: \(text.count) символів")
                if commands && !recognized.isEmpty && raw.isEmpty {
                    self.phase = .idle
                    self.overlay.hide()
                    return
                }
                if !raw.isEmpty { self.history.recognized(raw, text: text) }
                if let journalID = self.journalSession.entryID(at: started, hasText: !raw.isEmpty) {
                    let entry = Journal.Entry(
                        id: journalID, date: started, audioSeconds: seconds,
                                              engine: engineName, model: modelName, language: language,
                        recognizeSeconds: recognizeSeconds, recognized: recognized, replaced: text)
                    self.journalEntry = (entry, samples)
                }
                guard !text.isEmpty else {
                    // Сказано щось, а вставити нічого — теж помилка, яку варто бачити в журналі
                    self.saveJournal(inserted: "")
                    self.phase = .idle
                    self.overlay.hide()
                    return
                }
                if reviewLanguage { self.editRequested = true }
                self.deliver(text, raw: raw)
            }
        }
    }

    private func deliver(_ text: String, raw: String) {
        guard editRequested else {
            phase = .idle
            TextInserter.insert(text, contextual: profile.contextual)
            saveJournal(inserted: text)
            overlay.show(.done)
            overlay.hide(after: 0.7)
            return
        }
        editRequested = false
        overlay.hide()
        // Поки вікно відкрите, нового запису не починаємо: журнал і буфер тексту одні
        edit(raw) { [weak self] inserted in
            self?.saveJournal(inserted: inserted)
        }
    }

    /// ⌃⌥H: вікно редагування останнього диктування, результат — в активне поле
    private func editLastDictation() {
        if editPanel.focusEditor() { return }
        guard phase == .idle, let last = history.raw else {
            NSSound.beep()
            return
        }
        profile = settings.profile(for: NSWorkspace.shared.frontmostApplication)
        edit(last) { _ in }
    }

    /// Вікно редагування розпізнаного тексту. Після «Вставити» заміни застосовуються до виправленого тексту,
    /// результат вставляється в програму, що була активна до вікна; `finished` отримує вставлений текст ("" — скасовано).
    private func edit(_ raw: String, finished: @escaping (String) -> Void) {
        phase = .reviewing
        let target = NSWorkspace.shared.frontmostApplication
        editPanel.show(raw, replacements: { [settings] in settings.replacements }) { [weak self] result in
            guard let self else { return }
            guard let result, !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                self.phase = .idle
                finished("")
                return
            }
            for rule in result.rules.reversed() {
                self.settings.addRule(from: rule.from, to: rule.to)
            }
            let inserted = self.profile.format(self.settings.replacements.apply(to: result.text.trimmingCharacters(in: .whitespacesAndNewlines)))
            if result.text != raw, let journalID = self.journalSession.lastID,
                let directory = self.journalSession.recordingDirectory
            {
                self.journal.appendCorrection(id: journalID, text: result.text, in: directory)
            }
            guard !inserted.isEmpty else {
                self.phase = .idle
                finished("")
                return
            }
            self.history.correct(inserted)
            target?.activate()
            // Дати системі повернути фокус у поле, перш ніж вставляти
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                self.phase = .idle
                guard target?.isActive == true else {
                    finished("")
                    self.showFailure("Не вдалося повернутися до програми. Текст є в історії.")
                    return
                }
                TextInserter.insert(inserted, contextual: self.profile.contextual)
                finished(inserted)
                self.overlay.show(.done)
                self.overlay.hide(after: 0.7)
            }
        }
    }

    @objc private func learnCorrections() {
        guard phase == .idle else {
            NSSound.beep()
            return
        }
        let target = NSWorkspace.shared.frontmostApplication
        phase = .reviewing
        guard let pair = TextInserter.correction() else {
            let alert = NSAlert()
            alert.messageText = "Не вдалося визначити виправлену фразу"
            alert.informativeText = "Виділіть виправлений текст останньої вставки та повторіть команду. Деякі редактори не надають доступу до виділення."
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            phase = .idle
            target?.activate()
            return
        }
        let replacements = { [settings] in settings.replacements }
        editPanel.show(pair.original, corrected: pair.corrected, replacements: replacements) { [weak self] result in
            guard let self else { return }
            for rule in (result?.rules ?? []).reversed() { self.settings.addRule(from: rule.from, to: rule.to) }
            self.phase = .idle
            target?.activate()
        }
    }

    private func saveJournal(inserted: String) {
        guard var pending = journalEntry, let directory = journalSession.recordingDirectory else { return }
        journalEntry = nil
        pending.entry.inserted = inserted
        journal.save(pending.entry, samples: pending.samples, in: directory)
    }

    private func playSound(_ name: String) {
        guard settings.playSounds, let sound = NSSound(named: NSSound.Name(name)) else { return }
        sound.volume = 0.4
        sound.play()
    }

    // MARK: - Рядок меню

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.menu = makeStatusMenu()
        updateStatusItem()
    }

    func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        stateMenuItem.isEnabled = false
        menu.addItem(stateMenuItem)
        menu.addItem(.separator())
        let search = menu.addItem(withTitle: "Історія…", action: #selector(searchHistory), keyEquivalent: "")
        search.target = self
        menu.addItem(submenuItem("Записи", historyMenu))
        let replacements = menu.addItem(withTitle: "Заміни…", action: #selector(openReplacements), keyEquivalent: "")
        replacements.target = self
        let learn = NSMenuItem(title: "Запропонувати заміни після правок…", action: #selector(learnCorrections), keyEquivalent: "")
        if correctionsShortcut.available { learn.title += "  ⌃⇧R" }
        learn.target = self
        menu.addItem(learn)
        menu.addItem(.separator())
        menu.addItem(submenuItem("Мікрофон", microphoneMenu))
        menu.addItem(submenuItem("Мова", languageMenu))
        menu.addItem(submenuItem("Клавіша", triggerKeyMenu))
        menu.addItem(.separator())
        updateItem.target = self
        updateItem.isHidden = true
        menu.addItem(updateItem)
        let settingsItem = NSMenuItem(title: "Налаштування…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        menu.addItem(.separator())
        // Видно, яка саме збірка зараз працює
        let versionItem = NSMenuItem(title: "Версія \(Self.version)", action: nil, keyEquivalent: "")
        versionItem.isEnabled = false
        menu.addItem(versionItem)
        menu.addItem(NSMenuItem(title: "Вийти з Holos", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return menu
    }

    /// Підменю збираються щоразу перед показом: мікрофон могли під'єднати чи від'єднати,
    /// а мову чи клавішу — змінити у вікні налаштувань
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem.menu else { return }
        fillHistoryMenu(historyMenu)
        fillMicrophoneMenu()
        fillLanguageMenu()
        fillTriggerKeyMenu()
    }

    private func showHistory() {
        guard openHistory == nil, phase != .reviewing else { return }
        if phase == .idle {
            searchHistory()
            return
        }
        let menu = NSMenu()
        fillHistoryMenu(menu)
        openHistory = menu
        var releaseCheck: Timer?
        if phase == .recording && !handsFree {
            let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
                self?.hotkey.checkReleaseDuringMenu()
            }
            RunLoop.main.add(timer, forMode: .common)
            releaseCheck = timer
        }
        defer {
            releaseCheck?.invalidate()
            openHistory = nil
        }
        menu.popUp(positioning: nil, at: overlay.menuPoint ?? NSEvent.mouseLocation, in: nil)
    }

    @objc private func searchHistory() {
        guard phase == .idle else { return }
        let target = NSWorkspace.shared.frontmostApplication
        let format = settings.profile(for: target)
        phase = .reviewing
        historyPanel.show(history.items) { [weak self] text, insert in
            guard let self else { return }
            target?.activate()
            guard let text, insert else {
                if let text { TextInserter.copy(text) }
                self.phase = .idle
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                self.phase = .idle
                guard target?.isActive == true else {
                    NSSound.beep()
                    return
                }
                TextInserter.insert(format.format(text), contextual: format.contextual)
            }
        }
    }

    private func fillHistoryMenu(_ historyMenu: NSMenu) {
        historyMenu.removeAllItems()
        guard !history.items.isEmpty else {
            let empty = NSMenuItem(title: "Поки що нічого не продиктовано", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            historyMenu.addItem(empty)
            return
        }
        let canInsert = phase == .idle
        let hint = canInsert ? "Клацніть — скопіювати, з ⌥ — вставити" : "Клацніть — скопіювати"
        historyMenu.addItem(.sectionHeader(title: hint))
        for text in history.items.prefix(5) {
            let preview = Self.preview(text)
            let copy = NSMenuItem(title: preview, action: #selector(copyRecord(_:)), keyEquivalent: "")
            copy.keyEquivalentModifierMask = []
            // З затиснутим ⌥ пункт підміняється на «Вставити» — як після диктування, там, де курсор
            let insert = NSMenuItem(title: "Вставити: \(preview)", action: #selector(insertRecord(_:)), keyEquivalent: "")
            insert.keyEquivalentModifierMask = .option
            insert.isAlternate = true
            for item in canInsert ? [copy, insert] : [copy] {
                item.target = self
                item.representedObject = text
                item.toolTip = text
                historyMenu.addItem(item)
            }
        }
        guard canInsert else { return }
        historyMenu.addItem(.separator())
        let search = NSMenuItem(title: "Пошук в історії…", action: #selector(searchHistory), keyEquivalent: "")
        search.target = self
        historyMenu.addItem(search)
        let clear = NSMenuItem(title: "Очистити", action: #selector(clearHistory), keyEquivalent: "")
        clear.target = self
        historyMenu.addItem(clear)
    }

    private func fillMicrophoneMenu() {
        microphoneMenu.removeAllItems()
        let selected = settings.microphoneUID
        let action = #selector(selectMicrophone(_:))
        // Показуємо, який мікрофон реально візьмемо: дротовий раніше за Bluetooth
        let automatic = AudioDevices.resolve(preferredUID: "").map { "Автоматично — \($0.name)" } ?? "Автоматично"
        microphoneMenu.addItem(choice(automatic, "", selected: selected.isEmpty, action: action))
        microphoneMenu.addItem(.separator())
        let devices = AudioDevices.inputs()
        for device in devices {
            microphoneMenu.addItem(choice(device.name, device.uid, selected: device.uid == selected, action: action))
        }
        if !selected.isEmpty && !devices.contains(where: { $0.uid == selected }) {
            let name = settings.microphoneName.isEmpty ? "Вибраний мікрофон" : settings.microphoneName
            let instead = AudioDevices.resolve(preferredUID: selected).map { ", зараз — \($0.name)" } ?? ""
            microphoneMenu.addItem(choice("\(name) (від’єднаний\(instead))", selected, selected: true, action: action))
        }
    }

    private func fillLanguageMenu() {
        languageMenu.removeAllItems()
        let selected = settings.language
        let action = #selector(selectLanguage(_:))
        languageMenu.addItem(choice("Автовизначення", DictationLanguage.auto, selected: selected == DictationLanguage.auto, action: action))
        languageMenu.addItem(.separator())
        var top = DictationLanguage.pinned
        // Вибрану з «Інших мов» теж показуємо тут, щоб одразу було видно, яка зараз
        if let current = DictationLanguage.others.first(where: { $0.code == selected }) { top.append(current) }
        for language in top {
            languageMenu.addItem(choice(language.name, language.code, selected: language.code == selected, action: action))
        }
        languageMenu.addItem(.separator())
        let others = NSMenu()
        for language in DictationLanguage.others {
            others.addItem(choice(language.name, language.code, selected: language.code == selected, action: action))
        }
        languageMenu.addItem(submenuItem("Інші мови", others))
    }

    private func fillTriggerKeyMenu() {
        triggerKeyMenu.removeAllItems()
        for key in TriggerKey.allCases {
            triggerKeyMenu.addItem(choice(key.title, key.rawValue, selected: key == settings.triggerKey, action: #selector(selectTriggerKey(_:))))
        }
        triggerKeyMenu.addItem(.separator())
        let handsFree = NSMenuItem(title: "Двічі натиснути — запис без утримання", action: #selector(toggleHandsFree), keyEquivalent: "")
        handsFree.target = self
        handsFree.state = settings.handsFree ? .on : .off
        triggerKeyMenu.addItem(handsFree)
    }

    private func submenuItem(_ title: String, _ submenu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    private func choice(_ title: String, _ value: String, selected: Bool, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = value
        item.state = selected ? .on : .off
        return item
    }

    /// Початок тексту для меню «Записи»: до `limit` символів, по межі слова, з трикрапкою
    private static func preview(_ text: String, limit: Int = 40) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard line.count > limit else { return line }
        let head = line.prefix(limit)
        // Різати по пробілу, лише якщо від тексту лишається хоча б половина
        let wordEnd = head.lastIndex(of: " ").flatMap { head.distance(from: head.startIndex, to: $0) > limit / 2 ? $0 : nil }
        let cut = wordEnd.map { head[..<$0] } ?? head
        return cut.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) + "…"
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        var symbol: String?  // nil — фірмові смужки, як на іконці застосунку
        let text: String
        var tint: NSColor?

        switch (phase, status.model) {
        case (.recording, _) where handsFree:
            text = "Слухаю без утримання… \(settings.triggerKey.shortTitle) — вставити, Esc — скасувати"; tint = .systemRed
        case (.recording, _):
            text = "Слухаю… Відпустіть \(settings.triggerKey.shortTitle), щоб вставити текст"; tint = .systemRed
        case (.reviewing, _):
            text = "Перегляд диктувань"
        case (.transcribing, _):
            symbol = "ellipsis.circle"; text = "Розпізнаю…"
        case (.idle, .loading):
            symbol = "hourglass"; text = "Завантажую модель…"
        case (.idle, .failed(let message)):
            symbol = "mic.slash"; text = message
        case (.idle, .ready):
            if !status.accessibilityAllowed || !status.microphoneAllowed {
                symbol = "exclamationmark.triangle"; text = "Потрібні дозволи — відкрийте налаштування"
            } else if let problem = files.problem {
                symbol = "exclamationmark.triangle"; text = problem
            } else if let lastError {
                symbol = "mic.slash"; text = "Запис не вдався: \(lastError)"
            } else if !updateItem.isHidden {
                symbol = "arrow.down.circle"
                text = "Готово · Є результат порівняння моделей"
            } else if let notice {
                text = notice
            } else {
                let engineNote = settings.engine == .parakeet ? " · Parakeet" : ""
                text = "Готово — тримайте \(settings.triggerKey.shortTitle) і говоріть · \(DictationLanguage.name(for: settings.language))\(engineNote)"
            }
        }

        let image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: "Holos") } ?? Self.barsIcon
        image.isTemplate = true
        button.image = image
        button.contentTintColor = tint
        stateMenuItem.title = text
    }

    /// Іконка для рядка меню: п'ять смужок звукової хвилі, як на іконці застосунку
    private static let barsIcon: NSImage = {
        let heights: [CGFloat] = [6, 11, 15, 9, 5]
        let width: CGFloat = 2, spacing: CGFloat = 1.6
        let size = NSSize(width: 18, height: 18)
        let total = CGFloat(heights.count) * width + CGFloat(heights.count - 1) * spacing
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setFill()
            for (i, height) in heights.enumerated() {
                let x = (size.width - total) / 2 + CGFloat(i) * (width + spacing)
                let rect = NSRect(x: x, y: (size.height - height) / 2, width: width, height: height)
                NSBezierPath(roundedRect: rect, xRadius: width / 2, yRadius: width / 2).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }()

    @objc private func copyRecord(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        TextInserter.copy(text)
    }

    @objc private func insertRecord(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        // Даємо меню закритися, щоб фокус повернувся в поле, де стоїть курсор
        let format = settings.profile(for: NSWorkspace.shared.frontmostApplication)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            TextInserter.insert(format.format(text), contextual: format.contextual)
        }
    }

    @objc private func clearHistory() {
        TextInserter.forget()
        editPanel.clearMemory()
        history.clear()
        historyMenu.removeAllItems()
    }

    @objc private func toggleHandsFree() {
        settings.handsFree.toggle()
    }

    @objc private func selectMicrophone(_ sender: NSMenuItem) {
        settings.microphoneUID = sender.representedObject as? String ?? ""
    }

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String else { return }
        settings.language = code
    }

    @objc private func selectTriggerKey(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let key = TriggerKey(rawValue: raw) else { return }
        settings.triggerKey = key
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action != #selector(searchHistory) || phase == .idle
    }

    @objc private func openModelUpdates() {
        settingsWindow.show(.recognition)
    }

    @objc private func openReplacements() {
        settingsWindow.show(.replacements)
    }

    @objc private func openSettings() {
        settingsWindow.show()
    }
}

/// Останній оригінал і 30 результатів у меню існують лише в пам’яті.
struct DictationHistory {
    private(set) var raw: String?
    private(set) var items: [String] = []
    private var hasMenuItem = false

    mutating func recognized(_ original: String, text: String) {
        raw = original
        hasMenuItem = !text.isEmpty
        if hasMenuItem {
            items.insert(text, at: 0)
            if items.count > 30 { items.removeLast() }
        }
    }

    mutating func correct(_ text: String) {
        guard let raw else { return }
        if hasMenuItem {
            items[0] = text
        } else {
            recognized(raw, text: text)
        }
    }

    static func matches(_ items: [String], query: String) -> [String] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? items : items.filter { $0.localizedCaseInsensitiveContains(term) }
    }

    mutating func clear() {
        self = DictationHistory()
    }
}
