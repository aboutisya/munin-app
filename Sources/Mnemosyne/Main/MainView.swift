import AppKit
import MnemosyneCore
import SwiftUI

struct MainView: View {
    @Bindable var library: LibraryModel
    /// Боковая панель скрыта: кнопка у светофора или ⌃⌘S. Запоминается между запусками.
    @AppStorage("sidebarHidden") private var sidebarHidden = false

    var body: some View {
        HStack(spacing: 0) {
            if !sidebarHidden {
                Sidebar(library: library)
                    .frame(width: 260)
                    .background(Theme.side)
                    .transition(.move(edge: .leading))
                Rectangle().fill(Theme.line).frame(width: 1)
            }
            Group {
                if library.section == .tasks {
                    TasksView(library: library)
                } else if library.section == .people {
                    PeopleView(library: library)
                } else {
                    // Каталог остаётся в иерархии под карточкой: «Назад» возвращает к той же прокрутке.
                    ZStack {
                        CatalogView(library: library)
                            .opacity(library.detail == nil ? 1 : 0)
                            .allowsHitTesting(library.detail == nil)
                            .disabled(library.detail != nil)
                            .accessibilityHidden(library.detail != nil)
                        if let detail = library.detail {
                            MeetingView(library: library, detail: detail)
                                .background(Theme.win)
                        }
                    }
                }
            }
            .background(Theme.win)
        }
        .ignoresSafeArea()
        .overlay(alignment: .topLeading) {
            // Скрытая панель: »» сразу за светофором. Открытая — «« в шапке панели, рядом с настройками.
            if sidebarHidden { sidebarToggle }
        }
        .background(Button("") { library.controller.showSettings() }.keyboardShortcut(",").opacity(0))
        .background(Button("") { toggleSidebar() }.keyboardShortcut("s", modifiers: [.control, .command]).opacity(0))
        .background(Button("") { library.focusSearch() }.keyboardShortcut("f", modifiers: [.command, .shift]).opacity(0))
        .sheet(item: $library.importing) { model in
            ImportSheet(library: library, model: model)
        }
        .foregroundStyle(Theme.ink)
        .frame(minWidth: 960, minHeight: 600)
    }


    private var sidebarToggle: some View {
        SidebarToggle(hidden: true, action: toggleSidebar)
        .padding(.leading, 76).padding(.top, 2)
        // Оверлей иначе встаёт под заголовком окна, а кнопка должна быть в одну линию со светофором.
        .ignoresSafeArea()
    }

    private func toggleSidebar() {
        withAnimation(.easeOut(duration: 0.2)) { sidebarHidden.toggle() }
    }
}

/// Кнопка боковой панели: «« скрыть, »» показать.
struct SidebarToggle: View {
    let hidden: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: hidden ? "chevron.right.2" : "chevron.left.2")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.sec)
                .frame(width: 26, height: 26).contentShape(Rectangle())
                .hoverHighlight(radius: 6)
        }
        .buttonStyle(.plain)
        .help(hidden ? "Показать боковую панель (⌃⌘S)" : "Скрыть боковую панель (⌃⌘S)")
        .accessibilityLabel(hidden ? "Показать боковую панель" : "Скрыть боковую панель")
    }
}

// MARK: - Боковая панель

/// Разделы, проекты и кнопка записи. Встречи, поиск и фильтры — в каталоге (`CatalogView`).
struct Sidebar: View {
    @Bindable var library: LibraryModel
    @AppStorage("sidebarHidden") private var sidebarHidden = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Spacer().frame(height: 38) // место под кнопки окна
            HStack(spacing: 8) {
                BrandMark(size: 20)
                Text("Мунин").font(.system(size: 15, weight: .semibold)).tracking(-0.2)
                Spacer()
                Button { library.controller.showSettings() } label: {
                    Image(systemName: "gearshape").font(.system(size: 14)).foregroundStyle(Theme.sec)
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                        .hoverHighlight(radius: 6)
                }
                .buttonStyle(.plain)
                .help("Настройки (⌘,)")
                .accessibilityLabel("Настройки")
                SidebarToggle(hidden: false) {
                    withAnimation(.easeOut(duration: 0.2)) { sidebarHidden = true }
                }
            }
            .padding(.leading, 10).padding(.trailing, 4).padding(.bottom, 14)
            nav(String(localized: "Встречи"), .meetings, count: library.items.count)
            nav(String(localized: "Задачи"), .tasks, count: library.myOpenTasks)
            nav(String(localized: "Люди"), .people, count: library.unknownVoices)
            ScrollView {
                ProjectsSection(library: library)
            }
            .scrollIndicators(.never)

            Spacer(minLength: 0)
            RecordButton(controller: library.controller,
                         project: library.projectFilter.flatMap { library.projectDirectory.project($0) }?.name)
                .padding(.top, 8)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 14)
    }

    private func nav(_ title: String, _ section: LibraryModel.Section, count: Int?) -> some View {
        let on = library.section == section && (section != .meetings || library.projectFilter == nil)
        return Button {
            library.section = section
            // «Встречи» всегда ведёт в каталог всех встреч: и из проекта, и из открытой карточки.
            if section == .meetings {
                library.projectFilter = nil
                library.showCatalog()
            }
        } label: {
            HStack {
                Text(title).font(.system(size: 14, weight: on ? .semibold : .regular))
                Spacer()
                if let count, count > 0 { Text("\(count)").font(.system(size: 12)).foregroundStyle(Theme.sec) }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .hoverHighlight(selected: on, radius: 6)
        }
        .buttonStyle(.plain)
    }
}

struct RecordButton: View {
    let controller: AppController
    /// Открытый проект: новая запись попадёт в него.
    var project: String?

    var body: some View {
        let recording = controller.recorder.phase == .recording
        Button {
            controller.toggle()
        } label: {
            HStack(spacing: 8) {
                if recording {
                    RoundedRectangle(cornerRadius: 2).fill(Theme.red).frame(width: 9, height: 9)
                    Text("Остановить")
                } else {
                    Circle().fill(Theme.red).frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Записать")
                        if let project {
                            Text("в проект «\(project)»").font(.system(size: 11)).foregroundStyle(Theme.sec).lineLimit(1)
                        }
                    }
                }
                Spacer()
                Text("⌃⌥⌘R").foregroundStyle(Theme.sec).font(.system(size: 12))
            }
            .font(.system(size: 13))
            .padding(.horizontal, 14).padding(.vertical, 9)
            .contentShape(Capsule())
            .hoverHighlight(selected: true, radius: 18)
        }
        .buttonStyle(.plain)
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
