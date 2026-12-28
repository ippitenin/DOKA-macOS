import Foundation

/// Сборка слов с тайм-кодами из токенов распознавания — общая для Parakeet и
/// GigaAM.
enum TokenWords {
    /// Токены → слова. Начало слова — токен с «▁» (метка sentencepiece) ИЛИ
    /// с пробелом в начале: FluidAudio отдаёт токены уже декодированными
    /// («␣При», «вет», «,»), и при проверке одного «▁» весь текст файла
    /// склеивался в ОДНО слово — без пословных тайм-кодов запись не резалась
    /// по предложениям, а спикеры сшивались только по перекрытию. Пунктуация
    /// приходит отдельными токенами и приклеивается к текущему слову.
    static func words(from tokens: [(token: String, start: TimeInterval, end: TimeInterval)]) -> [TranscriptWord] {
        var words: [TranscriptWord] = []
        var current = ""
        var start: TimeInterval = 0
        var end: TimeInterval = 0
        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                words.append(TranscriptWord(text: trimmed, start: start, end: end))
            }
            current = ""
        }
        for token in tokens {
            let isWordStart = token.token.hasPrefix("▁") || token.token.hasPrefix(" ")
            let piece = token.token.replacingOccurrences(of: "▁", with: " ")
            if isWordStart || current.trimmingCharacters(in: .whitespaces).isEmpty {
                flush()
                current = piece
                start = token.start
            } else {
                current += piece
            }
            end = token.end
        }
        flush()
        return words
    }
}
