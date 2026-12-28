// swift-tools-version: 6.2
// 6.2, а не прежний 5.9 — ради ТРЕЙТОВ: только манифест 6.2+ может отключить
// трейт зависимости (см. FluidAudio ниже; на 6.1 синтаксис принимается, но
// бинарный таргет всё равно линкуется — проверено апстримом). Язык при этом
// остаётся Swift 5 (`swiftLanguageModes` внизу): Swift 6 включил бы строгую
// проверку конкурентности на весь код приложения. Тулчейн 6.2 = Xcode 26,
// он и так обязателен (SDK macOS 26 для Liquid Glass).
import PackageDescription

let package = Package(
    name: "DOKA",
    defaultLocalization: "en",   // язык отката для неподдерживаемых языков системы
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "3.1.0"),
        // Локальные модели распознавания: Whisper через WhisperKit (Argmax OSS SDK)
        // и Parakeet V3 через FluidAudio. Обе — CoreML/ANE, macOS 15+.
        // Линия 1.2.x (28.12.2026). В 1.x два executable-продукта argmax-cli/whisperkit-cli
        // делят таргет ArgmaxCLI, и мультиарх-сборка SPM (--arch arm64 --arch
        // x86_64) падала с «duplicate key found» — поэтому DOKA долго сидела на
        // 0.18.x; с отказа от Intel сборка только arm64, и причина снята.
        // С 1.0 Hub/Tokenizers из swift-transformers встроены в ArgmaxCore —
        // отдельной зависимости на swift-transformers у WhisperKit больше нет.
        // Минорную версию поднимать отдельной правкой: release-сборка и smoke
        // Whisper Local (диктовка, файл, отмена).
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", .upToNextMinor(from: "1.2.0")),
        // ТОЧНЫЙ пин, а не линия: у FluidAudio «патч» не означает патч (между
        // 0.15.5 и 0.15.7 — 237 файлов и +28 000 строк). Обновлён с 0.15.5 на
        // 0.17.5 (5.10.2026): наш код собрался без правок; живой стенд —
        // Parakeet (диктовка и файл) и офлайновый диаризатор дают на 0.17.5 те
        // же результаты, что на 0.15.5. Заодно пришли проброс отмены в
        // диаризатор, учёт лимита спикеров и «отменённая закачка не стартует».
        //
        // 0.18.8 (28.12.2026) — замеры «до и после» в
        // DOCS/benchmarks/2026-12-28-fluidaudio-0.18.8.
        //
        // `traits: ["Diarizer"]` — из трёх трейтов по умолчанию нужен один.
        // С 0.18 диаризация стала отключаемой, и прежний `traits: []` выключил
        // бы и её. Не нужны TTS (озвучка) и NemoTextProcessing (FST-нормализация
        // текста NeMo, готовая статическая Rust-библиотека text-processing-rs):
        // текст Parakeet с ней и без неё одинаков, а в бинарник она добавляла
        // 10 МБ. Отключить трейт может только манифест 6.2+ — см. шапку файла.
        //
        // Модели диаризатора 0.17.x берёт с закреплённой ревизии: первая
        // загрузка после обновления один раз докачивает ~22 МБ (маркер
        // `.fluidaudio-revision`); 0.15.5 эти файлы тоже читает.
        //
        // Поднимать версию — только после полной проверки: `./build.sh` и
        // smoke Parakeet и диаризации.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: ["Diarizer"]),
        // Автообновление (MIT): проверка ленты, фоновое скачивание, проверка
        // подписи EdDSA и замена приложения с перезапуском. Интерфейс свой
        // (`Update/DokaUserDriver.swift`), стандартные окна Sparkle не
        // показываются. Точный пин: протокол SPUUserDriver и делегаты меняются
        // между минорными версиями. Поднимать — с ./build.sh (подпись
        // Autoupdate/Updater.app) и стендом обновления (см. Update/CLAUDE.md).
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1")
    ],
    targets: [
        .executableTarget(
            name: "DOKA",
            dependencies: [
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "Sparkle", package: "Sparkle"),
                "LlamaFramework"
            ],
            path: "Sources/DOKA",
            // Документация для Claude Code по папкам областей (см. корневой
            // CLAUDE.md → «Карта документации»). Без exclude SwiftPM считает
            // их необработанными файлами и выдаёт предупреждение; новый
            // CLAUDE.md в папке таргета добавлять сюда же.
            exclude: [
                "Agent/CLAUDE.md", "Audio/CLAUDE.md", "Lips/CLAUDE.md", "Local/CLAUDE.md",
                "Managers/CLAUDE.md", "Network/CLAUDE.md", "Paste/CLAUDE.md",
                "Storage/CLAUDE.md", "Text/CLAUDE.md", "UI/CLAUDE.md", "Update/CLAUDE.md",
                "UI/Main/CLAUDE.md", "UI/Main/Library/CLAUDE.md", "Util/CLAUDE.md"
            ],
            resources: [.process("Resources")],
            // llama.framework — ДИНАМИЧЕСКИЙ фреймворк с install name
            // `@rpath/llama.framework/...`; build.sh кладёт его в
            // Contents/Frameworks, и без этого rpath dyld его не найдёт.
            // `unsafeFlags` здесь допустимы: DOKA — корневой пакет и ничьей
            // зависимостью не является.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath",
                                           "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        // Официальный prebuilt llama.cpp (MIT) — движок локального ИИ-анализа.
        // Пин на КОНКРЕТНЫЙ bNNNNN: ежедневные сборки (теперь — пре-релизы)
        // выходят по нескольку раз в день, C-API меняется без semver. С осени
        // 2026 у ggml-org есть и стабильные релизы vX.Y.Z — это ссылка
        // (`nightly-tag.txt`) на одну из ночных сборок; пиним именно её:
        // b11429 = v0.6.0 (5.10.2026), прежние пины — b11146 (v0.5.0) и b10909. Обновление = новый url + checksum
        // (`swift package compute-checksum` = sha256 zip) + ./build.sh + smoke
        // анализа. macOS-срез у ggml-org — `macos-arm64_x86_64`; build.sh
        // вырезает из него x86_64 (`lipo -thin arm64`) и проверяет результат.
        .binaryTarget(
            name: "LlamaFramework",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b11429/llama-b11429-xcframework.zip",
            checksum: "e26a6a0a813f5760fe45834ce239d5b525e4e2442d4fd017221d9f0438383174"
        ),
        // Тесты чистой логики. Сплит на отдельную библиотеку НЕ нужен: SPM
        // тестирует executable-таргет напрямую, несмотря на top-level код
        // в main.swift (проверено). Покрывается только логика без UI, звука
        // и сети — остальное проверяется ручным smoke (см. SMOKE.md в корне
        // репозитория).
        .testTarget(
            name: "DOKATests",
            dependencies: ["DOKA"],
            path: "Tests/DOKATests",
            exclude: ["CLAUDE.md"]
        )
    ],
    // Swift 5, а не 6: манифест 6.2 ради трейтов (см. шапку), язык прежний.
    swiftLanguageModes: [.v5]
)
