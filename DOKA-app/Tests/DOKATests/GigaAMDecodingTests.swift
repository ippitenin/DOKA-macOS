import XCTest
@testable import DOKA

/// Чистая логика GigaAM: язык, нарезка длинной записи и цикл RNNT.
final class GigaAMDecodingTests: XCTestCase {

    // MARK: - Язык

    /// Русский всегда идёт смесью с английским: иначе «Let's do it» посреди
    /// русской фразы выходит кириллицей.
    func testRussianIsMixedWithEnglish() throws {
        let codes = try XCTUnwrap(GigaAMLanguage.known("ru"))
        let vector = GigaAMLanguage.vector(codes)
        XCTAssertEqual(vector.count, 32)
        XCTAssertEqual(vector[1], 0.5)
        XCTAssertEqual(vector[2], 0.5)
        XCTAssertEqual(vector.reduce(0, +), 1)
    }

    func testOtherLanguagesGoAsIs() throws {
        let vector = GigaAMLanguage.vector(try XCTUnwrap(GigaAMLanguage.known("de")))
        XCTAssertEqual(vector[16], 1)
        XCTAssertEqual(vector.reduce(0, +), 1)
    }

    /// «Авто» и незнакомый модели язык решает первый проход.
    func testUnknownLanguageIsDetected() {
        XCTAssertNil(GigaAMLanguage.known(nil))
        XCTAssertNil(GigaAMLanguage.known("uk"))
        XCTAssertNil(GigaAMLanguage.known("zh"))
        XCTAssertEqual(GigaAMLanguage.vector([])[0], 1)
    }

    func testRussianTextDetection() {
        for text in ["Встретимся завтра в 10 утра.", "Открой Figma и посмотри, что там с Design System.", "Ёлка."] {
            XCTAssertTrue(GigaAMLanguage.isRussian(text), text)
        }
        for text in ["Let's do it tomorrow morning.", "Domani mattina abbiamo una riunione.",
                     "Ертең таңертең кездесіп, келесі тоқсанның бюджетін талқылаймыз.",
                     "Сёння ўвечары сустрэнемся.", "2, 3.", ""] {
            XCTAssertFalse(GigaAMLanguage.isRussian(text), text)
        }
    }

    /// Каждое место вектора — у своего языка, место 0 занято автоопределением.
    func testLanguageSlotsAreDistinct() {
        let slots = Array(GigaAMModelSpec.languageSlots.values)
        XCTAssertEqual(slots.count, 21)
        XCTAssertEqual(Set(slots).count, slots.count)
        XCTAssertFalse(slots.contains(GigaAMModelSpec.autoSlot))
        XCTAssertTrue(slots.allSatisfy { $0 < GigaAMModelSpec.languageSlotCount })
    }

    // MARK: - Раскладка по окнам

    private let rate = GigaAMModelSpec.sampleRate

    /// Вероятности речи по шагам 40 мс: (длительность в секундах, вероятность).
    private func probabilities(_ parts: [(seconds: Double, speech: Float)]) -> [Float] {
        parts.flatMap { [Float](repeating: $0.speech, count: Int(($0.seconds * 25).rounded())) }
    }

    private func plan(_ parts: [(seconds: Double, speech: Float)]) -> [GigaAMWindows.Window] {
        let values = probabilities(parts)
        return GigaAMWindows.plan(speech: values, samples: values.count * GigaAMWindows.step)
    }

    /// Секунды записи, которые дошли до модели.
    private func kept(_ windows: [GigaAMWindows.Window]) -> Double {
        Double(windows.reduce(0) { $0 + $1.sampleCount }) / Double(rate)
    }

    /// Длинная пауза сжимается до 0,4 с, короткая остаётся как была.
    func testLongPausesAreCompressed() {
        let windows = plan([(5, 1), (3, 0), (4, 1), (0.52, 0), (2, 1)])
        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(kept(windows), 5 + 0.4 + 4 + 0.52 + 2, accuracy: 0.001)
        XCTAssertEqual(windows[0].ranges.count, 2)
        // Вторая фраза начиналась на 8-й секунде записи, в окне — на 5,4.
        XCTAssertEqual(windows[0].time(at: 5.4), 8, accuracy: 0.001)
        XCTAssertEqual(windows[0].time(at: 1), 1, accuracy: 0.001)
    }

    /// Инварианты на любой записи: окна не длиннее 30 с и не пустые, куски
    /// идут по возрастанию без нахлёста, речь доходит вся.
    func testPlanInvariants() {
        for _ in 0..<40 {
            var parts: [(seconds: Double, speech: Float)] = []
            for _ in 0..<Int.random(in: 1...30) {
                parts.append((Double.random(in: 0.2...50), 1))
                parts.append((Double.random(in: 0.1...8), 0))
            }
            let values = probabilities(parts), windows = plan(parts)
            var previous = 0
            var covered = [Bool](repeating: false, count: values.count)
            for window in windows {
                XCTAssertGreaterThan(window.sampleCount, 0)
                XCTAssertLessThanOrEqual(window.sampleCount, GigaAMModelSpec.windowSamples)
                for range in window.ranges {
                    XCTAssertGreaterThanOrEqual(range.lowerBound, previous, "нахлёст")
                    previous = range.upperBound
                    for index in (range.lowerBound / GigaAMWindows.step)..<(range.upperBound / GigaAMWindows.step) {
                        covered[index] = true
                    }
                }
            }
            XCTAssertTrue(zip(values, covered).allSatisfy { $0 == 0 || $1 }, "потеряна речь: \(parts)")
        }
    }

    /// Шёпот детектор оценивает в 0,4–0,9, тишину и шум — около 0,01.
    func testWhisperIsSpeechAndNoiseIsNot() {
        XCTAssertEqual(kept(plan([(1, 0.01), (4, 0.3), (1, 0.01)])), 4.4, accuracy: 0.001)
        XCTAssertTrue(plan([(20, 0.02)]).isEmpty)
        // Щелчок на 80 мс — не речь.
        XCTAssertTrue(plan([(3, 0), (0.08, 1), (3, 0)]).isEmpty)
    }

    /// Речь без пауз длиннее окна режется там, где детектор слышит паузу.
    func testContinuousSpeechIsCutInThePause() {
        let windows = plan([(22, 1), (0.4, 0), (24, 1)])
        XCTAssertEqual(windows.count, 2)
        let cut = Double(windows[0].ranges[0].upperBound) / Double(rate)
        XCTAssertTrue((22.0...22.4).contains(cut), "разрез на \(cut) с")
        XCTAssertEqual(kept(windows), 46.4, accuracy: 0.001)
    }

    func testEmptyRecording() {
        XCTAssertTrue(GigaAMWindows.plan(speech: [], samples: 0).isEmpty)
    }

    /// Детектор не видит последние доли шага: они уходят модели, а окно не
    /// выходит за конец записи.
    func testTailAfterLastStep() {
        let values = probabilities([(1, 1)])
        XCTAssertEqual(GigaAMWindows.plan(speech: values, samples: 25 * 640 + 300).map(\.ranges), [[0..<(25 * 640 + 300)]])
        XCTAssertEqual(GigaAMWindows.plan(speech: values, samples: 25 * 640 - 300).map(\.ranges), [[0..<(25 * 640 - 300)]])
    }

    // MARK: - RNNT

    /// Подставная модель: на каждом кадре выдаёт заданные токены подряд.
    /// Состояние — все принятые токены: видно, что цикл продвигает его ровно
    /// один раз на токен.
    private struct Script: GigaAMStepper {
        let frames: [[Int]]
        func initial() -> [Int] { [] }
        func advance(_ state: [Int], token: Int) -> [Int] { state + [token] }
        func best(frame: Int, state: [Int]) -> Int {
            let before = frames[..<frame].reduce(0) { $0 + min($1.count, 3) }
            let position = state.count - before
            return position < frames[frame].count ? frames[frame][position] : 99
        }
    }

    func testGreedyDecodingKeepsOrderAndFrames() throws {
        let script = Script(frames: [[], [7], [], [8, 9], []])
        let result = try GigaAMDecoder.greedy(frames: 5, stepper: script, blank: 99)
        XCTAssertEqual(result, [.init(token: 7, frame: 1), .init(token: 8, frame: 3), .init(token: 9, frame: 3)])
        XCTAssertTrue(try GigaAMDecoder.greedy(frames: 0, stepper: script, blank: 99).isEmpty)
    }

    /// Кадр, на котором модель не останавливается, не вешает цикл.
    func testSymbolsPerFrameAreLimited() throws {
        let script = Script(frames: [[1, 2, 3, 4, 5], [6]])
        let result = try GigaAMDecoder.greedy(frames: 2, stepper: script, blank: 99)
        XCTAssertEqual(result.map(\.token), [1, 2, 3, 6])
    }

    func testCancellationStopsDecoding() async {
        let task = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try GigaAMDecoder.greedy(frames: 1, stepper: Script(frames: [[1]]), blank: 99)
                return false
            } catch { return error is CancellationError }
        }
        let cancelled = await task.value
        XCTAssertTrue(cancelled)
    }
}
