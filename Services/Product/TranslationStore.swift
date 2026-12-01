import Foundation
import Observation

// Сообщения разрешаются через Foundation, чтобы меню, ошибки и SwiftUI использовали один язык.

struct PhraseRecord: Codable, Identifiable {
    var id = UUID()
    let input: String
    let output: String
    let source: String
    let target: String
}

/// Словарь — точное совпадение фразы и пары. Память добровольная, ограниченная, без скрытой истории.
@MainActor @Observable
final class TranslationStore {
    static let shared = TranslationStore()
    /// Единый байтовый лимит для чтения и записи JSON-хранилища (8 MiB).
    nonisolated static let maximumStorageBytes = 8_388_608
    /// Временный предел чтения для восстановления валидных файлов, записанных до введения байтового лимита.
    private static let maximumRecoveryBytes = 33_554_432
    private nonisolated static let writer = DispatchQueue(label: "dev.slipcast.koto.memory-writer", qos: .utility)
    private let directoryOverride: URL?
    private let defaults: UserDefaults
    private(set) var glossary: [PhraseRecord] = []
    private(set) var memory: [PhraseRecord] = []
    private(set) var status = ""
    /// Файлы, которые не удалось прочитать. Перед первой перезаписью такой файл переименовывается,
    /// чтобы пустой список в памяти не уничтожил прежние данные пользователя.
    @ObservationIgnored private var unreadable = Set<String>()
    @ObservationIgnored private var memoryDirty = false
    @ObservationIgnored private var memoryWriteScheduled = false
    var memoryEnabled: Bool {
        didSet {
            defaults.set(memoryEnabled, forKey: "memory.enabled")
            if !memoryEnabled { clearMemory() }
        }
    }
    init(directory: URL? = nil, defaults: UserDefaults = .standard) {
        self.directoryOverride = directory
        self.defaults = defaults
        memoryEnabled = defaults.bool(forKey: "memory.enabled")
        // Файлы читаются независимо: повреждённый словарь не должен скрывать память переводов и наоборот.
        glossary = loadPreserving("glossary.json", maximum: 200)
        if memoryEnabled {
            let loaded = loadPreserving("memory.json", maximum: 500)
            let (bounded, trimmed) = Self.fitToByteLimit(loaded)
            memory = bounded
            // Файл прежней версии, превышавший лимит чтения, сразу пересохраняем в допустимый размер.
            if trimmed { memoryDirty = true; scheduleMemoryWrite() }
        }
    }
    private func loadPreserving(_ name: String, maximum: Int) -> [PhraseRecord] {
        do { return try load(name, maximum: maximum) }
        catch {
            unreadable.insert(name)
            status = String(localized: "Unable to read local storage. The damaged file will be kept as a backup copy before any change.")
            return []
        }
    }
    /// Переносит непрочитанный файл в сторону. Если это невозможно, запись отменяется: данные важнее.
    private func preserveUnreadable(_ name: String) throws {
        guard unreadable.contains(name) else { return }
        let url = try file(name)
        let backup = url.deletingLastPathComponent().appendingPathComponent("\(name).corrupt-\(UUID().uuidString)")
        var metadata = stat()
        if lstat(url.path, &metadata) == 0 { try FileManager.default.moveItem(at: url, to: backup) }
        unreadable.remove(name)
    }
    private func file(_ name: String) throws -> URL {
        if let directoryOverride { try PrivateStorage.ensureDirectory(directoryOverride); return directoryOverride.appendingPathComponent(name) }
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        let base = support.appendingPathComponent("dev.slipcast.koto", isDirectory: true)
        try PrivateStorage.ensureDirectory(base)
        let dir = base.appendingPathComponent("Phrases", isDirectory: true)
        try PrivateStorage.ensureDirectory(dir)
        return dir.appendingPathComponent(name)
    }
    private func load(_ name: String, maximum: Int) throws -> [PhraseRecord] {
        let url = try file(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let raw = try PrivateStorage.read(url, maximum: Self.maximumRecoveryBytes)
        let records = try JSONDecoder().decode([PhraseRecord].self, from: raw)
        guard records.count <= maximum, records.allSatisfy({ valid($0) }) else { throw CocoaError(.fileReadCorruptFile) }
        return records
    }
    /// Усекает старые записи памяти так, чтобы закодированный JSON не превышал единый байтовый лимит.
    private static func fitToByteLimit(_ records: [PhraseRecord], maximumBytes: Int = maximumStorageBytes) -> ([PhraseRecord], Bool) {
        guard let initial = try? JSONEncoder().encode(records), initial.count > maximumBytes else { return (records, false) }
        // Двоичный поиск минимального числа удаляемых старых записей (с начала массива).
        var low = 1, high = records.count
        while low < high {
            let mid = (low + high) / 2
            let candidate = Array(records.dropFirst(mid))
            let size = (try? JSONEncoder().encode(candidate))?.count ?? Int.max
            if size <= maximumBytes { high = mid } else { low = mid + 1 }
        }
        return (Array(records.dropFirst(low)), true)
    }
    private func valid(_ record: PhraseRecord) -> Bool {
        !record.input.isEmpty && !record.output.isEmpty && record.input.count <= 2000 && record.output.count <= 4000
            && record.source.count <= 32 && record.target.count <= 32
    }
    private func persist(_ records: [PhraseRecord], name: String) throws {
        let data = try JSONEncoder().encode(records)
        guard data.count <= Self.maximumStorageBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        try preserveUnreadable(name)
        try PrivateStorage.write(data, to: file(name))
    }
    private func removeMemoryBackups() throws {
        let directory = try file("memory.json").deletingLastPathComponent()
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path)
        where name.hasPrefix("memory.json.corrupt-") {
            try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    // MARK: Импорт и экспорт словаря

    func report(_ message: String) { status = message }

    func exportGlossary(_ format: GlossaryFormat) throws -> Data {
        try GlossaryExchange.encode(glossary, format: format)
    }

    /// Импорт атомарен: либо принимаются все строки файла, либо словарь не меняется.
    /// Фраза с тем же текстом и парой языков заменяет прежнюю.
    @discardableResult
    func importGlossary(_ data: Data, format: GlossaryFormat) -> Bool {
        do {
            var next = glossary
            let incoming = try GlossaryExchange.decode(data, format: format)
            for record in incoming {
                guard valid(record), record.source != record.target else { throw GlossaryExchange.Failure.record }
                next.removeAll { $0.input == record.input && $0.source == record.source && $0.target == record.target }
                next.append(record)
            }
            guard next.count <= 200 else {
                status = String(localized: "The limit of 200 phrases has been reached.")
                return false
            }
            try persist(next, name: "glossary.json")
            glossary = next
            status = String(localized: "Phrases imported: \(AppLocalization.number(incoming.count))")
            return true
        } catch is GlossaryExchange.Failure {
            status = String(localized: "The file was rejected: check the format, language codes and phrase length.")
        } catch { status = String(localized: "Unable to save exact phrases") }
        return false
    }

    func lookup(_ request: TranslationRequest) -> (PhraseRecord, String)? {
        // Автоопределение не подбирает пользовательскую пару наугад.
        guard let source = request.source?.id else { return nil }
        let match: (PhraseRecord) -> Bool = { $0.input == request.text && $0.source == source && $0.target == request.target.id }
        if let found = glossary.last(where: match) { return (found, String(localized: "Exact phrases")) }
        if memoryEnabled, request.context == .manual, let found = memory.last(where: match) { return (found, String(localized: "Translation memory")) }
        return nil
    }
    func add(input: String, output: String, source: String, target: String) {
        let record = PhraseRecord(input: input, output: output, source: source, target: target)
        guard valid(record), source != target else { status = String(localized: "Check the phrase and choose different languages (up to \(AppLocalization.number(2_000))/\(AppLocalization.number(4_000)) characters)."); return }
        var next = glossary.filter { !($0.input == input && $0.source == source && $0.target == target) }
        guard next.count < 200 else { status = String(localized: "The limit of 200 phrases has been reached."); return }
        next.append(record)
        do { try persist(next, name: "glossary.json"); glossary = next; status = String(localized: "Phrase saved") }
        catch { status = String(localized: "Unable to save exact phrases") }
    }
    func remove(_ id: UUID) {
        let next = glossary.filter { $0.id != id }
        do { try persist(next, name: "glossary.json"); glossary = next }
        catch { status = String(localized: "Unable to remove the phrase") }
    }
    func remember(_ request: TranslationRequest, result: TranslationResult) {
        guard memoryEnabled, request.context == .manual else { return }
        let record = PhraseRecord(input: request.text, output: result.text, source: result.source.id, target: result.target.id)
        guard valid(record) else { return }
        var next = memory.filter { !($0.input == record.input && $0.source == record.source && $0.target == record.target) }
        next.append(record)
        next = Array(next.suffix(500))
        memory = next
        memoryDirty = true
        scheduleMemoryWrite()
    }

    /// Файл памяти может занимать мегабайты. Записи склеиваются: серия переводов даёт одну запись через пару секунд,
    /// а при выходе и очистке `flush()` дописывает всё сразу. Запись идёт на фоновой очереди.
    private func scheduleMemoryWrite() {
        guard !memoryWriteScheduled else { return }
        memoryWriteScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.writeMemoryIfNeeded()
        }
    }
    private func writeMemoryIfNeeded() {
        memoryWriteScheduled = false
        guard memoryDirty else { return }
        memoryDirty = false
        let (bounded, trimmed) = Self.fitToByteLimit(memory)
        if trimmed { memory = bounded }
        let data = try? JSONEncoder().encode(memory)
        let url: URL?
        do { try preserveUnreadable("memory.json"); url = try file("memory.json") } catch { url = nil }
        guard let data, data.count <= Self.maximumStorageBytes, let url else {
            status = String(localized: "Unable to save translation memory")
            return
        }
        // @Sendable обязателен: иначе замыкание наследует MainActor и падает на проверке очереди.
        // Очередь последовательная, поэтому порядок записей сохраняется (последняя версия побеждает).
        Self.writer.async { @Sendable [weak self] in
            do { try PrivateStorage.write(data, to: url) }
            catch { Task { @MainActor in self?.status = String(localized: "Unable to save translation memory") } }
        }
    }
    /// Дожидается отложенных записей памяти (выход приложения, очистка, проверки).
    func flush() {
        writeMemoryIfNeeded()
        Self.writer.sync {}
    }

    func clearMemory() {
        memoryDirty = false
        flush()
        do {
            // Очистка — явная просьба удалить тексты, поэтому резервные копии памяти тоже удаляются.
            unreadable.remove("memory.json")
            try removeMemoryBackups()
            try persist([], name: "memory.json"); memory.removeAll(); status = String(localized: "Memory cleared")
        }
        catch { status = String(localized: "Unable to clear the memory file") }
    }
}

/// Пользовательские фразы не проходят через облако или языковую модель.
@MainActor
final class StoredPhraseEngine: TranslationEngine {
    let record: PhraseRecord
    let displayName: String
    init(_ record: PhraseRecord, title: String) { self.record = record; displayName = title }
    func supportedLanguages() async throws -> [TranslationLanguage] { [] }
    func readiness(for request: TranslationRequest) async throws -> TranslationReadiness { .installed(request) }
    func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        TranslationResult(requestID: request.id, text: record.output, source: TranslationLanguage(id: record.source),
                          target: request.target, engineLabel: displayName)
    }
    func cancel() {}
}
