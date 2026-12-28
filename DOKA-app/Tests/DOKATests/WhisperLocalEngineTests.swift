import XCTest
@testable import DOKA

/// Настройки движка Whisper: где считать энкодер и что передавать декодеру.
final class WhisperLocalEngineTests: XCTestCase {

    /// На M1–M3 с macOS 27 Core ML молча уводит модели больше 1 ГБ с Neural
    /// Engine на процессор — там нужен GPU.
    func testEncoderGoesToGPUOnlyOnAffectedMacs() {
        for chip in ["Apple M1", "Apple M1 Ultra", "Apple M2 Pro", "Apple M3 Max"] {
            XCTAssertTrue(WhisperLocalEngine.encoderNeedsGPU(chip: chip, macOS: 27), chip)
            XCTAssertTrue(WhisperLocalEngine.encoderNeedsGPU(chip: chip, macOS: 28), chip)
            XCTAssertFalse(WhisperLocalEngine.encoderNeedsGPU(chip: chip, macOS: 26), chip)
            XCTAssertFalse(WhisperLocalEngine.encoderNeedsGPU(chip: chip, macOS: 15), chip)
        }
        for chip in ["Apple M4", "Apple M5 Pro", "Apple M10", "—"] {
            XCTAssertFalse(WhisperLocalEngine.encoderNeedsGPU(chip: chip, macOS: 27), chip)
        }
    }

    /// С WhisperKit 1.2 по умолчанию 1 с, и фраза после долгой паузы теряется
    /// целиком. Живой smoke это не ловит: на синтезе с паузой текст цел.
    func testFirstTimestampIsNotLimited() {
        for words in [true, false] {
            XCTAssertNil(WhisperLocalEngine.decodingOptions(language: "ru", wordTimestamps: words).maxInitialTimestamp)
            XCTAssertNil(WhisperLocalEngine.decodingOptions(language: nil, wordTimestamps: words).maxInitialTimestamp)
        }
    }

    /// «Авто» без `detectLanguage` — это английский перевод русской речи (#26).
    func testAutoLanguageAsksForDetection() {
        let auto = WhisperLocalEngine.decodingOptions(language: nil, wordTimestamps: false)
        XCTAssertNil(auto.language)
        XCTAssertTrue(auto.detectLanguage)
        let russian = WhisperLocalEngine.decodingOptions(language: "ru", wordTimestamps: false)
        XCTAssertEqual(russian.language, "ru")
        XCTAssertFalse(russian.detectLanguage)
    }
}
