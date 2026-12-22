import AppKit
import MnemosyneCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Транскрипт, который пользователь загружает: файл или вставленный текст, уже разобранный на реплики.
struct ImportDraft: Identifiable {
    let id = UUID()
    var file: URL?
    var text: String
    var parsed: ParsedTranscript
}

/// Чтение файлов транскриптов: текст, Markdown, субтитры, Word и RTF.
enum ImportFiles {
    static let types: [UTType] = [.plainText, .utf8PlainText, .rtf, UTType("net.daringfireball.markdown"),
                                  UTType(filenameExtension: "md"), UTType(filenameExtension: "vtt"),
                                  UTType(filenameExtension: "srt"), UTType(filenameExtension: "docx"),
                                  UTType("org.openxmlformats.wordprocessingml.document"), UTType("com.microsoft.word.doc")]
        .compactMap { $0 }

    static let richExtensions: Set<String> = ["docx", "doc", "rtf", "rtfd", "odt", "html", "htm"]
    static let textExtensions: Set<String> = ["txt", "text", "md", "markdown", "vtt", "srt", "csv", "log"]
    static let mediaExtensions: Set<String> = ["mp4", "mov", "m4v", "mkv", "webm", "avi", "m4a", "mp3", "wav", "aac", "ogg", "flac", "caf"]
    /// Транскрипт часовой встречи — сотни килобайт; больше 20 МБ — не транскрипт.
    static let maxBytes = 20 * 1024 * 1024

    enum Refusal: Error { case media, notText, tooLarge }

    /// Проверка до чтения: видео или большой файл не тянем в память.
    static func check(_ url: URL) throws {
        let ext = url.pathExtension.lowercased()
        if mediaExtensions.contains(ext) { throw Refusal.media }
        guard ext.isEmpty || textExtensions.contains(ext) || richExtensions.contains(ext) else { throw Refusal.notText }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > maxBytes { throw Refusal.tooLarge }
    }

    /// Текст файла. Word и RTF — через AppKit; обычный текст — UTF-8, потом Windows-1251.
    static func text(of url: URL) throws -> String {
        let ext = url.pathExtension.lowercased()
        if richExtensions.contains(ext) {
            let doc = try NSAttributedString(url: url, options: [:], documentAttributes: nil)
            return doc.string
        }
        let data = try Data(contentsOf: url)
        if let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: .windowsCP1251) { return s }
        if let s = String(data: data, encoding: .utf16) { return s }
        throw CocoaError(.fileReadInapplicableStringEncoding)
    }
}

extension LibraryModel {
    /// Открыть окно загрузки для файла. Файл, в котором не нашлось реплик, — понятная ошибка, а не пустая встреча.
    func beginImport(url: URL) {
        do {
            try ImportFiles.check(url)
            let text = try ImportFiles.text(of: url)
            beginImport(text: text, file: url)
        } catch ImportFiles.Refusal.media {
            showImportError(String(localized: "Видео и аудио пока не загружаются"),
                            String(localized: "Нужен текст встречи: выгрузите транскрипт из сервиса звонков (TXT, DOCX, VTT или SRT) и загрузите его."))
        } catch {
            showImportError(String(localized: "Не удалось прочитать «\(url.lastPathComponent)»"),
                            String(localized: "Подойдёт текстовый файл (TXT, MD), субтитры (VTT, SRT) или документ Word."))
        }
    }

    func beginImport(text: String, file: URL? = nil) {
        let parsed = TranscriptParser.parse(text, fileExtension: file?.pathExtension ?? "txt")
        guard !parsed.lines.isEmpty else {
            showImportError(String(localized: "В тексте не нашлось реплик"),
                            String(localized: "Мунин ищет строки вида «Имя: текст», «[00:01:23] Имя: текст» или «Имя 00:01:23» и текст под ним."))
            return
        }
        importing = ImportModel(draft: ImportDraft(file: file, text: text, parsed: parsed), library: self)
    }

    private func showImportError(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "Понятно"))
        alert.runModal()
    }
}

/// Состояние окна загрузки: название, дата и событие, проект, язык, кто есть кто.
@MainActor
@Observable
final class ImportModel: Identifiable {
    let draft: ImportDraft
    nonisolated let id: UUID
    @ObservationIgnored let library: LibraryModel

    var title: String
    var titleEdited = false
    var startedAt: Date { didSet { if oldValue != startedAt { loadEvents() } } }
    var events: [CalendarEventInfo] = []
    var event: CalendarEventInfo?
    /// Событие подобрано само — показываем, почему.
    var eventAutoMatched = false
    var project: UUID?
    var language: String
    var choices: [String: SpeakerChoice] = [:]
    var ownerAbsent: Bool
    var error: String?

    /// Кандидаты для «Кто это?»: люди из «Людей» и участники события.
    private(set) var candidates: [(name: String, email: String?)] = []
    @ObservationIgnored private let directory: PeopleDirectory
    @ObservationIgnored private let myName: String

    init(draft: ImportDraft, library: LibraryModel) {
        self.draft = draft
        id = draft.id
        self.library = library
        directory = PeopleDirectory.load(root: library.store.root)
        myName = directory.me?.name ?? library.controller.settings.myName
        let p = draft.parsed
        // Даты в файле нет — время неизвестно: ставим «недавно» и событие сами не подбираем.
        // Дата изменения файла — это время скачивания, а не встречи.
        let fallback = Date(timeIntervalSince1970: (Date().addingTimeInterval(-p.duration).timeIntervalSince1970 / 300).rounded(.down) * 300)
        startedAt = p.date ?? fallback
        title = p.title ?? Self.title(from: draft.file)
        project = library.projectFilter
        language = Self.language(of: draft.text, fallback: library.controller.settings.language)
        ownerAbsent = true
        loadEvents()
        if p.date != nil, let best = Self.bestEvent(events, start: startedAt, duration: p.duration, title: title) {
            event = best
            eventAutoMatched = true
            // В файле была только дата — время берём у события.
            if !Self.hasTime(startedAt) { startedAt = best.start }
            if title.isEmpty { title = best.title }
        }
        if title.isEmpty { title = MeetingStore.defaultTitle }
        rebuildCandidates()
        for name in p.speakers { choices[name] = guess(name) }
        ownerAbsent = !choices.values.contains(.me)
    }

    var speakers: [String] { draft.parsed.speakers }

    var stats: String {
        let p = draft.parsed
        var parts: [String] = []
        if p.hasTimes, p.duration > 0 { parts.append(UIFormat.duration(p.duration)) }
        parts.append(plural(p.lines.count, ru: ("реплика", "реплики", "реплик"), en: ("line", "lines")))
        let n = p.speakers.count
        parts.append(plural(n, ru: ("говорящий", "говорящих", "говорящих"), en: ("speaker", "speakers")))
        if !p.hasTimes { parts.append(String(localized: "без времени")) }
        return parts.joined(separator: " · ")
    }

    /// Оценка расхода: вход — транскрипт, около трёх знаков на токен, плюс скилл и ответ.
    var tokenEstimate: String {
        let chars = draft.parsed.lines.reduce(0) { $0 + $1.text.count + 12 }
        let thousands = max(5, Int((Double(chars) / 3 + 12_000) / 1000))
        return String(localized: "Разбор — около \(thousands) тыс. токенов")
    }

    // MARK: - События

    func loadEvents() {
        let cal = Calendar.current
        let day = cal.startOfDay(for: startedAt)
        // События на весь день и многочасовые — это напоминания и дедлайны, а не встречи.
        events = library.controller.calendar.events(from: day, to: day.addingTimeInterval(86400))
            .filter { !$0.isAllDay && $0.end.timeIntervalSince($0.start) <= 8 * 3600 && $0.myStatus != .declined }
            .sorted { $0.start < $1.start }
    }

    func choose(_ e: CalendarEventInfo?) {
        event = e
        eventAutoMatched = false
        if let e {
            startedAt = e.start
            if !titleEdited { title = e.title }
        }
        rebuildCandidates()
        // Имена, которые теперь совпали с участниками события, подтягиваем — ручной выбор не трогаем.
        for name in speakers where choices[name] == .person(name: name, email: nil) { choices[name] = guess(name) }
    }

    /// Событие, которое пересекается с временем встречи сильнее всех; иначе — с тем же названием в этот день.
    static func bestEvent(_ events: [CalendarEventInfo], start: Date, duration: Double, title: String) -> CalendarEventInfo? {
        let end = start.addingTimeInterval(max(duration, 60))
        if hasTime(start) {
            let scored = events.map { e in (e, min(e.end, end).timeIntervalSince(max(e.start, start))) }.filter { $0.1 > 0 }
            if let best = scored.max(by: { $0.1 < $1.1 }) { return best.0 }
        }
        let t = title.lowercased()
        guard !t.isEmpty else { return nil }
        return events.first { e in
            let et = e.title.lowercased()
            return !et.isEmpty && (t.contains(et) || et.contains(t))
        }
    }

    static func hasTime(_ d: Date) -> Bool {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return c.hour != 0 || c.minute != 0
    }

    // MARK: - Говорящие

    private func rebuildCandidates() {
        var list: [(String, String?)] = []
        var seen = Set<String>()
        func add(_ name: String, _ email: String?) {
            let key = name.lowercased()
            guard !name.isEmpty, seen.insert(key).inserted else { return }
            list.append((name, email))
        }
        for p in event?.participants ?? [] where !p.isMe { add(p.displayName, p.email) }
        for r in directory.people where r.isMe != true { add(r.name, r.email) }
        candidates = list
    }

    /// Кем считать имя из файла: я, человек из события или «Людей», как в файле или неизвестно.
    func guess(_ name: String) -> SpeakerChoice {
        let n = name.lowercased().trimmingCharacters(in: .whitespaces)
        if TranscriptImport.isGeneric(name) { return .unknown }
        let me = myName.lowercased()
        if n == "я" || n == "me" || (!me.isEmpty && (n == me || Self.sameName(n, me))) { return .me }
        if let c = candidates.first(where: { $0.name.lowercased() == n }) ?? candidates.first(where: { Self.sameName(n, $0.name.lowercased()) }) {
            return .person(name: c.name, email: c.email)
        }
        return .person(name: name, email: nil)
    }

    /// «Мария С.» ≈ «Мария Смирнова», «Смирнова Мария» ≈ «Мария Смирнова».
    static func sameName(_ a: String, _ b: String) -> Bool {
        let x = a.split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
        let y = b.split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
        guard x.count >= 2, y.count >= 2 else { return false }
        if Set(x) == Set(y) { return true }
        // Имя совпало, фамилия — инициалом.
        return x[0] == y[0] && (y[1].hasPrefix(x[1]) || x[1].hasPrefix(y[1]))
    }

    func set(_ choice: SpeakerChoice, for name: String) {
        // «Это я» — только один говорящий.
        if choice == .me {
            for (k, v) in choices where v == .me && k != name { choices[k] = .person(name: k, email: nil) }
            ownerAbsent = false
        }
        choices[name] = choice
        if !choices.values.contains(.me) { ownerAbsent = true }
    }

    func label(_ choice: SpeakerChoice?) -> String {
        switch choice {
        case .me: String(localized: "Это я")
        case .person(let n, _): n
        case .unknown, nil: String(localized: "Кто это?")
        }
    }

    func note(for name: String) -> String? {
        switch choices[name] {
        case .person(let n, _):
            if event?.participants.contains(where: { $0.displayName.lowercased() == n.lowercased() }) == true { return String(localized: "из события") }
            if directory.people.contains(where: { $0.name.lowercased() == n.lowercased() }) { return String(localized: "из «Людей»") }
            return n == name ? nil : String(localized: "из «Людей»")
        case .unknown: return String(localized: "попадёт в «Люди»")
        default: return nil
        }
    }

    // MARK: - Язык и название

    /// Больше латиницы, чем кириллицы, — английская встреча.
    static func language(of text: String, fallback: String) -> String {
        var latin = 0, cyr = 0
        for u in text.unicodeScalars.prefix(20_000) {
            switch u.value {
            case 0x41...0x5A, 0x61...0x7A: latin += 1
            case 0x400...0x4FF: cyr += 1
            default: break
            }
        }
        if latin > cyr * 2 { return "en" }
        if cyr > 0 { return "ru" }
        return fallback == MeetingLanguage.auto ? "ru" : fallback
    }

    /// «Ретро спринта 50 — транскрипт.txt» → «Ретро спринта 50».
    static func title(from file: URL?) -> String {
        guard let file else { return "" }
        var t = file.deletingPathExtension().lastPathComponent
        for suffix in [" — транскрипт", " - транскрипт", " – транскрипт", "_transcript", " transcript", " (транскрипт)", "транскрипт"] {
            if t.lowercased().hasSuffix(suffix) { t = String(t.dropLast(suffix.count)) }
        }
        t = t.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: CharacterSet(charactersIn: " -–—"))
        return t.lowercased() == "transcript" ? "" : t
    }

    // MARK: - Создание

    func commit() -> Bool {
        // «Меня не было» важнее «Это я»: иначе в разбор уйдёт «Я» и пометка, что меня нет.
        var choices = self.choices
        if ownerAbsent {
            for (k, v) in choices where v == .me { choices[k] = .person(name: k, email: nil) }
        }
        let request = TranscriptImport.Request(
            parsed: draft.parsed, title: title, startedAt: startedAt, event: event, project: project,
            language: language, choices: choices, ownerAbsent: ownerAbsent,
            original: draft.file, pastedText: draft.file == nil ? draft.text : nil)
        do {
            let (id, _) = try TranscriptImport.create(request, store: library.store)
            library.controller.analysis.enqueue(id)
            library.refresh()
            library.openMeeting(id)
            return true
        } catch {
            self.error = String(localized: "Не удалось сохранить встречу: \(error.localizedDescription)")
            return false
        }
    }
}

/// Окно загрузки транскрипта — как диалог названия после записи: заголовок-поле, строки свойств, пилюли.
struct ImportSheet: View {
    let library: LibraryModel
    @State var model: ImportModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var titleFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Загрузка встречи · из транскрипта").font(.system(size: 12)).foregroundStyle(Theme.sec)
            fileRow
            TextField("Название", text: Binding(get: { model.title }, set: { model.title = $0; model.titleEdited = true }))
                .textFieldStyle(.plain)
                .font(.system(size: 20, weight: .semibold))
                .focused($titleFocused)
                .padding(.vertical, 6)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.ink).frame(height: 1) }
            properties
            speakers
            Toggle(isOn: $model.ownerAbsent) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Меня не было на встрече").font(.system(size: 13))
                    Text("Мои задачи — только там, где меня назвали по имени").font(.system(size: 12)).foregroundStyle(Theme.sec)
                }
            }
            .toggleStyle(.checkbox)
            if let error = model.error {
                Text(error).font(.system(size: 12)).foregroundStyle(Theme.red)
            }
            HStack(spacing: 8) {
                Text(model.tokenEstimate).font(.system(size: 12)).foregroundStyle(Theme.sec)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Esc") { dismiss() }
                    .buttonStyle(Pill())
                    .keyboardShortcut(.cancelAction)
                Button("Разобрать") { if model.commit() { dismiss() } }
                    .buttonStyle(Pill(dark: true))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 580, alignment: .leading)
        .clipped()
        .background(Theme.win)
        .foregroundStyle(Theme.ink)
    }

    private var fileRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.text").font(.system(size: 18)).foregroundStyle(Theme.ink)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.draft.file?.lastPathComponent ?? String(localized: "Текст из буфера обмена"))
                    .font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                Text(model.stats).font(.system(size: 12)).foregroundStyle(Theme.sec)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.side))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
    }

    // MARK: - Свойства

    private var properties: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
            GridRow {
                key("Когда")
                DatePicker("", selection: $model.startedAt, displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden().datePickerStyle(.field).fixedSize()
            }
            GridRow(alignment: .firstTextBaseline) {
                key("Событие")
                VStack(alignment: .leading, spacing: 3) {
                    eventMenu
                    if model.eventAutoMatched, model.event != nil {
                        Text("Нашлось в календаре по времени из файла").font(.system(size: 12)).foregroundStyle(Theme.sec)
                    }
                }
            }
            GridRow {
                key("Проект")
                projectMenu
            }
            GridRow {
                key("Язык")
                Menu {
                    Button("Русский") { model.language = "ru" }
                    Button("Английский") { model.language = "en" }
                } label: {
                    capsule("globe", MeetingLanguage.uiTitle(model.language))
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
        }
    }

    private func key(_ s: LocalizedStringKey) -> some View {
        Text(s).font(.system(size: 13)).foregroundStyle(Theme.sec).frame(width: 84, alignment: .leading)
    }

    private func capsule(_ icon: String?, _ text: String, dim: Bool = false) -> some View {
        HStack(spacing: 5) {
            if let icon { Image(systemName: icon).font(.system(size: 11)) }
            // Длинное название события не должно растягивать окно.
            Text(text).lineLimit(1).truncationMode(.tail).frame(maxWidth: 340, alignment: .leading)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Theme.sec)
        }
        .font(.system(size: 12))
        .foregroundStyle(dim ? Theme.sec : Theme.ink)
        .padding(.horizontal, 9).frame(height: 24)
        .overlay(Capsule().strokeBorder(Theme.line))
    }

    private var eventMenu: some View {
        Menu {
            if model.events.isEmpty {
                Text("В этот день событий нет")
            }
            ForEach(model.events) { e in
                Toggle(isOn: Binding(get: { model.event?.id == e.id }, set: { if $0 { model.choose(e) } })) {
                    Text(verbatim: "\(e.title), \(TitleView.time(e.start))–\(TitleView.time(e.end))")
                }
            }
            Divider()
            Toggle("Без события", isOn: Binding(get: { model.event == nil }, set: { if $0 { model.choose(nil) } }))
        } label: {
            capsule("calendar", model.event.map { "\($0.title), \(TitleView.time($0.start))" } ?? String(localized: "Без события"),
                    dim: model.event == nil)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    private var projectMenu: some View {
        Menu {
            ForEach(library.projects) { p in
                Toggle(isOn: Binding(get: { model.project == p.id }, set: { if $0 { model.project = p.id } })) { Text(verbatim: p.name) }
            }
            Toggle("Без проекта", isOn: Binding(get: { model.project == nil }, set: { if $0 { model.project = nil } }))
        } label: {
            capsule("folder", model.project.flatMap { library.projectDirectory.project($0)?.name } ?? String(localized: "Без проекта"),
                    dim: model.project == nil)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    // MARK: - Говорящие

    private var speakers: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Кто говорит — имена из файла").font(.system(size: 12)).foregroundStyle(Theme.sec).padding(.bottom, 2)
            let rows = ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.speakers, id: \.self) { speakerRow($0) }
                }
            }
            if model.speakers.count > 6 { rows.frame(height: 6 * 30) } else { rows.frame(height: CGFloat(model.speakers.count) * 30) }
        }
    }

    private func speakerRow(_ name: String) -> some View {
        HStack(spacing: 8) {
            Text(name).font(.system(size: 13)).foregroundStyle(Theme.sec).lineLimit(1)
                .frame(width: 170, alignment: .leading)
            Image(systemName: "arrow.right").font(.system(size: 10)).foregroundStyle(Theme.sec.opacity(0.6))
            Menu {
                Button("Как в файле: \(name)") { model.set(.person(name: name, email: nil), for: name) }
                Button("Это я") { model.set(.me, for: name) }
                if !model.candidates.isEmpty {
                    Section("Люди") {
                        ForEach(model.candidates, id: \.name) { c in
                            Button { model.set(.person(name: c.name, email: c.email), for: name) } label: { Text(verbatim: c.name) }
                        }
                    }
                }
                Divider()
                Button("Не знаю, кто это") { model.set(.unknown, for: name) }
            } label: {
                HStack(spacing: 6) {
                    if let c = model.choices[name], c != .unknown {
                        Avatar(name: c == .me ? "Я" : model.label(c), size: 20)
                    }
                    Text(model.label(model.choices[name])).lineLimit(1).frame(maxWidth: 220, alignment: .leading)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Theme.sec)
                }
                .font(.system(size: 13))
                .foregroundStyle(model.choices[name] == .unknown ? Theme.sec : Theme.ink)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            if let note = model.note(for: name) {
                Text(note).font(.system(size: 12)).foregroundStyle(Theme.sec).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(height: 24)
    }
}
