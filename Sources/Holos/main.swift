import AppKit

// Агент launchd перевіряє, чи Holos не впав (див. Watchdog). Перш за все інше: цей процес
// ні за яких умов не повинен стати другою копією застосунку.
if Watchdog.isWatchdogProcess {
    exit(Watchdog.check())
}

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--benchmark-model" {
    do {
        let request = try JSONDecoder().decode(ModelBenchmark.self, from: FileHandle.standardInput.readDataToEndOfFile())
        let score = try request.measure(path: CommandLine.arguments[2])
        FileHandle.standardOutput.write(try JSONEncoder().encode(score))
        exit(0)
    } catch {
        FileHandle.standardError.write(Data(error.localizedDescription.utf8))
        exit(1)
    }
}

// Режим перевірки без інтерфейсу:
// Holos --transcribe <аудіофайл> [--engine whisper|parakeet] [--model <шлях>] [--prompt <підказка>]
//       [--language <код|auto>] [--warmup] [--no-fallback]
if let i = CommandLine.arguments.firstIndex(of: "--transcribe"), i + 1 < CommandLine.arguments.count {
    func option(_ name: String) -> String? {
        guard let j = CommandLine.arguments.firstIndex(of: name), j + 1 < CommandLine.arguments.count else { return nil }
        return CommandLine.arguments[j + 1]
    }
    let flags = Set(CommandLine.arguments)
    let engine = SpeechEngineKind(rawValue: option("--engine") ?? "") ?? .whisper
    exit(SelfTest.run(file: CommandLine.arguments[i + 1],
                      engineKind: engine,
                      modelPath: option("--model") ?? (engine == .parakeet ? Settings.defaultParakeetModelPath : Settings.defaultModelPath),
                      prompt: option("--prompt") ?? "",
                      language: option("--language") ?? DictationLanguage.defaultCode,
                      options: Transcriber.Options(noFallback: flags.contains("--no-fallback")),
                      warmUp: flags.contains("--warmup")))
}

// Багато файлів однією моделлю — для замірів на журналі (scripts/journal/evaluate.py):
// Holos --transcribe-batch <список шляхів> [--engine whisper|parakeet] [--model <шлях>] [--prompt <підказка>]
//       [--language <код|auto>] [--no-fallback] [--tune "blankPenalty=1,padSeconds=0.3"]
// --tune — параметри Parakeet (ParakeetEngine.Tuning); у застосунку завжди типові.
if let i = CommandLine.arguments.firstIndex(of: "--transcribe-batch"), i + 1 < CommandLine.arguments.count {
    func option(_ name: String) -> String? {
        guard let j = CommandLine.arguments.firstIndex(of: name), j + 1 < CommandLine.arguments.count else { return nil }
        return CommandLine.arguments[j + 1]
    }
    let engine = SpeechEngineKind(rawValue: option("--engine") ?? "") ?? .whisper
    var tuning = ParakeetEngine.Tuning()
    if let text = option("--tune") {
        guard let parsed = ParakeetEngine.Tuning.parse(text) else {
            FileHandle.standardError.write("Невідомий параметр у --tune: \(text)\n".data(using: .utf8)!)
            exit(1)
        }
        tuning = parsed
    }
    exit(SelfTest.batch(list: CommandLine.arguments[i + 1],
                        engineKind: engine,
                        modelPath: option("--model") ?? (engine == .parakeet ? Settings.defaultParakeetModelPath : Settings.defaultModelPath),
                        prompt: option("--prompt") ?? "",
                        language: option("--language") ?? DictationLanguage.defaultCode,
                        options: Transcriber.Options(noFallback: CommandLine.arguments.contains("--no-fallback")),
                        tuning: tuning))
}

// Заміни й пробіли навколо тексту без розпізнавання:
// Holos --postprocess <текст> [--rules "що > на що"…] [--before <символ>] [--after <символ>]
// Без --rules — заміни з налаштувань.
if let i = CommandLine.arguments.firstIndex(of: "--postprocess"), i + 1 < CommandLine.arguments.count {
    func option(_ name: String) -> String? {
        guard let j = CommandLine.arguments.firstIndex(of: name), j + 1 < CommandLine.arguments.count else { return nil }
        return CommandLine.arguments[j + 1]
    }
    let replacements = option("--rules").map { Replacements(Replacements.parse($0)) } ?? Settings.shared.replacements
    exit(SelfTest.postprocess(CommandLine.arguments[i + 1], replacements: replacements,
                              before: option("--before"), after: option("--after")))
}

// Запис із мікрофона без інтерфейсу: Holos --record <секунди> [--microphone <UID>]
if let i = CommandLine.arguments.firstIndex(of: "--record"), i + 1 < CommandLine.arguments.count,
   let seconds = TimeInterval(CommandLine.arguments[i + 1]) {
    let j = CommandLine.arguments.firstIndex(of: "--microphone")
    let uid = j.flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
    exit(SelfTest.record(seconds: seconds, deviceUID: uid ?? Settings.shared.microphoneUID))
}

// Список мов, які підтримує whisper: Holos --languages
if CommandLine.arguments.contains("--languages") {
    DictationLanguage.all.forEach { print("\($0.code)\t\($0.name)") }
    exit(0)
}

// Знімки вкладок налаштувань у PNG: Holos --render-settings <тека>
if let i = CommandLine.arguments.firstIndex(of: "--render-settings"), i + 1 < CommandLine.arguments.count {
    exit(MainActor.assumeIsolated { SelfTest.renderSettings(to: CommandLine.arguments[i + 1]) })
}

// Кадри анімації в PNG для перевірки: Holos --render-overlay <файл.png>
if let i = CommandLine.arguments.firstIndex(of: "--render-overlay"), i + 1 < CommandLine.arguments.count {
    exit(MainActor.assumeIsolated { SelfTest.renderOverlay(to: CommandLine.arguments[i + 1]) })
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)

// Без рядка меню в застосунку немає меню «Правка», і ⌘C/⌘V/⌘X/⌘A/⌘Z у полях налаштувань не працюють
let mainMenu = NSMenu()
let editItem = NSMenuItem()
mainMenu.addItem(editItem)
let editMenu = NSMenu(title: "Правка")
editMenu.addItem(withTitle: "Скасувати", action: Selector(("undo:")), keyEquivalent: "z")
let redo = editMenu.addItem(withTitle: "Повернути", action: Selector(("redo:")), keyEquivalent: "z")
redo.keyEquivalentModifierMask = [.command, .shift]
editMenu.addItem(.separator())
editMenu.addItem(withTitle: "Вирізати", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
editMenu.addItem(withTitle: "Копіювати", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
editMenu.addItem(withTitle: "Вставити", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
editMenu.addItem(withTitle: "Вибрати все", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
editItem.submenu = editMenu
app.mainMenu = mainMenu
app.run()
