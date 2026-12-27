# Handoff для ИИ-агентов (Codex / Claude Code / Antigravity)

**Проект:** Koto (`dev.slipcast.koto`) · **Текущая версия:** `3.2.0` (build `25`) · **Расширения:** `0.2.0`
**Ветка:** `main`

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

## 2. Изменения выпуска 3.2.0

- Фоновый runtime выгружается после освобождения слота инференса. Построчный повтор нужен только при непригодном ответе модели.
- Cloud читает Keychain вне главного актора и отменяет старую операцию при повторном вызове.
- Браузерные workers берут общий модуль из BrowserExtension/page-translation.js. Навигационная привязка остаётся в адаптерах.
- Updater различает каналы предварительного выпуска. Рабочий каталог, точка монтирования и маркер используют PrivateStorage.
- Проверка gitlink, закреплённого дерева llama.cpp, обоих workers и Bash-скриптов входит в CI.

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

# Полный детерминированный набор Swift-тестов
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
