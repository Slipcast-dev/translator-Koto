# Koto 3.2.0

**Русский.** Koto 3.2.0 (сборка 25) для Apple Silicon и macOS 26+. DMG подписан ad hoc. Qwen устанавливается отдельно из настроек приложения. Chrome и Safari используют версию расширений 0.2.0. После обновления Koto установите расширение Chrome из настроек ещё раз и перезагрузите его в браузере.

- Локальный runtime выгружается после простоя. Ошибки транспорта и отмена останавливают пакетный перевод.
- Chrome и Safari собирают видимый текст за границами родителя. Отмена в браузерном мосту учитывает UUID независимо от регистра.
- Чтение ключа перед облачным запросом выполняется в фоне. Новый запрос отменяет предыдущий вызов того же движка. Горячие клавиши освобождаются вместе со своим сервисом.
- Установщик различает каналы alpha, beta и rc, проверяет рабочий каталог и записывает маркер запуска в приватное хранилище.
- CI проверяет закреплённые исходники llama.cpp, скрипты и оба расширения.

[Статус и проверки](STATUS.md).

**English.** Koto 3.2.0 (build 25) for Apple Silicon and macOS 26+. The DMG is ad hoc signed. Install Qwen from app settings. Chrome and Safari use extension version 0.2.0. After updating Koto, reinstall the Chrome extension from Settings and reload it in the browser.

- The local runtime shuts down after it becomes idle. Transport errors and cancellation stop batch translation.
- Chrome and Safari collect visible text outside the parent element. Browser bridge cancellation accepts UUIDs in either case.
- Keychain reads before cloud requests run off the main actor. A new request cancels the previous call on the same engine. Hotkeys are released with their service.
- The updater distinguishes alpha, beta and rc channels, validates its working directory and writes the launch marker through private storage.
- CI verifies the pinned llama.cpp source tree, scripts and both extensions.

[Status and checks](STATUS.en.md).
