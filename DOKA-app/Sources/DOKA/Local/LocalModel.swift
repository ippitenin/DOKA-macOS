import Foundation

/// Локальная модель распознавания речи (on-device, без сети после скачивания).
/// В `SettingsStore.providerID` кодируется как `"local:<rawValue>"` — третий
/// формат рядом с `"builtin"` и `"custom:<uuid>"`.
enum LocalModel: String, CaseIterable, Identifiable {
    // Порядок кейсов — порядок в «Сервисе» и в «Распознать заново».
    case whisper    // OpenAI Whisper large-v3-turbo через WhisperKit (CoreML/ANE)
    case gigaam     // GigaAM Multilingual v2 (Сбер), свой движок (CoreML/GPU)
    case parakeet   // NVIDIA Parakeet TDT 0.6b v3 через FluidAudio (CoreML/ANE)

    var id: String { rawValue }

    /// Значение для `SettingsStore.providerID`.
    var providerID: String { "local:\(rawValue)" }

    /// Имя модели без пометки «(Local)» — там, где локальность уже понятна из
    /// контекста: строка статуса скачивания на онбординге. Не локализуется по
    /// той же причине, что и `title`.
    var plainTitle: String {
        switch self {
        case .whisper: return "Whisper Large v3 Turbo"
        case .gigaam: return "GigaAM Multilingual v2"
        case .parakeet: return "Parakeet TDT 0.6B v3"
        }
    }

    /// Название в UI и метка сервиса в истории. Намеренно не локализуется
    /// (как `AppLanguage.title`): имя собственное, одинаково на всех языках.
    /// Соответствует фактическим моделям: у Whisper вариант large-v3-turbo,
    /// у Parakeet — TDT 0.6B v3 (без «Turbo» — его у NVIDIA нет).
    /// Выводится из `plainTitle`, чтобы два имени не разъехались; строка
    /// побайтово та же, что была литералом, — записи истории (через
    /// `providerTagForHistory`) остаются совместимыми.
    var title: String { "\(plainTitle) (Local)" }

    /// Имя модели для поля `model` записей истории и метаданных.
    var modelName: String {
        switch self {
        case .whisper: return "whisper-large-v3-turbo"
        case .gigaam: return "gigaam-multilingual-v2"
        case .parakeet: return "parakeet-tdt-0.6b-v3"
        }
    }

    /// Примерный размер скачивания — только для подписи в UI до скачивания
    /// (после — показывается реальный размер на диске).
    var approxDownloadBytes: Int64 {
        switch self {
        case .whisper: return 1_600_000_000
        case .gigaam: return GigaAMModelSpec.totalBytes
        case .parakeet: return 480_000_000
        }
    }


    /// Вариант в репозитории argmaxinc/whisperkit-coreml. «v20240930» — дата
    /// релиза large-v3-turbo, то есть это и есть турбо-версия (дефолт
    /// WhisperKit для M-маков, ~1.6 ГБ полной точности).
    static let whisperKitVariant = "openai_whisper-large-v3-v20240930"

    /// Знает ли модель язык распознавания (код из `TranscriptionLanguage`).
    /// «Авто» и Whisper — всегда да: у него почти сотня языков.
    func supports(language code: String) -> Bool {
        guard code != "auto" else { return true }
        switch self {
        case .whisper: return true
        case .gigaam: return GigaAMModelSpec.languageSlots[code] != nil
        case .parakeet: return Self.parakeetLanguages.contains(code)
        }
    }

    /// Языки Parakeet TDT 0.6B v3 (карточка модели NVIDIA).
    private static let parakeetLanguages: Set<String> = [
        "bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de", "el", "hu", "it", "lv", "lt",
        "mt", "pl", "pt", "ro", "ru", "sk", "sl", "es", "sv", "uk"
    ]

    /// Какую модель включает «Локальная модель» в онбординге: ту, что была
    /// выбрана до ухода в облако, иначе уже скачанную, иначе Whisper.
    static func onboardingChoice(last: LocalModel?, isDownloaded: (LocalModel) -> Bool) -> LocalModel {
        last ?? allCases.first(where: isDownloaded) ?? .whisper
    }

    /// Разбор `providerID`; nil — не локальный сервис.
    static func from(providerID: String) -> LocalModel? {
        guard providerID.hasPrefix("local:") else { return nil }
        return LocalModel(rawValue: String(providerID.dropFirst("local:".count)))
    }
}
