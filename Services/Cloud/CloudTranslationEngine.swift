import Foundation
import NaturalLanguage
import Security

// Сообщения разрешаются через Foundation, чтобы меню, ошибки и SwiftUI использовали один язык.

/// Секрет принадлежит одному провайдеру; UI никогда не загружает существующий ключ в поле.
enum ProviderKeychain {
    static func query(_ provider: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "dev.slipcast.koto.cloud", kSecAttrAccount as String: provider]
    }
    static func read(_ provider: String) throws -> String {
        var query = query(provider)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else {
            throw TranslationFailure.engineIssue(String(localized: "Save the selected provider’s API key in Settings."))
        }
        return key
    }
    /// Проверка наличия записи без чтения секрета: не вызывает запрос доступа к Keychain.
    static func exists(_ provider: String) -> Bool {
        var query = query(provider)
        query[kSecReturnData as String] = false
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }
    static func save(_ key: String, provider: String) throws {
        let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.utf8.count <= 4096, !clean.contains("\n"), !clean.contains("\r") else {
            throw TranslationFailure.engineIssue(String(localized: "Check the API key format."))
        }
        let data = Data(clean.utf8)
        // Обновление передаёт те же атрибуты, что создание. В legacy macOS Keychain
        // accessibility class может игнорироваться; строгие device-only гарантии
        // потребуют Data Protection Keychain и подходящей подписанной identity.
        let attributes: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(query(provider) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(provider)
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw CocoaError(.fileWriteNoPermission) }
        } else if status != errSecSuccess { throw CocoaError(.fileWriteNoPermission) }
    }
    static func remove(_ provider: String) throws {
        let status = SecItemDelete(query(provider) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CocoaError(.fileWriteNoPermission) }
    }
}

/// Запрещаем redirects: заголовок авторизации не должен попасть на другой сервер.
private final class CloudRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}

@MainActor
final class CloudTranslationEngine: TranslationEngine {
    enum Provider: String { case google, yandex }
    private let provider: Provider
    /// Одна сессия на процесс: URLSession удерживает делегата до invalidate, а мост Chrome
    /// создаёт движок на каждый запрос. Per-instance сессии накапливались бы до выхода приложения.
    /// Сессия не хранит cookies, кэш и состояние запроса, поэтому общий экземпляр безопасен.
    private static let session = URLSession(configuration: sessionConfiguration(),
                                            delegate: CloudRedirectGuard(), delegateQueue: nil)
    private var session: URLSession { Self.session }
    private var operation: Task<TranslationResult, Error>?
    private var operationID: UUID?
    var displayName: String { provider == .google ? "Google Cloud" : "Yandex Cloud" }
    init(_ provider: Provider) { self.provider = provider }
    /// Системный proxy/PAC наследуется; cookies/cache и redirects не переносят секреты.
    static func sessionConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil; config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        // nil сохраняет системный proxy/PAC; TLS и запрет redirects остаются обязательными.
        // Отключение proxy допустимо для локального транспорта, но ломает облако в корпсети.
        config.timeoutIntervalForRequest = 45; config.timeoutIntervalForResource = 50
        return config
    }
    func supportedLanguages() async throws -> [TranslationLanguage] {
        // Общий набор с локальной моделью и расширениями; оба провайдера поддерживают эти языки.
        TranslationLanguage.commonIdentifiers
            .map { TranslationLanguage(id: $0) }.sorted { $0.displayName < $1.displayName }
    }
    func readiness(for request: TranslationRequest) async throws -> TranslationReadiness {
        // Секрет читается один раз, непосредственно перед отправкой; здесь достаточно наличия записи.
        guard ProviderKeychain.exists(provider.rawValue) else {
            throw TranslationFailure.engineIssue(String(localized: "Save the selected provider’s API key in Settings."))
        }
        return .installed(request)
    }
    /// Размер одного запроса к провайдеру в байтах UTF-8: заметно ниже лимитов Google и Yandex (10 000 символов).
    nonisolated static let chunkBytes = 4_000
    nonisolated static let maximumAttempts = 3

    /// Повторяются только перегрузка и временные сбои: 429 и 5xx. Пауза растёт (1, 2 с), `Retry-After` учитывается до 8 с.
    nonisolated static func retryDelay(status: Int, retryAfter: String?, attempt: Int) -> Duration? {
        guard attempt < maximumAttempts, status == 429 || (500...599).contains(status) else { return nil }
        let requested = retryAfter.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        return .seconds(min(8, max(0, requested ?? Double(1 << (attempt - 1)))))
    }

    private nonisolated static let maximumBatchItems = 16

    /// Группирует подряд идущие текстовые фрагменты в пакеты в пределах лимита байт и числа строк,
    /// сохраняя все пробелы и переносы (`.literal`) на своих местах.
    nonisolated static func batchPieces(_ pieces: [TranslationPiece], maximumBytes: Int = chunkBytes,
                                        maximumItems: Int = maximumBatchItems) -> [([TranslationPiece], [String])] {
        var batches: [([TranslationPiece], [String])] = []
        var index = 0
        while index < pieces.count {
            var group: [TranslationPiece] = []
            var texts: [String] = []
            var bytes = 0
            while index < pieces.count {
                switch pieces[index] {
                case .literal:
                    group.append(pieces[index])
                    index += 1
                case .text(let part):
                    let cost = part.utf8.count
                    if !texts.isEmpty && (texts.count >= maximumItems || bytes + cost > maximumBytes) { break }
                    group.append(pieces[index])
                    texts.append(part)
                    bytes += cost
                    index += 1
                    continue
                }
                if index < pieces.count, case .text(let next) = pieces[index],
                   !texts.isEmpty && (texts.count >= maximumItems || bytes + next.utf8.count > maximumBytes) { break }
            }
            batches.append((group, texts))
        }
        return batches
    }

    private func sendBatch(_ texts: [String], request: TranslationRequest, key: String)
        async throws -> [(text: String, detected: String?)] {
        let endpoint = provider == .google ? "https://translation.googleapis.com/language/translate/v2"
            : "https://translate.api.cloud.yandex.net/translate/v2/translate"
        guard let url = URL(string: endpoint) else { throw TranslationFailure.failed }
        var http = URLRequest(url: url)
        http.httpMethod = "POST"
        http.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        var body: [String: Any]
        if provider == .google {
            http.setValue(key, forHTTPHeaderField: "X-goog-api-key")
            // Google Translate v2 принимает массив `q` и возвращает переводы в том же порядке.
            body = ["q": texts, "target": request.target.id, "format": "text"]
            if let source = request.source { body["source"] = source.id }
        } else {
            // API-key сервисного аккаунта: folderId не передаётся, согласно REST reference.
            http.setValue("Api-Key " + key, forHTTPHeaderField: "Authorization")
            body = ["texts": texts, "targetLanguageCode": request.target.id, "format": "PLAIN_TEXT"]
            if let source = request.source { body["sourceLanguageCode"] = source.id }
        }
        http.httpBody = try JSONSerialization.data(withJSONObject: body)
        var attempt = 1
        while true {
            let data: Data
            let response: URLResponse
            do { (data, response) = try await session.data(for: http) }
            catch let error as URLError where attempt < Self.maximumAttempts
                && [.timedOut, .networkConnectionLost, .notConnectedToInternet].contains(error.code) {
                try await Task.sleep(for: .seconds(Double(1 << (attempt - 1))))
                attempt += 1
                continue
            }
            try Task.checkCancellation()
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status != 200 {
                if let delay = Self.retryDelay(status: status,
                    retryAfter: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After"), attempt: attempt) {
                    try await Task.sleep(for: delay)
                    attempt += 1
                    continue
                }
                // Ответ сервиса может содержать пользовательский текст: не показываем сырое тело.
                let message = [401: String(localized: "API key rejected."), 403: String(localized: "Check the key permissions and API access."),
                               429: String(localized: "Provider quota exhausted. Try again later.")][status]
                    ?? String(localized: "Cloud service unavailable (HTTP \(status)).")
                throw TranslationFailure.engineIssue(message)
            }
            guard data.count <= 1_048_576,
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw TranslationFailure.failed }
            let container = provider == .google ? (object["data"] as? [String: Any] ?? [:]) : object
            guard let items = container["translations"] as? [[String: Any]], items.count == texts.count else {
                throw TranslationFailure.failed
            }
            var results: [(text: String, detected: String?)] = []
            results.reserveCapacity(items.count)
            for item in items {
                guard let translated = item[provider == .google ? "translatedText" : "text"] as? String, !translated.isEmpty else {
                    throw TranslationFailure.failed
                }
                let lang = item[provider == .google ? "detectedSourceLanguage" : "detectedLanguageCode"] as? String
                results.append((translated, lang))
            }
            return results
        }
    }

    func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        try await translate(request, progress: { _ in })
    }

    func translate(_ request: TranslationRequest, progress: @escaping TranslationProgressHandler) async throws -> TranslationResult {
        let key = try ProviderKeychain.read(provider.rawValue)
        let task = Task { () throws -> TranslationResult in
            // Длинный текст уходит пакетами в пределах chunkBytes; пробелы и переносы сохраняются буквально.
            var output = ""
            var detected: String?
            let pieces = TranslationChunker.pieces(request.text, maximumBytes: Self.chunkBytes)
            let total = pieces.filter { if case .text = $0 { true } else { false } }.count
            var completed = 0
            progress(TranslationProgress(completed: 0, total: total, partialText: ""))
            for (group, texts) in Self.batchPieces(pieces) {
                try Task.checkCancellation()
                if texts.isEmpty {
                    for piece in group { output += piece.original }
                    continue
                }
                let answers = try await sendBatch(texts, request: request, key: key)
                var textCursor = 0
                for piece in group {
                    switch piece {
                    case .literal(let separator): output += separator
                    case .text:
                        output += answers[textCursor].text
                        detected = detected ?? answers[textCursor].detected
                        textCursor += 1
                    }
                }
                completed += answers.count
                try Task.checkCancellation()
                progress(TranslationProgress(completed: completed, total: total, partialText: output))
            }
            guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranslationFailure.failed }
            let guessed = detected ?? LanguageDetector.detect(request.text, among: TranslationLanguage.commonIdentifiers)
            guard let source = request.source ?? guessed.map({ TranslationLanguage(id: $0) }) else {
                throw TranslationFailure.unableToIdentify
            }
            return TranslationResult(requestID: request.id, text: output, source: source, target: request.target)
        }
        operation = task; operationID = request.id
        defer { if operationID == request.id { operation = nil; operationID = nil } }
        do { return try await task.value }
        catch is CancellationError { throw TranslationFailure.cancelled }
        catch let e as URLError where e.code == .cancelled { throw TranslationFailure.cancelled }
        catch let failure as TranslationFailure { throw failure }
        catch { throw TranslationFailure.engineIssue(String(localized: "Unable to connect to the cloud provider.")) }
    }
    func cancel() { operation?.cancel(); operation = nil; operationID = nil }
}
