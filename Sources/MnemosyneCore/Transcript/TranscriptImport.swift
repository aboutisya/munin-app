import Foundation

/// Откуда встреча, если её не записывали в приложении.
public struct MeetingSource: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case transcript }
    public var kind: Kind
    /// Имя исходного файла: копия лежит во вложениях встречи.
    public var file: String?
    /// Владельца записи на встрече не было: разбор «со стороны».
    public var ownerAbsent: Bool?

    public init(kind: Kind, file: String? = nil, ownerAbsent: Bool? = nil) {
        self.kind = kind
        self.file = file
        self.ownerAbsent = ownerAbsent
    }
}

/// Транскрипт из чужого файла, разобранный на реплики. Ещё не `Transcript`: имена не сопоставлены с людьми.
public struct ParsedTranscript: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public var speaker: String
        /// Секунды от начала встречи; `nil` — в файле не было времени.
        public var start: Double?
        public var text: String

        public init(speaker: String, start: Double?, text: String) {
            self.speaker = speaker
            self.start = start
            self.text = text
        }
    }

    public var lines: [Line]
    /// Дата и время начала, если нашлись в файле.
    public var date: Date?
    /// Название из шапки файла — первая строка до реплик, если это не дата и не «Транскрипт».
    public var title: String?

    public init(lines: [Line], date: Date? = nil, title: String? = nil) {
        self.lines = lines
        self.date = date
        self.title = title
    }

    /// Говорящие в порядке появления.
    public var speakers: [String] {
        var seen = Set<String>()
        return lines.map(\.speaker).filter { seen.insert($0).inserted }
    }

    public var hasTimes: Bool { lines.contains { $0.start != nil } }

    /// Длительность: время последней реплики плюс её чтение вслух.
    public var duration: Double {
        let timed = TranscriptImport.timeline(lines)
        return timed.last.map { $0.end } ?? 0
    }
}

/// Кем считать говорящего из файла.
public enum SpeakerChoice: Equatable, Sendable {
    /// Владелец записи — спикер «Я».
    case me
    /// Человек с этим именем (из «Людей», участников события или как в файле).
    case person(name: String, email: String?)
    /// Неизвестно, кто это: попадёт в «Люди» → «Не распознаны».
    case unknown
}

/// Разбор транскриптов из файлов: Контур.Толк, Zoom, Teams, Meet, субтитры VTT и SRT, обычный текст «Имя: реплика».
public enum TranscriptParser {
    public static func parse(_ raw: String, fileExtension ext: String = "txt", calendar: Calendar = .current) -> ParsedTranscript {
        let text = normalize(raw)
        let e = ext.lowercased()
        let cues = e == "vtt" || e == "srt" || text.hasPrefix("WEBVTT") || looksLikeSRT(text)
        var lines = cues ? parseCues(text) : parsePlain(text)
        lines = merge(lines)
        let clock = lines.compactMap(\.start).first.flatMap { $0 >= clockThreshold ? $0 : nil }
        lines = shiftToZero(lines)
        return ParsedTranscript(lines: lines, date: detectDate(text, calendar: calendar, clockStart: clock),
                                title: cues ? nil : detectTitle(text))
    }

    // MARK: - Общее

    static func normalize(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        t = t.replacingOccurrences(of: "\u{FEFF}", with: "").replacingOccurrences(of: "\u{00A0}", with: " ")
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `1:02:03`, `02:03`, `00:02:03.450`, `00:02:03,450` → секунды.
    public static func seconds(_ ts: String) -> Double? {
        let t = ts.replacingOccurrences(of: ",", with: ".")
        let parts = t.split(separator: ":").map(String.init)
        guard (2...3).contains(parts.count) else { return nil }
        var total = 0.0
        for p in parts {
            guard let v = Double(p) else { return nil }
            total = total * 60 + v
        }
        return total
    }

    static let ts = #"(?:\d{1,2}:)?\d{1,2}:\d{2}(?:[.,]\d{1,3})?"#
    /// Имя: до пяти слов с заглавной буквы, можно с номером («Спикер 4»). Без двоеточий и цифр в начале.
    static let name = #"[\p{Lu}][\p{L}\p{M}.'’\-]*(?:[ ](?:[\p{L}\p{M}.'’\-]+|\(\p{L}+\)|\d{1,3})){0,4}"#
    /// Имя рядом со временем: время и так показывает, что это реплика, поэтому годится любое —
    /// логин («oleg.p»), гость со строчной («гость из Zoom»), почта.
    static let looseName = #"[^\s*\[\]():\d][^*\[\]():\n]{0,59}?"#

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [])
    }

    private static func groups(_ re: NSRegularExpression, _ s: String) -> [String]? {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (1..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }

    static func cleanName(_ s: String) -> String {
        var t = s.trimmingCharacters(in: CharacterSet(charactersIn: " *_[]()#-–—·,:\t"))
        t = t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return t
    }

    static func cleanText(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "**", with: "")
        return t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Соседние реплики одного человека без большого перерыва — одна реплика.
    static func merge(_ lines: [ParsedTranscript.Line]) -> [ParsedTranscript.Line] {
        var out: [ParsedTranscript.Line] = []
        for l in lines where !l.text.isEmpty {
            if var last = out.last, last.speaker == l.speaker,
               l.start == nil || last.start == nil || (l.start! - last.start!) < 30 {
                last.text += " " + l.text
                out[out.count - 1] = last
            } else {
                out.append(l)
            }
        }
        return out
    }

    /// Время по часам («11:02:15») → от начала встречи. Отсчёт с нуля не трогаем.
    /// Первая реплика позже получаса — скорее время по часам, чем отсчёт от начала записи.
    static let clockThreshold: Double = 1800

    static func shiftToZero(_ lines: [ParsedTranscript.Line]) -> [ParsedTranscript.Line] {
        guard let first = lines.compactMap(\.start).first, first >= clockThreshold else { return lines }
        return lines.map { l in
            var l = l
            if let s = l.start { l.start = max(0, s - first) }
            return l
        }
    }

    // MARK: - VTT и SRT

    static func looksLikeSRT(_ text: String) -> Bool {
        text.range(of: #"^\d+\n\d{1,2}:\d{2}:\d{2}[,.]\d{3}\s*-->"#, options: .regularExpression) != nil
    }

    static func parseCues(_ text: String) -> [ParsedTranscript.Line] {
        let voice = regex(#"^<v(?:\.[^ >]+)?\s+([^>]+)>(.*)$"#)
        let colon = regex(#"^(\#(name))\s*:\s*(.+)$"#)
        var out: [ParsedTranscript.Line] = []
        for block in text.components(separatedBy: "\n\n") {
            let rows = block.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let i = rows.firstIndex(where: { $0.contains("-->") }) else { continue }
            let startText = rows[i].components(separatedBy: "-->")[0].trimmingCharacters(in: .whitespaces)
            let start = seconds(startText)
            let body = rows[(i + 1)...].joined(separator: " ")
            guard !body.isEmpty else { continue }
            var speaker = out.last?.speaker ?? ""
            var said = body
            if let g = groups(voice, body) {
                speaker = cleanName(g[0]); said = g[1]
            } else if let g = groups(colon, body) {
                speaker = cleanName(g[0]); said = g[1]
            }
            out.append(.init(speaker: speaker.isEmpty ? unknownSpeaker : speaker, start: start, text: cleanText(said)))
        }
        return out
    }

    public static let unknownSpeaker = "Спикер"

    // MARK: - Текст

    /// Строки вида:
    /// `**Имя** [00:01:23]: текст` (выгрузка Толка), `**[00:01:23] Имя:** текст` (transcript.md Мунина),
    /// `[00:01:23] Имя: текст`, `Имя (00:01:23): текст`, `Имя 00:01:23` + текст строкой ниже, `Имя: текст`.
    static func parsePlain(_ text: String) -> [ParsedTranscript.Line] {
        let n = name, t = ts, l = looseName
        let boldNameTime = regex(#"^\*\*(\#(l))\*\*\s*[\[(]\s*(\#(t))\s*[\])]\s*:?\s*(.*)$"#)
        let boldTimeName = regex(#"^\*\*\[?\s*(\#(t))\s*\]?\s*(\#(l))\s*:?\s*\*\*\s*:?\s*(.*)$"#)
        let timeName = regex(#"^\[?\s*(\#(t))\s*\]?\s*[-–—|]?\s*(\#(l))\s*:\s*(.*)$"#)
        let nameTime = regex(#"^(\#(n))\s*[\[(]\s*(\#(t))\s*[\])]\s*:?\s*(.*)$"#)
        let headerNameTime = regex(#"^(\#(n))\s*[,·|\-–—]?\s+(\#(t))\s*$"#)
        let headerTimeName = regex(#"^\[?\s*(\#(t))\s*\]?\s*[,·|\-–—]?\s+(\#(n))\s*$"#)
        let timeText = regex(#"^\[?\s*(\#(t))\s*\]?\s+(.+)$"#)
        let nameText = regex(#"^\**(\#(n))\**\s*:\s*(.+)$"#)
        let headerName = regex(#"^\**(\#(n))\**\s*:\s*$"#)

        enum Row { case line(String, Double?, String), header(String, Double?), timed(Double, String), named(String, String), text(String) }
        var rows: [Row] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var s = String(rawLine).trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("- ") || s.hasPrefix("> ") { s = String(s.dropFirst(2)) }
            guard !s.isEmpty, !s.hasPrefix("#") else { continue }
            if let g = groups(boldNameTime, s) { rows.append(.line(cleanName(g[0]), seconds(g[1]), g[2])) }
            else if let g = groups(boldTimeName, s) { rows.append(.line(cleanName(g[1]), seconds(g[0]), g[2])) }
            else if let g = groups(timeName, s) { rows.append(.line(cleanName(g[1]), seconds(g[0]), g[2])) }
            else if let g = groups(nameTime, s) { rows.append(.line(cleanName(g[0]), seconds(g[1]), g[2])) }
            else if let g = groups(headerNameTime, s) { rows.append(.header(cleanName(g[0]), seconds(g[1]))) }
            else if let g = groups(headerTimeName, s) { rows.append(.header(cleanName(g[1]), seconds(g[0]))) }
            else if let g = groups(timeText, s) { rows.append(.timed(seconds(g[0]) ?? 0, g[1])) }
            else if let g = groups(nameText, s) { rows.append(.named(cleanName(g[0]), g[1])) }
            else if let g = groups(headerName, s) { rows.append(.header(cleanName(g[0]), nil)) }
            else { rows.append(.text(s)) }
        }

        // «Имя: текст» без времени похоже и на обычную фразу («Итак: решили…»). Верим, если файл в основном
        // из таких строк (диалог), если имя встречается хотя бы дважды или уже звучало как говорящий.
        var counts: [String: Int] = [:]
        var sure = Set<String>()
        var named = 0
        for r in rows {
            switch r {
            case .named(let who, _): counts[who, default: 0] += 1; named += 1
            case .line(let who, _, _), .header(let who, _): sure.insert(who)
            default: break
            }
        }
        let dialogue = named * 5 >= rows.count * 3
        let trusted = sure.union(counts.filter { dialogue || $0.value >= 2 }.map(\.key))

        var out: [ParsedTranscript.Line] = []
        var pending: (String, Double?)?
        func append(_ text: String) {
            let c = cleanText(text)
            guard !c.isEmpty else { return }
            if let p = pending {
                out.append(.init(speaker: p.0, start: p.1, text: c))
                pending = nil
            } else if !out.isEmpty {
                out[out.count - 1].text += " " + c
            }
            // Текст до первого говорящего — заголовок файла: дата, название, «Транскрипт». Пропускаем.
        }
        for r in rows {
            switch r {
            case .line(let who, let at, let said):
                pending = (who, at)
                if said.trimmingCharacters(in: .whitespaces).isEmpty { continue }
                append(said)
            case .header(let who, let at):
                pending = (who, at)
            case .timed(let at, let said):
                if pending == nil, let last = out.last { pending = (last.speaker, at) }
                else if pending == nil { pending = (unknownSpeaker, at) }
                append(said)
            case .named(let who, let said):
                if trusted.contains(who) { pending = (who, nil); append(said) }
                else { append("\(who): \(said)") }
            case .text(let s):
                append(s)
            }
        }
        return out
    }

    // MARK: - Название

    /// Первая строка шапки: «# Ретро спринта 50», «Ретро спринта 50». Не дата, не «Транскрипт», не реплика.
    static func detectTitle(_ text: String) -> String? {
        let generic = ["транскрипт", "transcript", "расшифровка", "стенограмма", "протокол"]
        for raw in text.split(separator: "\n").prefix(5) {
            var s = String(raw).trimmingCharacters(in: .whitespaces)
            while s.hasPrefix("#") { s.removeFirst() }
            s = s.trimmingCharacters(in: CharacterSet(charactersIn: " *_"))
            guard !s.isEmpty else { continue }
            // Строка со временем или «Имя: …» — уже реплика: шапки нет.
            let reply = #"^\p{Lu}[\p{L}\p{M} .'’\-]{0,40}:\s"#
            if s.range(of: ts, options: .regularExpression) != nil || s.range(of: reply, options: .regularExpression) != nil {
                return nil
            }
            if generic.contains(s.lowercased()) { continue }
            if detectDate(s, calendar: .current) != nil, s.count < 40 { continue }
            return s.count <= 120 ? s : nil
        }
        return nil
    }

    // MARK: - Дата

    private static let months: [(String, Int)] = [
        ("январ", 1), ("феврал", 2), ("март", 3), ("апрел", 4), ("мая", 5), ("май", 5), ("июн", 6), ("июл", 7),
        ("август", 8), ("сентябр", 9), ("октябр", 10), ("ноябр", 11), ("декабр", 12),
        ("jan", 1), ("feb", 2), ("mar", 3), ("apr", 4), ("may", 5), ("jun", 6), ("jul", 7), ("aug", 8),
        ("sep", 9), ("oct", 10), ("nov", 11), ("dec", 12),
    ]

    /// Дата встречи из шапки файла: `16.12.2026 12:00`, `2026-12-16`, `16 декабря 2026, 12:00`.
    static func detectDate(_ text: String, calendar: Calendar, clockStart: Double? = nil) -> Date? {
        let head = text.split(separator: "\n").prefix(12).joined(separator: "\n")
        let time = #"(?:[ ,T]+(?:в\s+)?(\d{1,2}):(\d{2}))?"#
        var c = DateComponents()
        if let g = groups(regex(#"(\d{1,2})\.(\d{1,2})\.(\d{4})"# + time), head) {
            c.day = Int(g[0]); c.month = Int(g[1]); c.year = Int(g[2]); c.hour = Int(g[3]); c.minute = Int(g[4])
        } else if let g = groups(regex(#"(\d{4})-(\d{2})-(\d{2})"# + time), head) {
            c.year = Int(g[0]); c.month = Int(g[1]); c.day = Int(g[2]); c.hour = Int(g[3]); c.minute = Int(g[4])
        } else if let g = groups(regex(#"(\d{1,2})\s+([\p{L}]+)\.?\s+(\d{4})"# + time), head.lowercased()) {
            let word = g[1]
            guard let month = months.first(where: { word.hasPrefix($0.0) })?.1 else { return nil }
            c.day = Int(g[0]); c.month = month; c.year = Int(g[2]); c.hour = Int(g[3]); c.minute = Int(g[4])
        } else {
            return nil
        }
        guard let y = c.year, (2000...2100).contains(y) else { return nil }
        if c.hour == nil {
            c.hour = clockStart.map { Int($0) / 3600 } ?? 0
            c.minute = clockStart.map { (Int($0) % 3600) / 60 } ?? 0
        }
        return calendar.date(from: c)
    }
}

/// Встреча из транскрипта: реплики → `Transcript`, папка встречи, исходник во вложениях.
public enum TranscriptImport {
    /// Чтение вслух: около 14 знаков в секунду. Нужно, когда в файле нет времени.
    static let charsPerSecond = 14.0

    /// «Спикер 4», «Speaker 2», «Участник 3», «Неизвестный» — имени нет, человека надо назвать.
    public static func isGeneric(_ name: String) -> Bool {
        let n = name.lowercased().trimmingCharacters(in: .whitespaces)
        if n.isEmpty || n == TranscriptParser.unknownSpeaker.lowercased() { return true }
        let generic = ["спикер", "speaker", "участник", "собеседник", "говорящий", "unknown", "неизвестный", "guest", "гость", "user", "пользователь"]
        return generic.contains { n == $0 || n.hasPrefix($0 + " ") }
    }

    /// Начало и конец каждой реплики. Без времени в файле — по длине текста.
    static func timeline(_ lines: [ParsedTranscript.Line]) -> [(start: Double, end: Double)] {
        var starts: [Double] = []
        var clock = 0.0
        for l in lines {
            let s = max(l.start ?? clock, starts.last ?? 0)
            starts.append(s)
            clock = s + Double(l.text.count) / charsPerSecond
        }
        return lines.indices.map { i in
            let reading = starts[i] + max(1, Double(lines[i].text.count) / charsPerSecond)
            let next = i + 1 < starts.count ? starts[i + 1] : .infinity
            let end = next > starts[i] ? min(reading, next) : reading
            return (starts[i], max(end, starts[i] + 0.5))
        }
    }

    /// Говорящие из файла → спикеры транскрипта. Несколько имён, названных одним человеком, — один спикер.
    public static func transcript(from parsed: ParsedTranscript, meetingId: UUID, language: String,
                                  choices: [String: SpeakerChoice], createdAt: Date = Date()) -> Transcript {
        var speakers: [TranscriptSpeaker] = []
        var idFor: [String: String] = [:]
        var n = 0
        for name in parsed.speakers {
            let choice = choices[name] ?? (isGeneric(name) ? .unknown : .person(name: name, email: nil))
            switch choice {
            case .me:
                if !speakers.contains(where: { $0.id == "me" }) {
                    speakers.append(TranscriptSpeaker(id: "me", label: "Я", track: .me, nameSource: "me"))
                }
                idFor[name] = "me"
            case .person(let label, let email):
                if let existing = speakers.first(where: { $0.id != "me" && $0.nameSource == "import" && $0.label.lowercased() == label.lowercased() }) {
                    idFor[name] = existing.id
                } else {
                    n += 1
                    let s = TranscriptSpeaker(id: "import:\(n)", label: label, track: .others, nameSource: "import", email: email)
                    speakers.append(s)
                    idFor[name] = s.id
                }
            case .unknown:
                n += 1
                speakers.append(TranscriptSpeaker(id: "import:\(n)", label: name, track: .others, nameSource: "generic"))
                idFor[name] = "import:\(n)"
            }
        }
        let times = timeline(parsed.lines)
        var talk: [String: Double] = [:]
        let utterances = parsed.lines.enumerated().map { i, l -> Utterance in
            let id = idFor[l.speaker] ?? "import:0"
            let track: TrackInfo.Role = id == "me" ? .me : .others
            talk[id, default: 0] += times[i].end - times[i].start
            return Utterance(speaker: id, track: track, start: times[i].start, end: times[i].end, text: l.text, words: [])
        }
        for i in speakers.indices { speakers[i].talkSeconds = talk[speakers[i].id] ?? 0 }
        return Transcript(meetingId: meetingId, language: language, createdAt: createdAt, speakers: speakers,
                          utterances: utterances, removedEcho: 0, removedHallucinations: 0)
    }

    public struct Request: Sendable {
        public var parsed: ParsedTranscript
        public var title: String
        public var startedAt: Date
        public var event: CalendarEventInfo?
        public var project: UUID?
        public var language: String
        public var choices: [String: SpeakerChoice]
        public var ownerAbsent: Bool
        /// Исходный файл — копируется во вложения. Для вставленного текста — `nil`, тогда сохраняем `pastedText`.
        public var original: URL?
        public var pastedText: String?

        public init(parsed: ParsedTranscript, title: String, startedAt: Date, event: CalendarEventInfo? = nil,
                    project: UUID? = nil, language: String = "ru", choices: [String: SpeakerChoice] = [:],
                    ownerAbsent: Bool = false, original: URL? = nil, pastedText: String? = nil) {
            self.parsed = parsed
            self.title = title
            self.startedAt = startedAt
            self.event = event
            self.project = project
            self.language = language
            self.choices = choices
            self.ownerAbsent = ownerAbsent
            self.original = original
            self.pastedText = pastedText
        }
    }

    public static let pastedFileName = "Транскрипт.txt"

    /// Создать папку встречи с готовым транскриптом. Дальше — обычный анализ (статус `transcribed`).
    @discardableResult
    public static func create(_ r: Request, store: MeetingStore) throws -> (id: UUID, folder: URL) {
        let title = r.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var meta = MeetingMeta(title: title.isEmpty ? MeetingStore.defaultTitle : title, startedAt: r.startedAt, mode: .online)
        let transcript = transcript(from: r.parsed, meetingId: meta.id, language: r.language, choices: r.choices)
        meta.status = .transcribed
        meta.endedAt = r.startedAt.addingTimeInterval(max(60, r.parsed.duration))
        meta.event = r.event
        meta.titleEdited = r.event.map { $0.title != meta.title } ?? true
        meta.project = r.project
        meta.language = r.language
        meta.participants = participants(event: r.event, transcript: transcript, ownerAbsent: r.ownerAbsent)
        let fileName = r.original?.lastPathComponent ?? (r.pastedText != nil ? pastedFileName : nil)
        meta.source = MeetingSource(kind: .transcript, file: fileName, ownerAbsent: r.ownerAbsent ? true : nil)
        let now = Date()
        meta.steps = ["import": StepState(status: .done, startedAt: now, finishedAt: now)]

        let folder = try store.create(meta)
        do {
            try MeetingProcessorCodec.encoder.encode(transcript).write(to: folder.appending(path: "transcript.json"), options: .atomic)
            try TranscriptMarkdown.render(transcript, meta: meta)
                .write(to: folder.appending(path: "transcript.md"), atomically: true, encoding: .utf8)
            if let url = r.original {
                try Attachments.add(url, to: folder)
            } else if let text = r.pastedText {
                try Attachments.add(data: Data(text.utf8), named: pastedFileName, to: folder)
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return (meta.id, folder)
    }

    /// Участники: из события, плюс названные говорящие, которых в событии нет.
    /// Если меня не было, я не участник, даже если меня пригласили.
    static func participants(event: CalendarEventInfo?, transcript: Transcript, ownerAbsent: Bool) -> [Person]? {
        var people = (event?.participants ?? []).filter { !(ownerAbsent && $0.isMe) }
        let known = Set(people.map { $0.displayName.lowercased() })
        for s in transcript.speakers where s.nameSource == "import" && !known.contains(s.label.lowercased()) {
            people.append(Person(name: s.label, email: s.email))
        }
        return people.isEmpty ? nil : people
    }
}
