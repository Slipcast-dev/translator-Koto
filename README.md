**Русский** | [English](README.en.md)

Текущий выпуск: **3.2.0**, Chrome **0.2.0**.

<p align="center"><img src="Docs/assets/banner.png" alt="Koto — Translate. Stay in flow. Native macOS translator by Slipcast-Dev" width="100%"></p>
<p align="center"><a href="https://github.com/Slipcast-dev/translator-Koto/releases/latest"><img alt="Версия 3.2.0" src="https://flat.badgen.net/badge/release/3.2.0/efb366"></a> <img alt="macOS 26+" src="https://flat.badgen.net/badge/macOS/26%2B/333333"> <img alt="Apple Silicon" src="https://flat.badgen.net/badge/architecture/arm64/333333"> <img alt="Swift 6" src="https://flat.badgen.net/badge/Swift/6/F05138"> <a href="https://github.com/Slipcast-dev/translator-Koto/stargazers"><img alt="Звёзды" src="https://flat.badgen.net/github/stars/Slipcast-dev/translator-Koto?color=efb366&icon=github"></a> <a href="https://github.com/Slipcast-dev/translator-Koto/releases"><img alt="Скачивания" src="https://flat.badgen.net/github/assets-dl/Slipcast-dev/translator-Koto?color=efb366&icon=github"></a></p>

# Koto · Slipcast-Dev

Нативный переводчик для macOS: текст, выделение и область экрана, локальные движки и расширения Chrome и Safari. **Native macOS translation, built around your flow.**

**[Скачать DMG](https://github.com/Slipcast-dev/translator-Koto/releases/download/v3.2.0/Koto-3.2.0-25-arm64.dmg)** · [Chrome 0.2.0 ZIP](https://github.com/Slipcast-dev/translator-Koto/releases/download/v3.2.0/Koto-Chrome-0.2.0.zip) · [Релизы](https://github.com/Slipcast-dev/translator-Koto/releases) · [Установка](Docs/INSTALLATION.md) · [Сборка](Docs/BUILDING.md) · [Статус](Docs/STATUS.md)

> Выпуск для Apple Silicon. Подпись ad hoc, без Apple Developer ID/notarization: macOS может блокировать запуск.

[Проектная документация](Docs/project/01-overview.md)

## Возможности

| Возможность | Реализация |
| --- | --- |
| Ручной перевод | Apple Translation на устройстве; опциональная Qwen |
| Выделение | Accessibility, `⌃⌥⌘T` по умолчанию |
| OCR области | Vision на Mac, `⌃⌥⌘R` по умолчанию |
| Live | Живой перевод, `⌃⌥⌘L` по умолчанию; метка с движком и кнопкой «Остановить»; длительные испытания впереди |
| Горячие клавиши | Все три сочетания меняются в настройках |
| Chrome и Safari | Перевод выделения и видимого текста, по желанию — и при прокрутке (Safari: сборка проверена, работа в Safari не проверена) |
| Длинные тексты | Qwen и облако показывают готовые части и прогресс |
| Обновление | Проверка и автоматическая установка из GitHub Releases по кнопке в настройках |
| Инструменты | Точные фразы с импортом и экспортом (JSON, CSV), добровольная память, озвучивание и локальные пояснения |
| Облако | Google/Yandex адаптеры с ключом в Keychain; реальные аккаунты не аттестованы |

## Без встроенной модели

**В Git, приложении и DMG нет весов моделей.** Для Qwen нажмите **«Установить модель»** в настройках. Выбрана **Qwen3 4B Instruct 2507 · Q4_K_M**: около **2,50 GB**, Apache 2.0, минимум 8 GiB RAM. Загрузка проверяется по размеру и SHA-256; есть прогресс, отмена и удаление. Веса сохраняются только в пользовательском Application Support, вне проекта. [Выбор и качество модели →](Docs/MODELS.md)

Apple Translation использует системные языковые ресурсы. При их недоступности Koto предлагает явную подготовку. Если системный framework отказывает после успешной проверки ресурсов, Koto сохраняет определённую языковую пару и предлагает ту же явную подготовку.

## Приватность

Выделение и OCR требуют разрешений macOS; снимки не сохраняются. Браузер передаёт текст по действию пользователя и не заменяет исходные DOM text nodes. Облачная отправка capture/browser/Live требует отдельных переключателей. Автоматического перехода в облако нет. Память по умолчанию выключена. [Подробности →](Docs/PRIVACY.md)

## Сборка

```sh
git clone --recurse-submodules https://github.com/Slipcast-dev/translator-Koto.git
cd translator-Koto
./script/build_local_runtime.sh
./script/build_native_host.sh
KOTO_CONFIGURATION=Release ./script/build_and_run.sh --build-only
python3 script/package_release.py
```

Нужны Xcode с подходящим macOS SDK, Swift 6, Apple Silicon и Python 3. Runtime собирается из закреплённого llama.cpp. Модель при сборке не скачивается. [Инструкция →](Docs/BUILDING.md)

## Проверки и ограничения

Непостоянная внутренняя причина первоначального отказа Apple framework не установлена. Исправлена обработка отказа в Koto. Live endurance, sleep/wake, macOS 26 и часть внешних интеграций ещё требуют приёмки.

[Сообщить об ошибке](https://github.com/Slipcast-dev/translator-Koto/issues/new/choose) · [Участие](CONTRIBUTING.md) · [Безопасность](SECURITY.md) · [Изменения](CHANGELOG.md)

© 2026 **Slipcast-Dev**. Все права защищены: собственный код Koto распространяется по [проприетарной лицензии](LICENSE) — изменять и распространять его без письменного согласия автора нельзя; использовать официальные релизы на своих устройствах можно. [Правила сообщества](CODE_OF_CONDUCT.md). Сторонние компоненты сохраняют свои [лицензии](THIRD_PARTY_NOTICES.md).

### Автоматические Swift-проверки

`bash script/test_swift_ci.sh` запускает 14 детерминированных прогонов (10 shell-наборов, прямые harness Live и миграции настроек, проверку обновления на настоящих DMG и клиент моста Safari) и Python-проверку длинного пути bridge, без модели и разрешений экрана. GitHub Actions выполняет этот же набор и сборку приложения на arm64/macOS 26. Scheme содержит только app target; `xcodebuild test` не является точкой запуска этих проверок. Локальный запуск на macOS 27 не подтверждает совместимость с macOS 26 до фактического результата CI.

Локальный runtime использует приватный Unix-сокет; перед любым запросом приложение проверяет UID и parent PID подключённого процесса на том же соединении. Мост Chrome: native host проверяет UID приложения на сокете, а само приложение принимает клиента по токену и origin расширения в каталоге 0700. Токен и текст не отправляются неподтверждённому серверу.

Файлы выпуска собираются из исходников и подтверждены attestation. Проверка скачанного файла: `gh attestation verify PATH --repo Slipcast-dev/translator-Koto --signer-workflow Slipcast-dev/translator-Koto/.github/workflows/build-artifacts.yml --source-ref refs/heads/main`. Выпуск создаётся автоматически: смена `CURRENT_PROJECT_VERSION` в `Config/Product.xcconfig` на `main` запускает сборку, attestation и публикацию релиза ([процесс](Docs/BUILDING.md#выпуск)).
