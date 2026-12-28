import XCTest
@testable import DOKA

/// Лог-мел для GigaAM. Модель обучена на признаках авторов, и расхождение
/// ничем себя не выдаёт: распознавание просто становится хуже. Эталонные
/// числа посчитаны авторским `example_infer.py` на том же сигнале.
final class GigaAMFeaturesTests: XCTestCase {

    /// 0,25 с: два тона и нарастающий по частоте свип.
    private let signal: [Float] = (0..<4000).map { index in
        let n = Double(index)
        return Float(0.3 * sin(2 * .pi * 440 * n / 16000)
                     + 0.1 * sin(2 * .pi * 3000 * n / 16000)
                     + 0.05 * sin(2 * .pi * (100 + 0.5 * n) * n / 16000))
    }

    func testMatchesReferenceImplementation() {
        let mel = GigaAMFeatures().logMel(signal)
        XCTAssertEqual(mel.count, 64 * 2999)
        let reference: [(band: Int, frame: Int, value: Float)] = [
            (0, 0, -5.6857), (5, 0, 0.8841), (13, 3, 4.1863), (20, 10, -9.7524), (40, 12, -11.7225),
            (45, 23, -9.7067),
            // Кадр 24 захватывает конец сигнала и нули после него.
            (10, 24, 4.1007),
            // Дальше тишина.
            (10, 30, -20.7233), (63, 2998, -20.7233)
        ]
        for point in reference {
            XCTAssertEqual(mel[point.band * 2999 + point.frame], point.value, accuracy: 0.02,
                           "полоса \(point.band), кадр \(point.frame)")
        }
    }

    func testFrameCount() {
        XCTAssertEqual(GigaAMFeatures.windowFrames, 2999)
        XCTAssertEqual(GigaAMFeatures.frameCount(samples: 480_000), 2999)
        XCTAssertEqual(GigaAMFeatures.frameCount(samples: 4000), 24)
        XCTAssertEqual(GigaAMFeatures.frameCount(samples: 320), 1)
        XCTAssertEqual(GigaAMFeatures.frameCount(samples: 319), 0)
        XCTAssertEqual(GigaAMFeatures.frameCount(samples: 0), 0)
    }

    /// Пустая запись и полное окно не выходят за границы.
    func testEdgeLengths() {
        let features = GigaAMFeatures()
        XCTAssertTrue(features.logMel([]).allSatisfy { $0 == GigaAMFeatures.silence })
        let full = features.logMel([Float](repeating: 0.1, count: 480_000))
        XCTAssertEqual(full.count, 64 * 2999)
        XCTAssertTrue(full.allSatisfy(\.isFinite))
    }
}
