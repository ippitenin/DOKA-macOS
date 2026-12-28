import Foundation
import WhisperKit

/// Whisper large-v3-turbo поверх WhisperKit (CoreML: ANE/GPU/CPU).
/// Импорт WhisperKit намеренно ограничен этим файлом — у пакета свои
/// `TranscriptionResult`/`TranscriptionSegment`, не путать с типами DOKA.
@MainActor
final class WhisperLocalEngine: LocalTranscriptionEngine {
    let model = LocalModel.whisper
    private var whisperKit: WhisperKit?

    func load() async throws {
        guard whisperKit == nil else { return }
        let config = WhisperKitConfig(
            model: LocalModel.whisperKitVariant,
            downloadBase: LocalModelStore.whisperBase,
            modelFolder: LocalModelStore.whisperModelFolder.path,
            computeOptions: Self.encoderNeedsGPU(
                chip: SystemInfo.current().processor,
                macOS: ProcessInfo.processInfo.operatingSystemVersion.majorVersion
            ) ? ModelComputeOptions(audioEncoderCompute: .cpuAndGPU) : nil,
            verbose: false,
            logLevel: .error,
            prewarm: true,
            load: true,
            download: false
        )
        whisperKit = try await WhisperKit(config)
    }

    /// Нужен ли энкодеру GPU вместо Neural Engine. На M1–M3 с macOS 27 Core ML
    /// молча отдаёт процессору модели больше 1 ГБ, отправленные на Neural
    /// Engine, а энкодер Whisper как раз такой (Apple FB26029651, обход из
    /// заметок WhisperKit 1.2.0). На остальных чипах — прежний Neural Engine.
    nonisolated static func encoderNeedsGPU(chip: String, macOS: Int) -> Bool {
        guard macOS >= 27 else { return false }
        // «Apple M1», «Apple M2 Pro», «Apple M3 Max»; «Apple M10» — не M1.
        let words = chip.split(separator: " ")
        return words.contains("M1") || words.contains("M2") || words.contains("M3")
    }

    /// Настройки декодера, общие для диктовки и файла. Отдельной функцией ради
    /// теста: без двух неочевидных значений ниже текст портится молча.
    nonisolated static func decodingOptions(language: String?, wordTimestamps: Bool) -> DecodingOptions {
        DecodingOptions(
            task: .transcribe,
            language: language,          // nil — автоопределение
            // Без этого флага «Авто» НЕ автоопределение: при включённом
            // префилле (по умолчанию) WhisperKit подставляет английский, и
            // русская речь выходила английским ПЕРЕВОДОМ — и в диктовке с
            // языком «Авто», и в файле. Проверено на 0.18, 1.1 и 1.2: с флагом
            // русская фраза даёт русский текст и `language == "ru"`.
            detectLanguage: language == nil,
            skipSpecialTokens: true,
            wordTimestamps: wordTimestamps,
            // С 1.2 по умолчанию 1 с: речь в окне обязана начаться в первую
            // секунду. После паузы в несколько десятков секунд это не так, и
            // фраза пропадала целиком: на 27-минутной записи с паузами 105
            // потерянных слов против 59 без ограничения (на 1.1 был nil).
            maxInitialTimestamp: nil,
            chunkingStrategy: .vad
        )
    }

    /// Общий вызов декодера для диктовки и файла. Возврат false из колбэка
    /// просит декодер остановиться — Esc не ждёт конца инференса; результат
    /// отменённой задачи отбрасывается вызывающим.
    private func run(wavURL: URL, language: String?,
                     wordTimestamps: Bool) async throws -> [TranscriptionResult] {
        guard let whisperKit else { throw LocalEngineError.modelMissing }
        let results = try await whisperKit.transcribe(
            audioPath: wavURL.path,
            decodeOptions: Self.decodingOptions(language: language, wordTimestamps: wordTimestamps),
            callback: { _ in Task.isCancelled ? false : nil }
        )
        try Task.checkCancellation()
        return results
    }

    func transcribeDictation(wavURL: URL, language: String?) async throws -> String {
        // Пословные тайм-коды диктовке не нужны — лишнее DTW-выравнивание.
        let results = try await run(wavURL: wavURL, language: language, wordTimestamps: false)
        let text = results.map(\.text)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw TranscriptionClient.ClientError.emptyText }
        return text
    }

    func transcribeFile(wavURL: URL, language: String?) async throws -> LocalFileTranscription {
        // Слова нужны перенарезке детализации.
        let results = try await run(wavURL: wavURL, language: language, wordTimestamps: true)

        var segments: [TranscriptSegment] = []
        var words: [TranscriptWord] = []
        for result in results {
            for segment in result.segments {
                let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                segments.append(TranscriptSegment(speaker: nil,
                                                  start: Double(segment.start),
                                                  end: Double(segment.end),
                                                  text: text))
                for word in segment.words ?? [] {
                    let wordText = word.word.trimmingCharacters(in: .whitespaces)
                    guard !wordText.isEmpty else { continue }
                    words.append(TranscriptWord(text: wordText,
                                                start: Double(word.start),
                                                end: Double(word.end)))
                }
            }
        }
        let fullText = segments.map(\.text).joined(separator: " ")
        guard !fullText.isEmpty else { throw TranscriptionClient.ClientError.emptyText }
        return LocalFileTranscription(fullText: fullText,
                                      language: results.first?.language,
                                      segments: segments,
                                      words: words)
    }

    func unload() {
        whisperKit = nil
    }
}
