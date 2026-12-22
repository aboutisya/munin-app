import Foundation
import Testing
@testable import MnemosyneCore

struct TranscriptImportTests {
    @Test func talkExportWithBoldNames() {
        let text = """
        # Транскрипт

        **Мария Смирнова** [00:00:05]: Начнём с ретро.

        **Олег Петров** [00:01:10]: Задачу по оплате опять перенесли.

        **Олег Петров** [00:01:20]: Давайте разберёмся, кто её держит.
        """
        let p = TranscriptParser.parse(text, fileExtension: "md")
        #expect(p.speakers == ["Мария Смирнова", "Олег Петров"])
        #expect(p.lines.count == 2)
        #expect(p.lines[1].start == 70)
        #expect(p.lines[1].text == "Задачу по оплате опять перенесли. Давайте разберёмся, кто её держит.")
    }

    /// Вывод `ktalk get-transcript`: «Фамилия Имя», логины, гости со строчной, «Неизвестный».
    @Test func talkNamesOfAnyShape() {
        let text = """
        # Транскрипт

        **Смирнова Мария** [00:00:05]: Начнём.

        **oleg.p** [00:01:10]: Оплату опять перенесли.

        **гость из Zoom** [00:01:20]: Слышно?

        **Неизвестный** [00:01:30]: Я могу взять.

        **Смирнова Мария** [01:02:05]: Итог: переносим.
        """
        let p = TranscriptParser.parse(text, fileExtension: "md")
        #expect(p.speakers == ["Смирнова Мария", "oleg.p", "гость из Zoom", "Неизвестный"])
        #expect(p.lines.count == 5)
        #expect(p.lines[4].start == 3725)
        #expect(p.lines[4].text == "Итог: переносим.")
        #expect(p.title == nil)
        #expect(TranscriptImport.isGeneric("Неизвестный"))
        #expect(TranscriptImport.isGeneric("гость из Zoom"))
    }

    @Test func muninMarkdownRoundTrip() {
        let text = """
        # Синк по оплате

        9 декабря 2026, 11:00 · 30 мин · Онлайн

        **[00:00:03] Я:** Привет, начинаем.

        **[00:00:09] Олег П.:** Подрядчик обещает к десятому.
        """
        let p = TranscriptParser.parse(text)
        #expect(p.speakers == ["Я", "Олег П."])
        #expect(p.lines[1].start == 9)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Moscow")!
        let date = TranscriptParser.parse(text, calendar: cal).date
        #expect(date == cal.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 11, minute: 0)))
    }

    @Test func headerLinesThenText() {
        let text = """
        Ретро спринта 50
        16.12.2026

        Мария Смирнова 00:00:04
        Начнём.
        Кто первый?

        Дмитрий Новиков 00:00:30
        Давайте я.
        """
        let p = TranscriptParser.parse(text)
        #expect(p.speakers == ["Мария Смирнова", "Дмитрий Новиков"])
        #expect(p.lines[0].text == "Начнём. Кто первый?")
        #expect(p.lines[1].start == 30)
        #expect(p.title == "Ретро спринта 50")
    }

    @Test func noTitleWhenFileStartsWithDialogue() {
        #expect(TranscriptParser.parse("Анна: Привет.\nБорис: Пока.\nАнна: Ну.").title == nil)
        #expect(TranscriptParser.parse("# Транскрипт\n\n**Анна** [00:00:01]: Да.").title == nil)
    }

    @Test func timeFirstAndParenthesisFormats() {
        let a = TranscriptParser.parse("[00:12] Анна: Да.\n[01:05] Борис: Нет.")
        #expect(a.lines.map(\.speaker) == ["Анна", "Борис"])
        #expect(a.lines[1].start == 65)
        let b = TranscriptParser.parse("Анна (0:00:12): Да.\nБорис (0:01:05): Нет.")
        #expect(b.lines.map(\.start) == [12, 65])
    }

    @Test func namesWithoutTimesInDialogue() {
        let p = TranscriptParser.parse("Анна: Согласна.\nБорис: А я нет.\nАнна: Почему?")
        #expect(p.speakers == ["Анна", "Борис"])
        #expect(p.lines.count == 3)
        #expect(!p.hasTimes)
    }

    @Test func colonInProseIsNotASpeaker() {
        let text = """
        Анна 00:00:01
        Обсудили релиз.
        Итак: решили ничего не менять.
        Потом поговорили о найме.
        """
        let p = TranscriptParser.parse(text)
        #expect(p.speakers == ["Анна"])
        #expect(p.lines[0].text.contains("Итак: решили"))
    }

    @Test func webVTTWithVoices() {
        let text = """
        WEBVTT

        00:00:01.000 --> 00:00:04.000
        <v Anna Smith>Hello everyone.</v>

        00:00:05.500 --> 00:00:07.000
        <v Bob>Hi.</v>
        """
        let p = TranscriptParser.parse(text, fileExtension: "vtt")
        #expect(p.speakers == ["Anna Smith", "Bob"])
        #expect(p.lines[1].start == 5.5)
        #expect(p.lines[0].text == "Hello everyone.")
    }

    @Test func srtWithColonSpeakers() {
        let text = """
        1
        00:00:01,000 --> 00:00:03,000
        Анна: Привет.

        2
        00:00:04,000 --> 00:00:06,000
        Как дела?

        3
        00:00:40,000 --> 00:00:42,000
        Борис: Хорошо.
        """
        let p = TranscriptParser.parse(text, fileExtension: "srt")
        #expect(p.speakers == ["Анна", "Борис"])
        #expect(p.lines[0].text == "Привет. Как дела?")
    }

    @Test func wallClockTimesShiftToZero() {
        let p = TranscriptParser.parse("[11:02:15] Анна: Да.\n[11:03:15] Борис: Нет.")
        #expect(p.lines.map(\.start) == [0, 60])
    }

    @Test func genericNames() {
        #expect(TranscriptImport.isGeneric("Спикер 4"))
        #expect(TranscriptImport.isGeneric("Speaker 2"))
        #expect(TranscriptImport.isGeneric("Неизвестный"))
        #expect(!TranscriptImport.isGeneric("Мария Смирнова"))
    }

    @Test func transcriptFromChoices() {
        let p = ParsedTranscript(lines: [
            .init(speaker: "Мария С.", start: 0, text: "Начнём."),
            .init(speaker: "Иван", start: 10, text: "Я здесь."),
            .init(speaker: "Спикер 3", start: 20, text: "И я."),
            .init(speaker: "Мария Смирнова", start: 30, text: "Отлично."),
        ])
        let t = TranscriptImport.transcript(from: p, meetingId: UUID(), language: "ru", choices: [
            "Мария С.": .person(name: "Мария Смирнова", email: "maria@example.com"),
            "Мария Смирнова": .person(name: "Мария Смирнова", email: nil),
            "Иван": .me,
        ])
        #expect(t.speakers.map(\.label) == ["Мария Смирнова", "Я", "Спикер 3"])
        #expect(t.speakers.map(\.nameSource) == ["import", "me", "generic"])
        #expect(t.utterances[1].speaker == "me")
        #expect(t.utterances[0].speaker == t.utterances[3].speaker)
        #expect(t.utterances[0].end <= 10)
        let codes = AnalysisInput.codes(for: t)
        #expect(codes["me"] == "Я")
    }

    @Test func timesWithoutTimestampsFollowTextLength() {
        let p = ParsedTranscript(lines: [
            .init(speaker: "Анна", start: nil, text: String(repeating: "а", count: 140)),
            .init(speaker: "Борис", start: nil, text: "Да."),
        ])
        let t = TranscriptImport.timeline(p.lines)
        #expect(t[0].start == 0)
        #expect(t[1].start == 10)
        #expect(p.duration > 10)
    }

    @Test func createMeetingFolder() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(root: root)
        let source = root.appending(path: "src.txt")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let text = "Анна [00:00:01]: Привет.\nБорис [00:02:00]: Пока."
        try text.write(to: source, atomically: true, encoding: .utf8)
        let parsed = TranscriptParser.parse(text)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let (id, folder) = try TranscriptImport.create(.init(
            parsed: parsed, title: "Ретро", startedAt: start, ownerAbsent: true, original: source), store: store)
        let meta = try store.read(folder)
        #expect(meta.id == id)
        #expect(meta.status == .transcribed)
        #expect(meta.source?.ownerAbsent == true)
        #expect(meta.source?.file == "src.txt")
        #expect(meta.participants?.map(\.name) == ["Анна", "Борис"])
        #expect(meta.tracks.isEmpty)
        #expect((meta.durationSeconds ?? 0) >= 120)
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "transcript.json").path))
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "transcript.md").path))
        #expect(Attachments.list(folder).map(\.lastPathComponent) == ["src.txt"])

        let t = try MeetingProcessorCodec.decoder.decode(Transcript.self, from: Data(contentsOf: folder.appending(path: "transcript.json")))
        let input = AnalysisInput.build(meta: meta, transcript: t)
        #expect(input.contains("Владельца записи на встрече не было"))
        #expect(!input.contains("- Режим:"))
    }

    @Test func recordedMeetingInputUnchanged() {
        var m = MeetingMeta(title: "Синк", startedAt: Date(timeIntervalSince1970: 1_800_000_000), mode: .online)
        m.endedAt = m.startedAt.addingTimeInterval(60)
        let t = Transcript(meetingId: m.id, language: "ru", createdAt: Date(), speakers: [], utterances: [], removedEcho: 0, removedHallucinations: 0)
        let input = AnalysisInput.build(meta: m, transcript: t)
        #expect(input.contains("- Режим: онлайн"))
        #expect(!input.contains("Источник"))
    }
}
