# Handoff для ИИ-агентов (Codex / Claude Code / Antigravity)

**Проект:** Koto (`dev.slipcast.koto`) · **Текущая версия:** `3.0.1` (build `24`) · **Расширения:** `0.1.7`  
**Дата актуализации:** 2026-12-01 · **Ветка:** `main`

Этот файл предназначен для быстрого и безошибочного подхвата разработки любым ИИ-агентом (OpenAI Codex, Claude Code, Google Antigravity) без повторного полного сканирования репозитория.

---

## 1. Быстрый контекст

- **Что это:** нативный переводчик для macOS 26+ (Apple Silicon, Swift 6, strict concurrency `complete`, default isolation `MainActor`) с локальными движками (Apple Translation + `llama.cpp` / Qwen3 4B), опциональными облачными адаптерами (Google/Yandex) и расширениями Chrome + Safari.
- **Инструкции владельца:** локальный (ignored) файл `AGENTS.md` в корне `Koto/`. Ключевые правила:
  - `../Lingo-Recovered` — справочный read-only архив; **не менять и не удалять**.
  - Веса моделей **никогда** не попадают в Git, DMG или LFS.
  - Комментарии к новому коду — на русском (причины и ограничения).
  - Документация `ru`/`en` обновляется синхронно (`README`, `CHANGELOG`, `Docs/STATUS`, `Docs/RELEASE-*`).
  - Коммит, push, релиз и удаление данных — только по явному поручению пользователя.
  - Лицензия собственного кода — проприетарная (`LICENSE`); копии до `alpha.15` включительно остаются на условиях MIT.

## 2. Что уже сделано в `3.0.1` (по итогам аудита 2026-12-01)

Все 6 программных замечаний аудита закрыты и покрыты регрессионными тестами:

1. **P1 · `Services/Product/TranslationStore.swift`:** введён единый лимит `maximumStorageBytes = 8_388_608` (8 MiB) на чтение и запись, двоичное усечение старых записей памяти (`fitToByteLimit`) и автоматическое восстановление legacy-файлов до 32 MiB с компактной перезаписью.
2. **P1 · `Services/Update/UpdateService.swift` + `Tests/UpdateTests.swift`:** при отложенном обновлении (`RELAUNCH != 1`) прежний bundle сохраняется рядом как `.Koto-previous-<pid>.app` и удаляется только в `UpdateInstaller.confirmLaunch(...)` после подтверждённого запуска новой версии.
3. **P2 · `Services/Capture/SelectionCaptureService.swift` + `Features/Capture/CaptureCoordinator.swift`:** запасной `Cmd+C` отключён при активном облачном движке; при локальном захвате принимается только ровно одно изменение буфера (`before + 1`), а восстановление не затирает более новую копию пользователя.
4. **P2 · `BrowserExtension/background.js` + `SafariExtension/background.js`:** `collectVisible` использует `TreeWalker` с фильтром (`FILTER_REJECT` для скрытых и закадровых контейнеров) и не обрывается после 20 000 узлов.
5. **P2 · `Services/Cloud/CloudTranslationEngine.swift` + `Services/Local/LocalTranslationEngine.swift`:** реальная пакетная отправка (`q`/`texts` до 16 фрагментов за один HTTP-запрос в облаке; JSON-массив `translations` до 8 коротких фрагментов с построчным fallback в Qwen).
6. **P3 · `.swiftlint.yml` + `Tests/BrowserLocalizationTests.mjs`:** `SafariExtension` добавлен в SwiftLint (`97` файлов, 0 нарушений); добавлены общие тесты длинных страниц (25 000 узлов) для Chrome и Safari и тесты пакетного режима Safari.

## 3. Карта критичных модулей

| Область | Файлы |
|---|---|
| Точка входа и жизненный цикл | `App/KotoApp.swift`, `App/KotoAppDelegate.swift` |
| Маршрутизация и приватность | `Services/Translation/RoutingTranslationEngine.swift`, `Core/Translation/TranslationPrivacy.swift` |
| Чанкинг и защита URL | `Core/Translation/TranslationChunker.swift` |
| Локальный runtime (`llama.cpp`) | `Services/Local/LocalRuntimeSupervisor.swift`, `LocalGenerationService.swift`, `LocalTranslationEngine.swift`, `NativeTools/RuntimeLauncher.cpp` |
| Облачные адаптеры | `Services/Cloud/CloudTranslationEngine.swift` |
| Захват и Live | `Features/Capture/CaptureCoordinator.swift`, `Services/Capture/SelectionCaptureService.swift`, `ScreenOCRService.swift`, `Features/Live/InPlaceTranslation.swift`, `QuickTranslator.swift` |
| Словарь и память | `Services/Product/TranslationStore.swift`, `GlossaryExchange.swift`, `Support/PrivateStorage.swift` |
| Мост и расширения | `Services/Browser/BrowserBridgeServer.swift`, `NativeHost/HostMain.swift`, `BrowserExtension/background.js`, `SafariExtension/{background.js,SafariWebExtensionHandler.swift,SafariBridgeClient.swift}` |
| Обновления | `Services/Update/UpdateService.swift`, `UpdateModel.swift` |
| Конфиг и CI | `Config/Product.xcconfig`, `.swiftlint.yml`, `.github/workflows/{validate.yml,build-artifacts.yml,codeql.yml}` |

## 4. Команды сборки, проверки и выпуска

Запускать из корня `Koto/`:

```sh
# Быстрые валидаторы (без Xcode)
python3 -B script/validate_repository.py
python3 -B script/validate_localization.py
python3 -B script/verify_runtime_source.py
python3 -B -m unittest discover -s Tests -p LocalizationCatalogTests.py
node --experimental-vm-modules --test Tests/BrowserLocalizationTests.mjs
swiftlint lint --strict --config .swiftlint.yml

# Полный детерминированный набор Swift-тестов (14 прогонов)
# Примечание: в песочницах macOS swift-plugin-server (@Observable) требует запуска вне sandbox-exec.
bash script/test_swift_ci.sh

# Сборка runtime, native host, Release-приложения и упаковка
./script/build_local_runtime.sh
./script/build_native_host.sh
KOTO_CONFIGURATION=Release ./script/build_and_run.sh --build-only
python3 script/package_release.py
python3 script/package_browser.py
```

**Выпуск релиза на GitHub:**
1. Обновить `MARKETING_VERSION` и увеличить `CURRENT_PROJECT_VERSION` в `Config/Product.xcconfig` (и `version` в `BrowserExtension/manifest.json`, `SafariExtension/manifest.json` при изменениях в расширениях).
2. Создать `Docs/RELEASE-<version>.md` (двуязычные заметки выпуска).
3. Обновить `CHANGELOG.md`/`.en.md`, `Docs/STATUS.md`/`.en.md`, `README.md`/`.en.md`.
4. Отправить в `main` — workflow `.github/workflows/build-artifacts.yml` сам соберёт артефакты, прогонит все тесты, подпишет `SHA256SUMS.txt` ключом Ed25519 (`KOTO_UPDATE_SIGNING_KEY`), создаст attestation, тег `v<version>` и GitHub Release. **Тег вручную не создавать.**

## 5. Открытые риски и следующие шаги

- **P1 (внешний этап):** подпись Developer ID и notarization Apple (сейчас ad hoc; для контролируемого распространения уже поддержан `--identity` с привязкой к отпечатку сертификата).
- **Живая приёмка:** интерактивная проверка на macOS 26, длительные испытания Live (энергопотребление, sleep/wake), реальное включение и перевод в Safari, реальные аккаунты Google/Yandex, замер реальной задержки и качества пакетного перевода на Qwen3 4B.
- **Рефакторинг (P3, опционально):** вынести общую логику `collectVisible` / `groupSegments` / `translatePage` из `BrowserExtension/background.js` и `SafariExtension/background.js` в общий модуль сборки расширений (после проверки в живом Safari).
- **Улучшения продукта:** редактирование записей глоссария прямо в UI, опциональное шифрование памяти переводов ключом из Keychain, перепроверка CVE при обновлении `ThirdParty/llama.cpp`.
