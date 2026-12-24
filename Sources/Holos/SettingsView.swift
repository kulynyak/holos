import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Вкладки вікна налаштувань (див. SettingsWindowController). Кожна — звичайна згрупована форма,
// як у Системних параметрах: пояснення — у підписах під розділами й під перемикачами.
// Показуємо лише те, що стосується вибраного: дозволи — коли їх бракує, налаштування whisper — коли вибрано whisper.


/// Перемикач із поясненням під назвою — як у Системних параметрах
private struct DescribedToggle: View {
    let title: String
    let description: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title)
            Text(description)
        }
        .toggleStyle(.switch)
    }
}

/// Підпис під розділом — дрібний сірий текст ліворуч, як у Системних параметрах
/// (стандартний footer у згрупованій формі на macOS вирівнюється праворуч)
private struct Footnote: View {
    let text: String
    var warning = false

    init(_ text: String, warning: Bool = false) {
        self.text = text
        self.warning = warning
    }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(warning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Багаторядкове поле з підказкою, коли порожнє. TextEditor, а не TextField з axis: .vertical —
/// той у згрупованій формі малює текст жирним.
private struct TextArea: View {
    @Binding var text: String
    let placeholder: String
    let height: CGFloat

    var body: some View {
        TextEditor(text: $text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .frame(height: height)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// Індикатор рівня мікрофона, як у Системних параметрах → Звук
private struct LevelMeter: View {
    /// 0…1, де 1 — 0 дБ
    let level: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule()
                    .fill(color)
                    .frame(width: max(0, geometry.size.width * level))
            }
        }
        .frame(height: 6)
        .animation(.linear(duration: 0.08), value: level)
    }

    /// Мовлення зазвичай −30…−15 дБ — зелена зона; ближче до 0 — ризик перевантаження
    private var color: Color {
        level > 0.9 ? .red : level > 0.8 ? .yellow : .green
    }
}

// MARK: - Загальні

struct GeneralPane: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var status = AppStatus.shared

    var body: some View {
        Form {
            if needsPermissions {
                Section {
                    permissionRow("Мікрофон", allowed: status.microphoneAllowed) {
                        Permissions.requestMicrophone { _ in }
                    }
                    permissionRow("Універсальний доступ", allowed: status.accessibilityAllowed) {
                        Permissions.requestAccessibility()
                        Permissions.openSettings("Privacy_Accessibility")
                    }
                } header: {
                    Text("Потрібні дозволи")
                } footer: {
                    Footnote("Універсальний доступ — щоб чути клавішу в будь-якій програмі й вставляти текст.")
                }
            }

            Section {
                Picker("Клавіша", selection: $settings.triggerKey) {
                    ForEach(TriggerKey.allCases) { Text($0.title).tag($0) }
                }
                DescribedToggle(title: "Запис без утримання",
                                description: "Двічі натисніть клавішу й говоріть; ще раз — вставити, Esc — скасувати.",
                                isOn: $settings.handsFree)
                Picker("Мова", selection: $settings.language) {
                    Text("Автовизначення").tag(DictationLanguage.auto)
                    Divider()
                    ForEach(DictationLanguage.pinned) { Text($0.name).tag($0.code) }
                    Divider()
                    ForEach(DictationLanguage.others) { Text($0.name).tag($0.code) }
                }
                Toggle("Звук на початку й у кінці запису", isOn: $settings.playSounds)
                    .toggleStyle(.switch)
            } header: {
                Text("Диктування")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if settings.triggerKey == .fn {
                        Footnote("Для fn у Системних параметрах → Клавіатура встановіть «Натискання 🌐» на «Нічого не робити».", warning: true)
                    }
                    if settings.language == DictationLanguage.auto {
                        Footnote("На коротких фразах автовизначення може сплутати українську з російською — краще вибрати мову явно.", warning: true)
                    }
                }
            }

            Section {
                LabeledContent("Під час диктування") {
                    Text(settings.triggerKey == .rightOption
                         ? "тримайте лівий ⌥, поки відпускаєте правий ⌥"
                         : "тримайте ⌥, поки відпускаєте \(settings.triggerKey.shortTitle)")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Останній текст") {
                    Text("⌃⌥H").foregroundStyle(.secondary)
                }
            } header: {
                Text("Поправити текст перед вставкою")
            } footer: {
                Footnote("Відкриється вікно з розпізнаним текстом і списком замін, що спрацюють. ↵ — вставити, ⌥↵ — новий рядок, esc — скасувати. Якщо змінено одне слово, його можна додати в заміни.")
            }

            Section {
                Toggle("Запускати під час входу в систему", isOn: $settings.launchAtLogin)
                    .toggleStyle(.switch)
                Toggle("Перезапускати після збою", isOn: $settings.restartAfterCrash)
                    .toggleStyle(.switch)
            } header: {
                Text("Запуск")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if settings.restartAfterCrash && !Watchdog.isInstalledCopy {
                        Footnote("Перезапуск працює лише для копії в /Applications.", warning: true)
                    }
                    Footnote(settings.keepJournal
                             ? "Holos \(AppDelegate.version) · розпізнає на Mac, аудіо нікуди не надсилається, а диктування зберігаються на цьому Mac."
                             : "Holos \(AppDelegate.version) · розпізнає на Mac, аудіо лише в пам’яті й нікуди не надсилається.")
                }
            }
        }
        .formStyle(.grouped)
    }

    private var needsPermissions: Bool {
        !status.microphoneAllowed || !status.accessibilityAllowed
    }

    private func permissionRow(_ title: String, allowed: Bool, request: @escaping () -> Void) -> some View {
        LabeledContent(title) {
            if allowed {
                Label("Надано", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("Надати…", action: request)
            }
        }
    }
}

// MARK: - Мікрофон

struct MicrophonePane: View {
    @ObservedObject private var settings = Settings.shared
    @State private var microphones: [AudioInputDevice] = []
    @State private var automatic: AudioInputDevice?
    @State private var current: AudioInputDevice?
    @StateObject private var tester = MicrophoneTester()

    var body: some View {
        Form {
            Section {
                Picker("Мікрофон", selection: $settings.microphoneUID) {
                    Text(automatic.map { "Автоматично — \($0.name)" } ?? "Автоматично").tag("")
                    Divider()
                    ForEach(microphones) { Text($0.name).tag($0.uid) }
                    if !settings.microphoneUID.isEmpty && !microphones.contains(where: { $0.uid == settings.microphoneUID }) {
                        Text("\(settings.microphoneName.isEmpty ? "Вибраний мікрофон" : settings.microphoneName) (від’єднаний)")
                            .tag(settings.microphoneUID)
                    }
                }
            } footer: {
                Footnote("«Автоматично» і коли вибраний від’єднано: спершу дротовий мікрофон, Bluetooth — в останню чергу.")
            }

            Section {
                LabeledContent("Підсилення") {
                    HStack(spacing: 10) {
                        // Без step: інакше macOS малює 36 поділок; до цілих дБ округлює прив'язка
                        Slider(value: gain, in: Settings.gainRange)
                            .frame(minWidth: 80, idealWidth: 190, maxWidth: 260)
                        Text(Self.format(decibels: gain.wrappedValue))
                            .monospacedDigit()
                            .frame(width: Self.trailingWidth, alignment: .trailing)
                    }
                    .disabled(current == nil)
                }
                LabeledContent("Рівень") {
                    HStack(spacing: 10) {
                        LevelMeter(level: tester.level)
                            .frame(minWidth: 80, idealWidth: 190, maxWidth: 260)
                        Button(tester.isRunning ? "Зупинити" : "Перевірити", action: toggleTest)
                            .fixedSize()
                            .frame(width: Self.trailingWidth, alignment: .trailing)
                    }
                    .disabled(current == nil)
                }
                if tester.isRunning {
                    Label("Говоріть, як під час диктування…", systemImage: "waveform")
                        .foregroundStyle(.secondary)
                } else if let verdict = tester.verdict {
                    Label(verdict.text, systemImage: verdict.isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(verdict.isProblem ? .orange : .green)
                }
            } header: {
                Text("Гучність у Holos")
            } footer: {
                Footnote(gainFootnote)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
        .onDisappear { tester.stop() }
        .onChange(of: settings.microphoneUID) { _, _ in
            tester.stop()
            refresh()
        }
    }

    /// Підсилення для мікрофона, який зараз буде використано
    private var gain: Binding<Double> {
        Binding(
            get: { current.map { settings.gain(for: $0.uid) } ?? 0 },
            set: { raw in
                guard let uid = current?.uid else { return }
                let value = raw.rounded()
                guard value != settings.gain(for: uid) else { return }
                settings.microphoneGains[uid] = value == 0 ? nil : value
                tester.setGain(decibels: value)
            }
        )
    }

    private var gainFootnote: String {
        guard let device = current else { return "Мікрофона немає." }
        var text = "Лише для Holos і «\(device.name)»; системна гучність"
        if let volume = AudioDevices.inputVolume(of: device) {
            text += " (\(Int((volume * 100).rounded())) %)"
        }
        return text + " не змінюється."
    }

    private func toggleTest() {
        if tester.isRunning {
            tester.stop()
        } else {
            tester.start(deviceUID: settings.microphoneUID, gains: settings.microphoneGains)
        }
    }

    /// Однакова ширина праворуч від повзунка й індикатора, щоб вони були одної довжини
    private static let trailingWidth: CGFloat = 96

    static func format(decibels: Double) -> String {
        let value = Int(decibels.rounded())
        return value > 0 ? "+\(value) дБ" : value < 0 ? "−\(-value) дБ" : "0 дБ"
    }

    private func refresh() {
        microphones = AudioDevices.inputs()
        automatic = AudioDevices.resolve(preferredUID: "")
        current = AudioDevices.resolve(preferredUID: settings.microphoneUID)
    }
}

// MARK: - Розпізнавання

struct RecognitionPane: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var status = AppStatus.shared
    @ObservedObject private var updates = ModelUpdates.shared
    @State private var models: [InstalledModel] = []
    @State private var journalCount = 0
    /// Хмара, з якою синхронізується тека журналу; nil — лише цей Mac
    @State private var journalCloud: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Модель") {
                    HStack {
                        Picker("Модель", selection: modelSelection) {
                            Section("Whisper") {
                                ForEach(models.filter { $0.engine == .whisper }) { Text($0.title).tag($0.path) }
                            }
                            Section("Parakeet — експериментально") {
                                ForEach(models.filter { $0.engine == .parakeet }) { Text($0.title).tag($0.path) }
                            }
                            // Модель з іншого місця, вибрана через «Інша…»
                            if !models.contains(where: { $0.path == settings.activeModelPath }) {
                                Text((settings.activeModelPath as NSString).lastPathComponent).tag(settings.activeModelPath)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Button("Інша…", action: chooseModel)
                            .help("Файл ggml-*.bin (whisper) або тека моделі Parakeet з іншого місця")
                    }
                }
                LabeledContent("Стан") { modelStatus }
            } footer: {
                Footnote(isParakeet
                         ? "Parakeet — експериментальний: у ~10 разів швидший, мову визначає сам, підказок не використовує."
                         : "Ще моделі: scripts/download-model.sh turbo чи parakeet-ultra.")
            }

            Section {
                Picker("Перевіряти оновлення", selection: $settings.modelCheckInterval) {
                    ForEach(UpdateInterval.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Пріоритет", selection: $settings.modelPriority) {
                    ForEach(ModelPriority.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Додати до тесту розмічені записи журналу", isOn: $settings.modelUseJournal)
                Picker("Попередні версії моделі", selection: $settings.modelRetention) {
                    ForEach(ModelRetention.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                HStack {
                    if updates.busy {
                        ProgressView().controlSize(.small)
                        if !updates.switching { Button("Скасувати") { updates.cancel() } }
                    } else {
                        Button("Перевірити зараз") { updates.check() }
                        if let date = updates.checked {
                            Text(date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                        }
                    }
                }
                if !updates.message.isEmpty { Text(updates.message).fixedSize(horizontal: false, vertical: true) }
                if !updates.busy && !updates.notice.isEmpty {
                    HStack {
                        if updates.available { Button("Установити…") { updates.confirm() } }
                        Button("Залишити поточну") { updates.decline() }
                    }
                }
                if !updates.backups.isEmpty {
                    Menu("Повернути попередню модель") {
                        ForEach(updates.backups, id: \.self) { url in
                            let folder = url.deletingLastPathComponent()
                            let date = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                            Button(date?.formatted(date: .abbreviated, time: .standard) ?? folder.lastPathComponent) {
                                updates.confirm(backup: url)
                            }
                        }
                    }.disabled(updates.busy)
                }
            } header: {
                Text("Оновлення моделей")
            } footer: {
                Footnote("Holos перевіряє вибрану модель на Hugging Face і завантажує зміни для тесту (іноді понад 1 ГБ). Записи залишаються на Mac. Установлення — лише після вашого підтвердження.")
            }
            .onAppear { updates.refreshBackups() }

            Section {
                TextArea(text: $settings.prompt, placeholder: "RAID, NVMe, commit, push, GitHub", height: 54)
            } header: {
                Text(isParakeet ? "Словник термінів" : "Підказка й словник термінів")
            } footer: {
                Footnote("""
                    Впишіть терміни через кому або з нового рядка. Наприклад, RAID, NVMe, commit, push.
                    У режимі «Українська + англійська» Holos пропускає ці слова латиницею під час перевірки мови.
                    \(isParakeet ? "В інших режимах Parakeet словник не використовує." : "Whisper також використовує список як підказку для написання.")
                    Щоб автоматично виправляти «пуш» на «push», додайте правило в меню «Заміни…».
                    """)
            }

            Section {
                DescribedToggle(title: "Прогрівати модель після запуску",
                                description: "Перше диктування після оновлення чи перезавантаження Mac не чекає на підготовку моделі.",
                                isOn: $settings.warmUpModel)
                if !isParakeet {
                    DescribedToggle(title: "Без повторних спроб",
                                    description: "Відповідь завжди швидка, але на поганому звуці текст може бути гіршим.",
                                    isOn: $settings.noFallback)
                }
            } header: {
                Text("Швидкість")
            }

            Section {
                DescribedToggle(title: "Зберігати диктування на цьому Mac",
                                description: "Holos записує на диск аудіо й текст кожного диктування — до і після замін, щоб знайти, які слова розпізнаються не так.",
                                isOn: $settings.keepJournal)
                if settings.keepJournal {
                    LabeledContent("Тека") {
                        HStack {
                            Text((settings.journalPath as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(.secondary)
                                .help(settings.journalPath)
                            Button("Змінити…", action: chooseJournalFolder)
                        }
                    }
                    LabeledContent("Записів: \(journalCount)") {
                        Button("Показати в Finder", action: showJournal)
                    }
                }
            } footer: {
                if showsCloudWarning, let journalCloud {
                    Footnote("Тека синхронізується з \(journalCloud): аудіо й тексти диктувань потраплять у хмару. Щоб вони лишалися лише на цьому Mac, виберіть іншу теку.", warning: true)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            models = InstalledModel.scan()
            refreshJournal()
        }
        .onChange(of: settings.journalPath) { _, _ in refreshJournal() }
    }

    private func refreshJournal() {
        journalCount = Journal.count(in: settings.journalDirectory)
        journalCloud = Journal.cloudService(for: settings.journalDirectory)
    }

    private var showsCloudWarning: Bool { settings.keepJournal && journalCloud != nil }

    private func chooseJournalFolder() {
        let panel = NSOpenPanel()
        panel.title = "Тека для журналу диктувань"
        panel.prompt = "Вибрати"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = settings.journalDirectory.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.journalPath = url.path
    }

    private func showJournal() {
        try? FileManager.default.createDirectory(at: settings.journalDirectory, withIntermediateDirectories: true,
                                                 attributes: Journal.ownerOnlyDirectory)
        NSWorkspace.shared.open(settings.journalDirectory)
    }

    private var isParakeet: Bool { settings.engine == .parakeet }

    /// Вибір моделі сам перемикає рушій: окремого перемикача рушія немає
    private var modelSelection: Binding<String> {
        Binding(
            get: { settings.activeModelPath },
            set: { path in
                guard let model = models.first(where: { $0.path == path }) else { return }
                settings.use(model.path, engine: model.engine)
            }
        )
    }

    @ViewBuilder
    private var modelStatus: some View {
        switch status.model {
        case .loading:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Завантажується…") }
        case .ready(let seconds):
            Label(String(format: "Готова (завантажено за %.1f с)", seconds), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .lineLimit(3)
        }
    }

    private func chooseModel() {
        let panel = NSOpenPanel()
        panel.title = "Виберіть файл ggml-*.bin (whisper) або теку моделі Parakeet"
        panel.directoryURL = Settings.modelsDirectory
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: "bin") ?? .data, .folder]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if ParakeetEngine.isModelDirectory(url.path) {
            settings.use(url.path, engine: .parakeet)
        } else if url.pathExtension == "bin" {
            settings.use(url.path, engine: .whisper)
        }
        models = InstalledModel.scan()
    }
}

// MARK: - Заміни

/// Таблиця замін, як «Заміна тексту» в налаштуваннях клавіатури macOS
struct ReplacementsPane: View {
    @ObservedObject private var settings = Settings.shared
    @State private var selection = Set<ReplacementRule.ID>()
    @State private var sample = ""
    /// Сортування за колонкою (клік по заголовку). Заміни діють зверху вниз, тож воно змінює й порядок застосування.
    @State private var sortOrder: [KeyPathComparator<ReplacementRule>] = []

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    contents(proxy: proxy)
                        .frame(minHeight: geometry.size.height, alignment: .top)
                }
            }
        }
    }

    private func contents(proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Table(settings.replacementRules, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Модель пише", value: \.from) { rule in
                    TextField("", text: binding(rule.id, \.from), prompt: Text("пі ейч пі шторм"))
                }
                TableColumn("Замінити на", value: \.to) { rule in
                    TextField("", text: binding(rule.id, \.to), prompt: Text("прибрати"))
                }
            }
            .tableStyle(.bordered(alternatesRowBackgrounds: true))
            .onChange(of: sortOrder) { _, order in
                settings.replacementRules.sort(using: order)
            }
            .frame(minHeight: 240, maxHeight: .infinity)
            .overlay {
                if settings.replacementRules.isEmpty {
                    Text("Замін поки немає — натисніть +")
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 12) {
                Button { add(scrollingWith: proxy) } label: { Image(systemName: "plus") }
                    .help("Додати заміну")
                Button(action: removeSelected) { Image(systemName: "minus") }
                    .help("Видалити вибрані")
                    .disabled(selection.isEmpty)
                Spacer()
                Button("Показати файл замін") {
                    NSWorkspace.shared.activateFileViewerSelecting([SettingsFiles.defaultDirectory.appendingPathComponent("replacements.json")])
                }
            }
            .buttonStyle(.borderless)
            HStack {
                Button("Експорт…", action: exportRules)
                    .disabled(settings.replacementRules.isEmpty)
                    .help("Зберегти копію списку у файл")
                Button("Імпорт…") { readRules(replacing: true) }
                    .help("Замінити весь список після підтвердження")
                Button("Додати…") { readRules(replacing: false) }
                    .help("Додати з файла лише нові фрази")
            }
            if hasDuplicates {
                HStack {
                    Footnote("Є повтори в колонці «Модель пише»: діє лише перша заміна з такою фразою.", warning: true)
                    Button("Прибрати повтори", action: removeDuplicates)
                }
            }
            Footnote("Holos замінює ці фрази в уже розпізнаному тексті. Регістр не важить, лише цілі слова; «*» — будь-яке закінчення («страйп*» — і «страйпі», і «страйпом»); порожнє «Замінити на» прибирає фразу.")

            Divider().padding(.vertical, 6)

            // Рядок «Вставиться» є завжди, щоб вікно не стрибало з першою літерою
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Text("Перевірити")
                    TextField("", text: $sample, prompt: Text("відкрий пі ейч пі шторм"))
                }
                GridRow {
                    Text("Вставиться")
                    // Не більше трьох рядків: інакше вікно росте з кожним рядком довгого тексту
                    Text(sample.isEmpty ? "—" : preview)
                        .lineLimit(3)
                        .truncationMode(.middle)
                        .help(preview)
                        .textSelection(.enabled)
                        .foregroundStyle(sample.isEmpty ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(20)
    }

    private func message(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }

    private func exportRules() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Holos-replacements.json"
        panel.prompt = "Експортувати"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try ReplacementFile.encode(settings.replacementRules)
            try data.write(to: url.resolvingSymlinksInPath(), options: .atomic)
        } catch {
            message("Не вдалося експортувати заміни", "Перевірте, чи всі фрази заповнено й чи можна записати файл у цю теку.")
        }
    }

    private func readRules(replacing: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.prompt = replacing ? "Імпортувати" : "Додати"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let incoming: [ReplacementRule]
        do {
            incoming = try ReplacementFile.decode(Data(contentsOf: url))
        } catch {
            message("Не вдалося прочитати заміни", "Виберіть непорожній файл замін Holos із полями from і to. Список не змінено.")
            return
        }

        let current = settings.replacementRules
        if replacing {
            let alert = NSAlert()
            alert.messageText = "Замінити весь список?"
            alert.informativeText = "Поточних правил: \(current.count). У файлі: \(incoming.count). Щоб залишити свої правила, скасуйте імпорт і виберіть «Додати…»."
            alert.addButton(withTitle: "Скасувати")
            alert.addButton(withTitle: "Замінити").hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            guard settings.replacementRules == current else {
                message("Список змінився", "Повторіть імпорт, щоб підтвердити заміну актуального списку.")
                return
            }
            selection = []
            settings.replacementRules = incoming
        } else {
            let added = ReplacementFile.additions(incoming, to: current)
            if !added.isEmpty { settings.replacementRules.append(contentsOf: added) }
            message("Додано правил: \(added.count)", "Пропущено повторів: \(incoming.count - added.count). Ваші правила збережено.")
        }
    }

    private var preview: String {
        let result = settings.replacements.apply(to: sample)
        return result.isEmpty ? "(нічого — усе прибрано)" : result
    }

    /// Нова заміна — внизу, і таблиця прокручується до неї. Одразу scrollTo не діє:
    /// рядка в таблиці ще немає, тож чекаємо, поки вона оновиться.
    private func add(scrollingWith proxy: ScrollViewProxy) {
        let rule = ReplacementRule(from: "", to: "")
        settings.replacementRules.append(rule)
        selection = [rule.id]
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            withAnimation { proxy.scrollTo(rule.id, anchor: .bottom) }
        }
    }

    private var hasDuplicates: Bool {
        var seen = Set<String>()
        return settings.replacementRules.contains { rule in
            let key = ReplacementFile.normalized(rule)
            return !key.isEmpty && !seen.insert(key).inserted
        }
    }

    /// Лишає першу заміну з кожної фрази
    private func removeDuplicates() {
        var seen = Set<String>()
        settings.replacementRules.removeAll { rule in
            let key = ReplacementFile.normalized(rule)
            return !key.isEmpty && !seen.insert(key).inserted
        }
        selection = []
    }

    private func removeSelected() {
        settings.replacementRules.removeAll { selection.contains($0.id) }
        selection = []
    }

    /// Прив'язка до поля правила за id: Table віддає рядки за значенням
    private func binding(_ id: ReplacementRule.ID, _ field: WritableKeyPath<ReplacementRule, String>) -> Binding<String> {
        Binding(
            get: { settings.replacementRules.first { $0.id == id }?[keyPath: field] ?? "" },
            set: { value in
                guard let index = settings.replacementRules.firstIndex(where: { $0.id == id }) else { return }
                settings.replacementRules[index][keyPath: field] = value
            }
        )
    }
}

struct WorkflowPane: View {
    @ObservedObject private var settings = Settings.shared
    @State private var selected = ""
    @State private var apps: [String: String] = [:]

    private var profile: Binding<AppProfile> {
        Binding(
            get: { settings.profiles[selected] ?? AppProfile() },
            set: { settings.profiles[selected] = $0 })
    }

    var body: some View {
        Form {
            Section("Індикатор") {
                Picker("Розташування", selection: $settings.overlayPosition) {
                    ForEach(OverlayPosition.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                DescribedToggle(
                    title: "Чернетка під час запису",
                    description: "Останні 8 секунд мовлення. Додатково навантажує Mac.",
                    isOn: $settings.livePreview)
            }
            Section("Керування") {
                DescribedToggle(
                    title: "Голосові команди",
                    description: "Скажіть «Голос, новий абзац», «Голос, видали останнє слово» або «Голос, скасувати». Діє лише на поточне диктування.",
                    isOn: $settings.voiceCommands)
                LabeledContent("Пошук в історії", value: "⌃⇧H")
                LabeledContent("Запропонувати заміни після правок", value: "⌃⇧R")
            }
            Section {
                Picker("Програма", selection: $selected) {
                    Text("Вибрати програму…").tag("")
                    ForEach(apps.keys.sorted { (apps[$0] ?? "") < (apps[$1] ?? "") }, id: \.self) { id in
                        Text(apps[id] ?? id).tag(id)
                    }
                }
                if !selected.isEmpty {
                    Picker("Мова", selection: profile.language) {
                        Text("Як у загальних налаштуваннях").tag("")
                        Text("Автовизначення").tag(DictationLanguage.auto)
                        ForEach(DictationLanguage.all) { Text($0.name).tag($0.code) }
                    }
                    Toggle("Добирати регістр і пробіли за контекстом", isOn: profile.contextual)
                    Toggle("Прибирати крапку в кінці", isOn: profile.removeFinalPeriod)
                    Button("Повернути загальні налаштування") { settings.profiles.removeValue(forKey: selected) }
                        .disabled(settings.profiles[selected] == nil)
                }
            } header: {
                Text("Окремо для програми")
            } footer: {
                Footnote("Виберіть запущену програму. Налаштування застосуються на початку наступного диктування.")
            }
        }
        .formStyle(.grouped)
        .onAppear { refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in refresh() }
    }

    private func refresh() {
        var names = settings.profiles.keys.reduce(into: [String: String]()) { $0[$1] = $1 }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let id = app.bundleIdentifier { names[id] = app.localizedName ?? id }
        }
        apps = names
    }
}
