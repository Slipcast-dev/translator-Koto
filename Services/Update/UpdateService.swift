import CryptoKit
import Foundation

// Логика обновления без AppKit/SwiftUI: её можно проверить отдельным harness на настоящих DMG и процессах.

/// Порядок версий: числа, затем стабильный выпуск старше alpha, затем build.
nonisolated struct AppVersion: Comparable, Sendable, Equatable {
    let major: Int
    let minor: Int
    let patch: Int
    enum Channel: Int, Sendable {
        case alpha, beta, rc, stable

        init?(label: String) {
            switch label.lowercased() {
            case "alpha": self = .alpha
            case "beta": self = .beta
            case "rc": self = .rc
            case "": self = .stable
            default: return nil
            }
        }

        var suffix: String {
            switch self {
            case .alpha: "-alpha"
            case .beta: "-beta"
            case .rc: "-rc"
            case .stable: ""
            }
        }
    }
    let channel: Channel
    let build: Int

    var display: String { "\(major).\(minor).\(patch)\(channel.suffix) (\(build))" }

    private var key: [Int] { [major, minor, patch, channel.rawValue, build] }
    static func < (left: Self, right: Self) -> Bool { left.key.lexicographicallyPrecedes(right.key) }

    /// Тег вида v0.1.0-alpha.14 или v0.2.0; build стабильного выпуска берётся из имени DMG.
    nonisolated static func parse(tag: String, assetBuild: Int? = nil) -> AppVersion? {
        let pattern = #"^v?(\d+)\.(\d+)\.(\d+)(?:-([A-Za-z]+)\.?(\d+))?$"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        func group(_ index: Int) -> String? {
            Range(match.range(at: index), in: tag).map { String(tag[$0]) }
        }
        guard let major = group(1).flatMap(Int.init), let minor = group(2).flatMap(Int.init),
              let patch = group(3).flatMap(Int.init),
              let channel = Channel(label: group(4) ?? "") else { return nil }
        let build: Int
        if let suffix = group(5) {
            guard let number = Int(suffix) else { return nil }
            build = number
        } else {
            build = assetBuild ?? 0
        }
        return AppVersion(major: major, minor: minor, patch: patch, channel: channel, build: build)
    }

    nonisolated static func bundle(_ info: [String: Any]) -> AppVersion? {
        guard let short = info["CFBundleShortVersionString"] as? String,
              let build = (info["CFBundleVersion"] as? String).flatMap(Int.init),
              let base = parse(tag: short) else { return nil }
        guard let channel = Channel(label: info["KotoReleaseChannel"] as? String ?? "") else { return nil }
        return AppVersion(major: base.major, minor: base.minor, patch: base.patch,
                          channel: channel == .stable ? base.channel : channel, build: build)
    }
}

nonisolated struct ReleaseAsset: Sendable, Equatable {
    let name: String
    let url: URL
    let size: Int64
}

nonisolated struct AppRelease: Sendable, Equatable, Identifiable {
    var id: String { tag }
    let tag: String
    let version: AppVersion
    let title: String
    let notes: String
    let page: URL
    let dmg: ReleaseAsset
    let checksums: ReleaseAsset?
    /// Подпись Ed25519 файла SHA256SUMS.txt ключом разработчика: независимый от GitHub корень доверия.
    let signature: ReleaseAsset?
    init(tag: String, version: AppVersion, title: String, notes: String, page: URL,
         dmg: ReleaseAsset, checksums: ReleaseAsset?, signature: ReleaseAsset? = nil) {
        self.tag = tag; self.version = version; self.title = title; self.notes = notes
        self.page = page; self.dmg = dmg; self.checksums = checksums; self.signature = signature
    }
}

nonisolated enum UpdateFailure: Error, Equatable {
    case network, rateLimited, badResponse, noRelease
    case tooLarge, checksumMissing, checksumMismatch, untrusted
    case mountFailed, appMissing, wrongApp, notNewer, signature
    case notWritable, helperFailed, timedOut, cancelled
}

/// Разбор релизов GitHub: только то, что нужно для выбора обновления.
nonisolated enum UpdateCatalog {
    private struct Release: Decodable {
        struct Asset: Decodable { let name: String; let browser_download_url: URL; let size: Int64 }
        let tag_name: String
        let name: String?
        let body: String?
        let draft: Bool
        let html_url: URL
        let assets: [Asset]
    }

    nonisolated static let maximumDownload: Int64 = 400 * 1_024 * 1_024

    /// Допустимы только HTTPS-хосты GitHub: ссылка из JSON не должна уводить загрузку на чужой сервер.
    nonisolated static func isTrustedHost(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.port == nil || url.port == 443,
              let host = url.host?.lowercased() else { return false }
        return host == "github.com" || host.hasSuffix(".github.com")
            || host == "githubusercontent.com" || host.hasSuffix(".githubusercontent.com")
    }

    /// Файлы выпуска берутся только из релизов этого репозитория: ссылка из JSON не должна вести
    /// в чужой репозиторий на github.com, даже если хост формально «свой».
    nonisolated static let releaseDownloadPrefix = "/slipcast-dev/translator-koto/releases/download/"

    nonisolated static func isTrustedAsset(_ url: URL) -> Bool {
        guard isTrustedHost(url), url.host?.lowercased() == "github.com", url.query == nil, url.fragment == nil else { return false }
        return url.path.lowercased().hasPrefix(releaseDownloadPrefix)
    }

    /// Возвращает самый новый выпуск, строго новее current; nil — обновлений нет.
    nonisolated static func newest(from data: Data, newerThan current: AppVersion) throws -> AppRelease? {
        guard data.count <= 2_000_000, let releases = try? JSONDecoder().decode([Release].self, from: data) else {
            throw UpdateFailure.badResponse
        }
        var best: AppRelease?
        for release in releases where !release.draft {
            guard let dmg = release.assets.first(where: { $0.name.hasSuffix(".dmg") && $0.name.contains("arm64") }),
                  isTrustedAsset(dmg.browser_download_url), dmg.size > 0, dmg.size <= maximumDownload else { continue }
            let assetBuild = buildNumber(inAssetName: dmg.name)
            // Имя из JSON станет именем файла ещё до проверки подписи: допускается только простое имя.
            guard isSafeAssetName(dmg.name),
                  let version = AppVersion.parse(tag: release.tag_name, assetBuild: assetBuild),
                  version > current else { continue }
            let sums = release.assets.first(where: { $0.name == "SHA256SUMS.txt" })
                .flatMap { isTrustedAsset($0.browser_download_url) && $0.size <= 65_536 ? $0 : nil }
            let signature = release.assets.first(where: { $0.name == "SHA256SUMS.txt.sig" })
                .flatMap { isTrustedAsset($0.browser_download_url) && $0.size <= 1_024 ? $0 : nil }
            let candidate = AppRelease(
                tag: release.tag_name, version: version, title: release.name ?? release.tag_name,
                notes: summary(release.body ?? ""), page: release.html_url,
                dmg: ReleaseAsset(name: dmg.name, url: dmg.browser_download_url, size: dmg.size),
                checksums: sums.map { ReleaseAsset(name: $0.name, url: $0.browser_download_url, size: $0.size) },
                signature: signature.map { ReleaseAsset(name: $0.name, url: $0.browser_download_url, size: $0.size) })
            if best == nil || candidate.version > best!.version { best = candidate }
        }
        return best
    }

    nonisolated static func isSafeAssetName(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}\.dmg\z"#, options: .regularExpression) != nil
    }

    /// Koto-0.1.0-14-arm64-preview-ci.dmg → 14.
    nonisolated static func buildNumber(inAssetName name: String) -> Int? {
        guard let expression = try? NSRegularExpression(pattern: #"^Koto-\d+\.\d+\.\d+-(\d+)-arm64"#),
              let match = expression.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
              let range = Range(match.range(at: 1), in: name) else { return nil }
        return Int(name[range])
    }

    /// Краткое описание: заметки двуязычные («Русский.» и «English.»), выбирается язык интерфейса;
    /// Markdown-разметка и ссылки убираются, длина ограничивается.
    nonisolated static func summary(_ body: String, language: String = Bundle.main.preferredLocalizations.first ?? "en") -> String {
        var text = body
        if let english = text.range(of: "**English.**") {
            text = language == "ru" ? String(text[..<english.lowerBound]) : String(text[english.upperBound...])
        }
        text = text.replacingOccurrences(of: "**Русский.**", with: "")
        // [название](адрес) → название
        text = text.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        let plain = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#*>`- \t")) }
            .filter { !$0.isEmpty && !$0.hasPrefix("gh attestation") && !$0.hasPrefix("--") }
            .joined(separator: "\n")
        return plain.count <= 700 ? plain : String(plain.prefix(700)) + "…"
    }

    /// Строка SHA256SUMS: «<hex>  <имя файла>».
    nonisolated static func expectedHash(in sums: String, fileName: String) -> String? {
        for line in sums.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "*" })
            if parts.count == 2, parts[1] == fileName, parts[0].count == 64,
               parts[0].allSatisfy(\.isHexDigit) { return parts[0].lowercased() }
        }
        return nil
    }
}

/// Запуск внешних утилит с жёстким тайм-аутом: зависший hdiutil/codesign не должен блокировать приложение.
nonisolated enum UpdateProcess {
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async throws -> (status: Int32, output: String) {
        try await withCheckedThrowingContinuation { continuation in
            let job = Job(continuation)
            DispatchQueue.global().async { job.execute(executable, arguments, timeout: timeout) }
        }
    }

    private final class Job: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<(status: Int32, output: String), Error>?
        private var expired = false
        init(_ continuation: CheckedContinuation<(status: Int32, output: String), Error>) { self.continuation = continuation }

        private func finish(_ result: Result<(status: Int32, output: String), Error>) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(with: result)
        }

        func execute(_ executable: String, _ arguments: [String], timeout: TimeInterval) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            do { try process.run() } catch { finish(.failure(UpdateFailure.helperFailed)); return }
            // Сначала просим процесс завершиться, затем гарантированно возвращаем ошибку, даже если труба удерживается потомком.
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [self] in
                lock.lock(); expired = true; lock.unlock()
                if process.isRunning { process.terminate() }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout + 3) { [self] in finish(.failure(UpdateFailure.timedOut)) }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            lock.lock(); let timedOut = expired && process.terminationReason == .uncaughtSignal; lock.unlock()
            finish(timedOut ? .failure(UpdateFailure.timedOut)
                   : .success((process.terminationStatus, String(decoding: data.prefix(65_536), as: UTF8.self))))
        }
    }
}

nonisolated enum UpdateInstaller {
    /// Скрипт-помощник: ждёт выхода приложения, меняет bundle атомарными mv и запускает новую версию.
    /// При любом сбое возвращает прежнюю копию. При немедленном перезапуске прежняя копия удаляется
    /// только после маркера MARKER; при отложенном обновлении (RELAUNCH=0) она сохраняется рядом как
    /// `.Koto-previous-*.app` до первого успешного запуска новой версии (confirmLaunch).
    /// Аргументы передаются отдельно, без интерполяции в shell.
    nonisolated static let swapScript = """
    #!/bin/sh
    PID="$1"; NEW="$2"; TARGET="$3"; RELAUNCH="$4"; MARKER="$5"; OPENER="$6"; LIMIT="$7"
    i=0
    while kill -0 "$PID" 2>/dev/null; do
      i=$((i+1))
      if [ "$i" -gt 300 ]; then rm -rf "$NEW"; rm -f "$0"; exit 1; fi
      sleep 0.1
    done
    DIR="$(/usr/bin/dirname "$TARGET")"
    OLD="$DIR/.Koto-previous-$$.app"
    if ! /bin/mv "$TARGET" "$OLD"; then
      /bin/rm -rf "$NEW"
      if [ "$RELAUNCH" = "1" ]; then "$OPENER" "$TARGET"; fi
      /bin/rm -f "$0"; exit 1
    fi
    if ! /bin/mv "$NEW" "$TARGET"; then
      /bin/mv "$OLD" "$TARGET"
      /bin/rm -rf "$NEW"
      if [ "$RELAUNCH" = "1" ]; then "$OPENER" "$TARGET"; fi
      /bin/rm -f "$0"; exit 1
    fi
    if [ "$RELAUNCH" != "1" ]; then /bin/rm -f "$MARKER" "$0"; exit 0; fi
    /bin/rm -f "$MARKER"
    started=0
    if "$OPENER" "$TARGET"; then
      i=0
      while [ "$i" -lt "$LIMIT" ]; do
        if [ -f "$MARKER" ]; then started=1; break; fi
        i=$((i+1))
        sleep 1
      done
    fi
    if [ "$started" = "1" ]; then
      /bin/rm -rf "$OLD"
    else
      /bin/mv "$TARGET" "$TARGET.failed-$$" && /bin/mv "$OLD" "$TARGET" && /bin/rm -rf "$TARGET.failed-$$"
      "$OPENER" "$TARGET"
    fi
    /bin/rm -f "$MARKER" "$0"
    """

    nonisolated static var updatesDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/dev.slipcast.koto/Updates", isDirectory: true)
    }
    nonisolated static let launchMarkerName = "launched.marker"
    nonisolated static let previousBackupPrefix = ".Koto-previous-"

    /// Новая версия подтверждает успешный запуск: пишет маркер для немедленного обновления
    /// и удаляет резервные копии отложенного обновления рядом с bundle.
    nonisolated static func confirmLaunch(workDirectory: URL = updatesDirectory,
                                          bundleURL: URL = Bundle.main.bundleURL) {
        var metadata = stat()
        if lstat(workDirectory.path, &metadata) == 0 {
            do {
                try PrivateStorage.ensureDirectory(workDirectory)
                try PrivateStorage.write(Data(), to: workDirectory.appendingPathComponent(launchMarkerName))
            } catch { return } // Без маркера помощнику ещё может понадобиться резервная копия.
        } else if errno != ENOENT { return }
        let parent = bundleURL.deletingLastPathComponent()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: parent.path) else { return }
        for name in names where name.hasPrefix(previousBackupPrefix) && name.hasSuffix(".app") {
            try? FileManager.default.removeItem(at: parent.appendingPathComponent(name))
        }
    }

    /// KotoUpdatePublicKey: один или несколько ключей base64 через запятую. Новый ключ добавляется
    /// в выпуске, подписанном старым; после обновления пользователей старый ключ удаляется.
    nonisolated static func publicKeys(from value: String) -> Data? {
        let parts = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let keys = parts.compactMap { Data(base64Encoded: $0) }.filter { $0.count == 32 }
        return keys.isEmpty || keys.count != parts.count ? nil : keys.reduce(Data(), +)
    }

    /// Проверяет подпись разработчика под SHA256SUMS.txt (Ed25519, ключ вшит в приложение),
    /// затем SHA-256 загруженного DMG по этому файлу. Без ключа или подписи установка отклоняется.
    nonisolated static func verify(dmg: URL, release: AppRelease, checksums: Data?, signature: Data?,
                                   publicKey: Data?) throws {
        guard let checksums else { throw UpdateFailure.checksumMissing }
        // publicKey может содержать несколько ключей по 32 байта подряд: так выполняется ротация.
        guard let publicKey, let signature, signature.count <= 1_024,
              !publicKey.isEmpty, publicKey.count % 32 == 0, publicKey.count <= 32 * 4,
              let raw = Data(base64Encoded: String(decoding: signature, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)),
              stride(from: 0, to: publicKey.count, by: 32).contains(where: { offset in
                  let bytes = publicKey.dropFirst(offset).prefix(32)
                  return (try? Curve25519.Signing.PublicKey(rawRepresentation: Data(bytes)))?
                      .isValidSignature(raw, for: checksums) == true
              }) else { throw UpdateFailure.untrusted }
        guard let checksumsText = String(data: checksums, encoding: .utf8),
              let expected = UpdateCatalog.expectedHash(in: checksumsText, fileName: release.dmg.name) else {
            throw UpdateFailure.checksumMissing
        }
        guard let handle = try? FileHandle(forReadingFrom: dmg) else { throw UpdateFailure.badResponse }
        defer { try? handle.close() }
        var digest = SHA256()
        var total: Int64 = 0
        while let block = try? handle.read(upToCount: 1_048_576), !block.isEmpty {
            digest.update(data: block)
            total += Int64(block.count)
            if total > UpdateCatalog.maximumDownload { throw UpdateFailure.tooLarge }
        }
        guard total == release.dmg.size else { throw UpdateFailure.checksumMismatch }
        let actual = digest.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == expected else { throw UpdateFailure.checksumMismatch }
    }

    /// Монтирует DMG, проверяет приложение и копирует его рядом с текущим для атомарной замены.
    /// Возвращает путь подготовленной копии. DMG всегда отсоединяется.
    nonisolated static func stage(dmg: URL, workDirectory: URL, target: URL, current: AppVersion,
                                  bundleIdentifier: String) async throws -> URL {
        let parent = target.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else { throw UpdateFailure.notWritable }
        try PrivateStorage.ensureDirectory(workDirectory)
        let mount = workDirectory.appendingPathComponent("mount-" + UUID().uuidString, isDirectory: true)
        try PrivateStorage.ensureDirectory(mount)
        defer { _ = rmdir(mount.path) }
        // Монтирование на занятой системе иногда отказывает с первого раза: три попытки с короткой паузой.
        var attached = false
        for attempt in 1...3 where !attached {
            let attach = try await UpdateProcess.run("/usr/bin/hdiutil",
                ["attach", "-nobrowse", "-readonly", "-noverify", "-noautoopen", "-mountpoint", mount.path, dmg.path], timeout: 120)
            attached = attach.status == 0
            if !attached {
                // Вывод hdiutil попадает в stderr: без него причину отказа монтирования не установить.
                let size = (try? FileManager.default.attributesOfItem(atPath: dmg.path)[.size] as? NSNumber)?.int64Value ?? -1
                fputs("hdiutil attach failed (\(attempt)/3, status \(attach.status), dmg \(size) bytes): \(attach.output)\n", stderr)
                if attempt < 3 { try await Task.sleep(for: .seconds(2)) }
            }
        }
        guard attached else { throw UpdateFailure.mountFailed }
        func detach() async {
            _ = try? await UpdateProcess.run("/usr/bin/hdiutil", ["detach", mount.path, "-force"], timeout: 60)
        }
        do {
            let app = mount.appendingPathComponent("Koto.app")
            guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else {
                throw UpdateFailure.appMissing
            }
            guard let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                  info["CFBundleIdentifier"] as? String == bundleIdentifier else { throw UpdateFailure.wrongApp }
            guard let version = AppVersion.bundle(info), version > current else { throw UpdateFailure.notNewer }
            let check = try await UpdateProcess.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path], timeout: 120)
            guard check.status == 0 else { throw UpdateFailure.signature }
            let staged = parent.appendingPathComponent(".Koto-update-" + UUID().uuidString + ".app", isDirectory: true)
            do {
                let copy = try await UpdateProcess.run("/usr/bin/ditto", [app.path, staged.path], timeout: 300)
                guard copy.status == 0 else { throw UpdateFailure.helperFailed }
            } catch {
                try? FileManager.default.removeItem(at: staged)
                throw error
            }
            await detach()
            return staged
        } catch {
            await detach()
            throw error
        }
    }

    /// Запускает помощника отдельным процессом: он переживёт завершение приложения.
    nonisolated static func launchSwap(staged: URL, target: URL, processID: Int32, relaunch: Bool,
                                       workDirectory: URL, opener: String = "/usr/bin/open",
                                       launchTimeoutSeconds: Int = 60) throws {
        try PrivateStorage.ensureDirectory(workDirectory)
        let script = workDirectory.appendingPathComponent("swap-" + UUID().uuidString + ".sh")
        try PrivateStorage.write(Data(swapScript.utf8), to: script)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path, String(processID), staged.path, target.path, relaunch ? "1" : "0",
                             workDirectory.appendingPathComponent(launchMarkerName).path, opener,
                             String(launchTimeoutSeconds)]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch {
            try? FileManager.default.removeItem(at: script)
            throw UpdateFailure.helperFailed
        }
    }
}
