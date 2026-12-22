import AppKit
import MnemosyneCore
import SwiftUI
import UniformTypeIdentifiers

/// Каталог встреч: «Встречи» в сайдбаре (или проект). Поиск, фильтры, группы по датам.
/// Щелчок по встрече открывает карточку, «Назад» возвращает сюда с тем же поиском и фильтрами.
struct CatalogView: View {
    @Bindable var library: LibraryModel
    @FocusState private var searchFocused: Bool
    @State private var dropTargeted = false

    static let column: CGFloat = 880

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button { library.importMenuOpen.toggle() } label: {
                    Label("Загрузить встречу", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(Pill())
                .help("Прошедшая встреча без записи: TXT, MD, DOCX, VTT, SRT или текст из буфера")
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 4)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    searchField.padding(.top, 18)
                    filters.padding(.top, 12)
                    list.padding(.top, 6)
                }
                .frame(maxWidth: Self.column, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
        }
        .overlay(alignment: .topTrailing) {
            if library.importMenuOpen {
                ZStack(alignment: .topTrailing) {
                    // Щелчок мимо карточки закрывает её, как обычное меню.
                    Color.black.opacity(0.001).onTapGesture { library.importMenuOpen = false }
                    ImportMenu(library: library) { library.importMenuOpen = false }
                        .padding(.top, 54).padding(.trailing, 20)
                }
            }
        }
        .overlay { if dropTargeted { dropOverlay } }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in library.beginImport(url: url) }
            }
            return true
        }
        .onChange(of: library.searchFocusRequest) { _, _ in searchFocused = true }
        .onAppear { if library.searchFocusRequest > 0 { searchFocused = true } }
    }

    // MARK: - Шапка

    private var title: String {
        library.projectFilter.flatMap { library.projectDirectory.project($0)?.name } ?? String(localized: "Встречи")
    }

    private var header: some View {
        let scope = library.projectFilter == nil ? library.items : library.items.filter { $0.meta.project == library.projectFilter }
        let total = scope.compactMap(\.meta.durationSeconds).reduce(0, +)
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            if library.projectFilter != nil {
                Image(systemName: "folder").font(.system(size: 22)).foregroundStyle(Theme.sec)
            }
            Text(title).font(.system(size: 30, weight: .bold)).tracking(-0.6).lineLimit(1)
            if !scope.isEmpty {
                Text(Self.summary(count: scope.count, seconds: total)).font(.system(size: 13)).foregroundStyle(Theme.sec)
            }
            Spacer(minLength: 0)
        }
    }

    /// «48 встреч · 36 ч»
    static func summary(count: Int, seconds: Double) -> String {
        let meetings = plural(count, ru: ("встреча", "встречи", "встреч"), en: ("meeting", "meetings"))
        let hours = Int((seconds / 3600).rounded())
        guard seconds >= 1800 else { return meetings }
        return meetings + " · " + (hours >= 1 ? (UILanguage.isEnglish ? "\(hours) h" : "\(hours) ч") : UIFormat.duration(seconds))
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(Theme.sec)
            TextField(library.projectFilter == nil ? String(localized: "Поиск по названию, людям и тексту встреч")
                                                   : String(localized: "Поиск в «\(title)»"),
                      text: $library.query)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($searchFocused)
                .onExitCommand { library.query = "" }
            if library.query.isEmpty {
                Text("⇧⌘F").font(.system(size: 12)).foregroundStyle(Theme.sec)
            } else {
                Button { library.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.sec) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Очистить поиск")
            }
        }
        .padding(.horizontal, 12).frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 9).fill(Theme.hover))
    }

    // MARK: - Фильтры

    private var filters: some View {
        FlowLayout(spacing: 6) {
            if !library.tagDirectory.tags.isEmpty {
                chip(nil)
                ForEach(library.tagDirectory.tags) { chip($0) }
                Rectangle().fill(Theme.line).frame(width: 1, height: 16).padding(.horizontal, 6)
            }
            if library.projectFilter == nil, !library.projects.isEmpty { projectMenu }
            if !library.peopleChoices.isEmpty { peopleMenu }
            periodMenu
            if library.hasFilters {
                Button("Сбросить") { library.resetFilters() }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.sec).underline()
                    .padding(.leading, 4)
            }
        }
    }

    private func chip(_ tag: MeetingTag?) -> some View {
        let on = tag.map { library.tagFilter.contains($0.id) } ?? library.tagFilter.isEmpty
        return Button {
            if let tag { library.toggleFilter(tag.id) } else { library.tagFilter = [] }
        } label: {
            HStack(spacing: 6) {
                if let tag { TagDot(color: tag.color) }
                Text(tag?.name ?? String(localized: "Все")).font(.system(size: 12, weight: on ? .semibold : .regular))
            }
            .foregroundStyle(on ? Theme.ink : Theme.sec)
            .padding(.horizontal, 10).frame(height: 26)
            .background(Capsule().fill(on ? Theme.hover : .clear))
            .overlay(Capsule().strokeBorder(Theme.line))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func menuLabel(_ icon: String?, _ text: String, active: Bool) -> some View {
        HStack(spacing: 5) {
            if let icon { Image(systemName: icon).font(.system(size: 11)) }
            Text(text).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Theme.sec)
        }
        .font(.system(size: 12, weight: active ? .semibold : .regular))
        .foregroundStyle(active ? Theme.ink : Theme.sec)
        .padding(.horizontal, 10).frame(height: 26)
        .background(Capsule().fill(active ? Theme.hover : .clear))
        .overlay(Capsule().strokeBorder(Theme.line))
    }

    private var projectMenu: some View {
        Menu {
            Button("Любой проект") { library.projectFilter = nil }
            Divider()
            ForEach(library.projects) { p in Button { library.projectFilter = p.id } label: { Text(verbatim: p.name) } }
        } label: {
            menuLabel("folder", String(localized: "Любой проект"), active: false)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    private var peopleMenu: some View {
        Menu {
            Button("Все люди") { library.personFilter = nil }
            Divider()
            ForEach(library.peopleChoices.prefix(30), id: \.self) { n in
                Toggle(isOn: Binding(get: { library.personFilter == n }, set: { library.personFilter = $0 ? n : nil })) { Text(verbatim: n) }
            }
        } label: {
            menuLabel("person", library.personFilter ?? String(localized: "Все люди"), active: library.personFilter != nil)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    private var periodMenu: some View {
        Menu {
            ForEach(LibraryModel.Period.allCases) { p in
                Toggle(p.title, isOn: Binding(get: { library.period == p }, set: { if $0 { library.period = p } }))
            }
        } label: {
            menuLabel("calendar", library.period.title, active: library.period != .all)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    // MARK: - Список

    @ViewBuilder private var list: some View {
        let groups = library.groups
        if groups.isEmpty {
            empty.padding(.top, 40)
        } else {
            if library.hits != nil {
                let n = groups.map(\.items.count).reduce(0, +)
                Text(Self.found(n)).font(.system(size: 13)).foregroundStyle(Theme.sec).padding(.top, 12)
            }
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(groups, id: \.title) { group in
                    Text(group.title).font(.system(size: 12)).foregroundStyle(Theme.sec)
                        .padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 6)
                    ForEach(group.items) { item in
                        CatalogRow(library: library, item: item,
                                   snippet: library.hits != nil && !SearchIndex.titleMatches(query: library.query, title: item.meta.title)
                                       ? library.snippet(for: item.id) : nil)
                    }
                }
            }
        }
    }

    static func found(_ n: Int) -> String {
        plural(n, ru: ("встреча", "встречи", "встреч"), en: ("meeting", "meetings"))
    }

    @ViewBuilder private var empty: some View {
        VStack(alignment: .leading, spacing: 8) {
            if library.items.isEmpty {
                Text("Встреч пока нет").font(.system(size: 17, weight: .semibold))
                Text("Нажмите «Записать» или ⌃⌥⌘R. Прошедшую встречу можно загрузить из транскрипта.")
                    .font(.system(size: 13)).foregroundStyle(Theme.sec)
            } else if library.projectFilter != nil, library.query.isEmpty, !library.hasFilters {
                Text("В проекте пока нет встреч").font(.system(size: 17, weight: .semibold))
                Text("Новая запись попадёт сюда, а старую можно перенести из её карточки.")
                    .font(.system(size: 13)).foregroundStyle(Theme.sec)
            } else {
                Text("Ничего не нашлось").font(.system(size: 17, weight: .semibold))
                Text(library.query.isEmpty ? "Нет встреч с такими фильтрами." : "Измените запрос или сбросьте фильтры.")
                    .font(.system(size: 13)).foregroundStyle(Theme.sec)
                if library.hasFilters {
                    Button("Сбросить фильтры") { library.resetFilters() }.buttonStyle(Pill()).padding(.top, 6)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
    }

    private var dropOverlay: some View {
        RoundedRectangle(cornerRadius: 14)
            .strokeBorder(Theme.sec.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.win.opacity(0.85)))
            .overlay {
                VStack(spacing: 6) {
                    Image(systemName: "doc.text").font(.system(size: 26)).foregroundStyle(Theme.sec)
                    Text("Отпустите, чтобы загрузить транскрипт").font(.system(size: 15, weight: .semibold))
                    Text("TXT, MD, DOCX, VTT или SRT").font(.system(size: 13)).foregroundStyle(Theme.sec)
                }
            }
            .padding(16)
            .allowsHitTesting(false)
    }
}

/// Строка каталога: название и статус, люди, проект, теги.
struct CatalogRow: View {
    let library: LibraryModel
    let item: LibraryModel.Item
    /// Найденный фрагмент текста с «[совпадением]».
    var snippet: String?

    var body: some View {
        Button { library.openMeeting(item.id) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.meta.title)
                            .font(.system(size: 14))
                            .foregroundStyle(item.meta.title == MeetingStore.defaultTitle ? Theme.sec : Theme.ink)
                            .lineLimit(1)
                        status
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    people.frame(width: 110, alignment: .leading)
                    project.frame(width: 150, alignment: .leading)
                    HStack(spacing: 4) {
                        ForEach(library.tags(of: item)) { TagDot(color: $0.color, size: 7).help($0.name) }
                    }
                    .frame(width: 44, alignment: .trailing)
                }
                if let snippet {
                    Text(Self.highlighted(snippet)).font(.system(size: 13)).foregroundStyle(Theme.ink.opacity(0.8))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .hoverHighlight()
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.folder]) }
            Divider()
            Button("Удалить встречу…", role: .destructive) { library.confirmDelete(item.id) }
                .disabled(item.meta.status == .recording)
        }
    }

    private var status: some View {
        HStack(spacing: 6) {
            if ProcessingStage.of(item.meta, controller: library.controller) != nil {
                ProgressView().controlSize(.mini)
            }
            if item.meta.source != nil {
                Image(systemName: "doc.text").font(.system(size: 11)).foregroundStyle(Theme.sec)
                    .help("Загружено из транскрипта")
            }
            Text(Self.detail(item, library: library))
                .font(.system(size: 12))
                .foregroundStyle(item.meta.status == .failed ? Theme.red : Theme.sec)
                .lineLimit(1)
        }
    }

    private var people: some View {
        let names = Self.people(item.meta)
        return HStack(spacing: -6) {
            ForEach(Array(names.prefix(3).enumerated()), id: \.offset) { _, n in Avatar(name: n, size: 22) }
            if names.count > 3 {
                Text("+\(names.count - 3)").font(.system(size: 12)).foregroundStyle(Theme.sec).padding(.leading, 12)
            }
        }
    }

    private var project: some View {
        HStack(spacing: 6) {
            if let p = library.project(of: item.meta) {
                Image(systemName: "folder").font(.system(size: 11))
                Text(p.name).lineLimit(1)
            } else {
                Text("—").foregroundStyle(Theme.sec.opacity(0.6))
            }
        }
        .font(.system(size: 12)).foregroundStyle(Theme.sec)
    }

    /// Я (если был) и участники события.
    static func people(_ m: MeetingMeta) -> [String] {
        let me = m.source?.ownerAbsent == true ? [] : [String(localized: "Я")]
        return me + LibraryModel.names(m)
    }

    /// Фрагмент поиска: «[совпадение]» — жирным.
    static func highlighted(_ snippet: String) -> AttributedString {
        var result = AttributedString()
        var bold = false
        for part in snippet.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "[" || $0 == "]" }) {
            var a = AttributedString(String(part))
            if bold {
                a.font = .system(size: 13, weight: .semibold)
                a.backgroundColor = Color(red: 0.95, green: 0.9, blue: 0.72).opacity(0.7)
            }
            result += a
            bold.toggle()
        }
        return result
    }

    /// «14:31 · 44 мин», «Чт · 30 мин», «3 дек. · 47 мин», «разбирается», «ошибка анализа».
    static func detail(_ item: LibraryModel.Item, library: LibraryModel) -> String {
        let m = item.meta
        if let label = ProcessingStage.listLabel(m, controller: library.controller) { return label }
        switch m.status {
        case .recording: return String(localized: "идёт запись")
        case .failed: return m.steps?["analyze"]?.status == .failed ? String(localized: "ошибка анализа") : String(localized: "ошибка обработки")
        case .transcribed where library.controller.analysis.isQueued(m.id):
            return m.steps?["analyze"]?.status == .queuedLimit ? String(localized: "ждёт лимита") : String(localized: "ждёт анализа")
        default: break
        }
        let cal = Calendar.current
        let locale = UILanguage.locale
        let when: String
        if cal.isDateInToday(m.startedAt) { when = m.startedAt.formatted(.dateTime.hour().minute().locale(locale)) }
        else if let d = cal.dateComponents([.day], from: m.startedAt, to: Date()).day, d < 7 {
            when = m.startedAt.formatted(.dateTime.weekday(.abbreviated).locale(locale)).capitalizedFirst
        } else if cal.isDate(m.startedAt, equalTo: Date(), toGranularity: .year) {
            when = m.startedAt.formatted(.dateTime.day().month(.abbreviated).locale(locale))
        } else {
            when = m.startedAt.formatted(.dateTime.day().month(.abbreviated).year().locale(locale))
        }
        var parts = [when]
        if let d = m.durationSeconds { parts.append(UIFormat.duration(d)) }
        if m.source != nil { parts.append(String(localized: "из транскрипта")) }
        return parts.joined(separator: " · ")
    }
}

/// Карточка «Загрузить встречу», как в макете: пункты с иконкой и подписью, ниже — подсказка про перетаскивание.
struct ImportMenu: View {
    let library: LibraryModel
    let close: () -> Void

    var body: some View {
        let clipboard = NSPasteboard.general.string(forType: .string)?.isEmpty == false
        VStack(alignment: .leading, spacing: 1) {
            item("doc.text", String(localized: "Транскрипт из файла…"), String(localized: "TXT, MD, DOCX, VTT или SRT")) { pickFile() }
            item("doc.on.clipboard", String(localized: "Транскрипт из буфера"),
                 clipboard ? String(localized: "Текст встречи, скопированный из звонка") : String(localized: "В буфере нет текста"),
                 enabled: clipboard) { paste() }
            item("play.rectangle", String(localized: "Аудио или видео…"), String(localized: "Скоро — пока только транскрипт"), enabled: false) {}
            Rectangle().fill(Theme.line).frame(height: 1).padding(.horizontal, 4).padding(.vertical, 5)
            Text("Файл можно перетащить прямо в окно.")
                .font(.system(size: 11)).foregroundStyle(Theme.sec)
                .padding(.horizontal, 8).padding(.top, 2).padding(.bottom, 6)
        }
        .padding(6)
        .frame(width: 300, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.win))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.16), radius: 16, y: 8)
        .background(Button("") { close() }.keyboardShortcut(.cancelAction).opacity(0))
    }

    private func item(_ icon: String, _ title: String, _ subtitle: String, enabled: Bool = true,
                      action: @escaping () -> Void) -> some View {
        Button {
            close()
            action()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 14)).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13))
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(Theme.sec)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(enabled ? Theme.ink : Theme.sec)
            .padding(.horizontal, 8).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .hoverHighlight(radius: 6)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Транскрипт встречи")
        panel.prompt = String(localized: "Загрузить")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ImportFiles.types
        guard panel.runModal() == .OK, let url = panel.url else { return }
        library.beginImport(url: url)
    }

    private func paste() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        library.beginImport(text: text)
    }
}
