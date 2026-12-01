# Koto 3.0.1

**Русский.** Выпуск для Apple Silicon, macOS 26+. Подпись ad hoc, без Apple Developer ID и notarization: macOS может блокировать запуск. Веса моделей в DMG не входят. Расширения Chrome и Safari — 0.1.7: после обновления Koto установите расширение Chrome из настроек ещё раз и перезагрузите его в браузере.

**Исправлено.** Единый байтовый лимит (8 MiB) на чтение и запись памяти переводов с усечением старых записей и автоматическим восстановлением ранее записанных файлов больше 8 MiB. При отложенном обновлении («Позже») прежняя версия приложения сохраняется рядом как `.Koto-previous-*.app` до подтверждённого первого запуска новой версии.

**Безопасность и оптимизация.** Запасной захват выделения через ⌘C отключён при активном облачном движке; при локальном захвате не читаются и не затираются параллельные копии буфера обмена. Расширения Chrome и Safari отсекают скрытые и закадровые поддеревья и больше не пропускают видимый текст на длинных страницах (> 20 000 узлов). Облачный и локальный движки отправляют короткие фрагменты реальными пакетами (`q`/`texts` и JSON-массив `translations`). Добавлена проектная документация в `Документация/`.

**Проверки.** Автотесты (89 регрессионных проверок Swift, 23 теста Chrome/Safari, 12 тестов локализации, SwiftLint `--strict` на 97 файлах включая `SafariExtension`, валидаторы репозитория и `llama.cpp`) проходят: [статус](STATUS.md).

Файлы выпуска собираются из исходников workflow GitHub и подтверждаются attestation:

```sh
gh attestation verify PATH --repo Slipcast-dev/translator-Koto \
  --signer-workflow Slipcast-dev/translator-Koto/.github/workflows/build-artifacts.yml \
  --source-ref refs/heads/main
```

**English.** Release for Apple Silicon, macOS 26+. Ad hoc signed, without Apple Developer ID or notarization: macOS may block launch. The DMG contains no model weights. The Chrome and Safari extensions are 0.1.7: after updating Koto, reinstall the Chrome extension from Settings and reload it in the browser.

**Fixed.** Unified 8 MiB byte limit for reading and writing translation memory with oldest-entry trimming and automatic recovery of previously written files larger than 8 MiB. Deferred updates ("Later") now keep the previous app bundle alongside as `.Koto-previous-*.app` until the new version confirms its first launch.

**Security and performance.** The ⌘C selection fallback is disabled when a cloud engine is active; local capture ignores concurrent extra clipboard writes and never overwrites a newer user copy. Both Chrome and Safari extensions prune hidden and offscreen subtrees and no longer miss visible text on long pages (> 20,000 nodes). Cloud and local engines now send short fragments in real batches (`q`/`texts` and a JSON `translations` array). Added project documentation under `Документация/`.

**Verification.** Automated checks (89 Swift regression checks, 23 Chrome/Safari extension tests, 12 localization tests, SwiftLint `--strict` across 97 files including `SafariExtension`, repository and `llama.cpp` validators) pass: [status](STATUS.en.md).

Release files are built from source by a GitHub workflow and carry attestations; verify with the command above.
