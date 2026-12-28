import XCTest
@testable import DOKA

/// Где считать энкодер Whisper. На M1–M3 с macOS 27 Core ML молча уводит
/// модели больше 1 ГБ с Neural Engine на процессор — там нужен GPU.
final class WhisperLocalEngineTests: XCTestCase {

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
}
