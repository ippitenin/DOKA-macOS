import Foundation

/// Язык для GigaAM. Модель принимает вектор: одно место на язык, можно
/// смесь. Это подсказка, а не запрет: в режиме одного русского английские
/// вставки пишутся кириллицей («Лэтс ду ит»), в смеси ru + en — латиницей
/// («Let's do it»). Проверено стендом 28.12.2026 на 14 смешанных фразах;
/// на 160 записях чистого русского смесь ошибок не добавила.
enum GigaAMLanguage {
    static let russianMix = ["ru", "en"]

    /// Языки, известные заранее; nil — язык решает первый проход модели.
    /// Незнакомый модели код (украинский, китайский) — тоже nil.
    static func known(_ code: String?) -> [String]? {
        guard let code, GigaAMModelSpec.languageSlots[code] != nil else { return nil }
        return code == "ru" ? russianMix : [code]
    }

    /// Вектор языка: доли поровну, пустой список — автоопределение.
    static func vector(_ codes: [String]) -> [Float] {
        var vector = [Float](repeating: 0, count: GigaAMModelSpec.languageSlotCount)
        let slots = codes.compactMap { GigaAMModelSpec.languageSlots[$0] }
        guard !slots.isEmpty else {
            vector[GigaAMModelSpec.autoSlot] = 1
            return vector
        }
        for slot in slots { vector[slot] += 1 / Float(slots.count) }
        return vector
    }

    /// Русский ли текст первого прохода. По алфавиту, а не через
    /// `NLLanguageRecognizer`: тот принимает часть коротких русских фраз за
    /// казахские и болгарские (см. `RecognitionCheck`). Смесь ru + en нельзя
    /// включать наугад: итальянскую и польскую речь она пишет кириллицей.
    static func isRussian(_ text: String) -> Bool {
        guard RecognitionCheck.script(of: text) == .cyrillic else { return false }
        return text.lowercased().unicodeScalars.allSatisfy { scalar in
            !(0x0400...0x04FF).contains(scalar.value)
                || (0x0430...0x044F).contains(scalar.value) || scalar == "ё"
        }
    }
}

/// Раскладка записи по окнам модели (30 с) по вероятностям детектора речи.
///
/// ЛОВУШКА, ради которой это не простая нарезка: если внутри окна есть
/// длинная пауза или сменился говорящий, модель молча теряет фразы целиком.
/// Стенд 28.12.2026: на склейке 80 дикторов FLEURS (15 минут) без детектора
/// пропадало 214 слов из 1529, с ним — 15, как по одной фразе. По громкости
/// паузы искать нельзя: порог, который видит их в шумной комнате, выбрасывает
/// тихих собеседников и шёпот. Поэтому речь находит детектор самих авторов
/// GigaAM, длинные паузы сжимаются до 0,4 с, а речь укладывается в окна
/// плотно — вызовов энкодера втрое меньше, чем по одной фразе на окно.
enum GigaAMWindows {
    /// Шаг детектора: 4 кадра признаков, 40 мс.
    static let step = 4 * GigaAMFeatures.hop

    /// Пороги ниже авторских 0,5 / 0,35: на них шёпот наполовину пропадает
    /// (вероятность у него 0,4–0,9). У тишины и шума она обычно около 0,01.
    private static let speechThreshold: Float = 0.1
    private static let silenceThreshold: Float = 0.05

    private static let stepsPerSecond = GigaAMModelSpec.sampleRate / step
    private static let windowSteps = GigaAMModelSpec.windowSamples / step
    /// Остальные числа — авторские (`segment_audio_file`): речь короче 0,1 с
    /// не речь, пауза до 0,7 с — часть фразы, по краям остаётся по 0,2 с.
    private static let minSpeechSteps = stepsPerSecond / 10 + 1
    private static let pauseSteps = stepsPerSecond * 7 / 10
    private static let paddingSteps = stepsPerSecond / 5

    /// Окно модели: куски записи встык. Время внутри окна не совпадает со
    /// временем записи — переводит `time(at:)`.
    struct Window: Equatable {
        /// Диапазоны отсчётов записи, по возрастанию.
        let ranges: [Range<Int>]

        var sampleCount: Int { ranges.reduce(0) { $0 + $1.count } }

        /// Время записи по времени внутри окна, секунды.
        func time(at offset: TimeInterval) -> TimeInterval {
            let rate = Double(GigaAMModelSpec.sampleRate)
            var rest = offset * rate
            for range in ranges {
                if rest < Double(range.count) { return (Double(range.lowerBound) + rest) / rate }
                rest -= Double(range.count)
            }
            return Double(ranges.last?.upperBound ?? 0) / rate
        }
    }

    /// Разложить запись из `samples` отсчётов. Пусто — речи в ней нет.
    static func plan(speech probabilities: [Float], samples: Int) -> [Window] {
        var windows: [[Range<Int>]] = []
        var room = 0
        for piece in phrases(probabilities).flatMap({ split($0, probabilities) }) {
            if piece.count > room || windows.isEmpty {
                windows.append([])
                room = windowSteps
            }
            windows[windows.count - 1].append(piece)
            room -= piece.count
        }
        return windows.map { pieces in
            Window(ranges: pieces.map { piece in
                // Хвост записи короче шага детектор не видит — отдаём его модели.
                let end = piece.upperBound == probabilities.count ? samples : piece.upperBound * step
                return (piece.lowerBound * step)..<min(end, samples, (piece.lowerBound + windowSteps) * step)
            })
        }
    }

    /// Фразы с полями, в шагах: речь, между которой паузы не длиннее 0,7 с.
    private static func phrases(_ probabilities: [Float]) -> [Range<Int>] {
        var phrases: [Range<Int>] = []
        var start: Int?
        func close(_ end: Int) {
            guard let begin = start else { return }
            start = nil
            guard end - begin >= minSpeechSteps else { return }
            if let last = phrases.last, begin - last.upperBound <= pauseSteps {
                phrases[phrases.count - 1] = last.lowerBound..<end
            } else {
                phrases.append(begin..<end)
            }
        }
        for (index, probability) in probabilities.enumerated() {
            if probability >= speechThreshold {
                if start == nil { start = index }
            } else if probability < silenceThreshold {
                close(index)
            }
        }
        close(probabilities.count)
        return phrases.map {
            max(0, $0.lowerBound - paddingSteps)..<min(probabilities.count, $0.upperBound + paddingSteps)
        }
    }

    /// Речь без пауз длиннее окна режется там, где детектор увереннее всего
    /// слышит паузу, — в последних 40 % окна, чтобы не плодить огрызки.
    private static func split(_ piece: Range<Int>, _ probabilities: [Float]) -> [Range<Int>] {
        let span = stepsPerSecond / 5
        var result: [Range<Int>] = []
        var rest = piece
        while rest.count > windowSteps {
            var best = 0, bestLevel = Float.infinity
            for start in (rest.lowerBound + windowSteps * 6 / 10)...(rest.lowerBound + windowSteps - span) {
                let level = probabilities[start..<(start + span)].reduce(0, +)
                // При равенстве — более позднее место: окно длиннее.
                if level <= bestLevel { (best, bestLevel) = (start + span / 2, level) }
            }
            result.append(rest.lowerBound..<best)
            rest = best..<rest.upperBound
        }
        result.append(rest)
        return result
    }
}

/// Шаги RNNT: предсказатель и объединяющая сеть. Протокол — чтобы цикл
/// проверялся тестами без модели.
protocol GigaAMStepper {
    associatedtype State
    /// Состояние до первого токена.
    func initial() throws -> State
    /// Состояние после токена.
    func advance(_ state: State, token: Int) throws -> State
    /// Самый вероятный символ кадра (включая пустой).
    func best(frame: Int, state: State) throws -> Int
}

enum GigaAMDecoder {
    struct Emission: Equatable {
        let token: Int
        let frame: Int
    }

    /// Жадный RNNT: на кадре токены идут, пока модель не выдаст пустой
    /// символ, но не больше `maxSymbols` (как у авторов — иначе цикл на
    /// одном кадре может не закончиться).
    static func greedy<S: GigaAMStepper>(
        frames: Int, stepper: S,
        blank: Int = GigaAMModelSpec.blankToken,
        maxSymbols: Int = GigaAMModelSpec.maxSymbolsPerFrame
    ) throws -> [Emission] {
        guard frames > 0 else { return [] }
        var emissions: [Emission] = []
        var state = try stepper.initial()
        for frame in 0..<frames {
            // Esc не ждёт конца окна.
            if frame % 32 == 0 { try Task.checkCancellation() }
            for _ in 0..<maxSymbols {
                let token = try stepper.best(frame: frame, state: state)
                guard token != blank else { break }
                emissions.append(Emission(token: token, frame: frame))
                state = try stepper.advance(state, token: token)
            }
        }
        return emissions
    }
}
