import CoreML
import XCTest
@testable import DOKA

/// Настройки разделения по спикерам, от которых зависит сшивка со словами, и
/// обход падения Core ML (FluidAudio #1304).
final class LocalDiarizerTests: XCTestCase {

    /// Сшивка рассчитана на одного говорящего в каждый момент, а FluidAudio
    /// с 0.18 по умолчанию отдаёт речь внахлёст.
    func testOfflineSegmentsDoNotOverlap() {
        XCTAssertTrue(LocalDiarizer.offlineConfig(speakers: 2).postProcessing.exclusiveSegments)
    }

    func testSpeakerCountIsExact() {
        let clustering = LocalDiarizer.offlineConfig(speakers: 3).clustering
        XCTAssertEqual(clustering.numSpeakers, 3)
        XCTAssertNil(clustering.minSpeakers)
        XCTAssertNil(clustering.maxSpeakers)
    }

    /// `await prediction` обязан дойти до модели синхронным вызовом.
    func testAwaitedPredictionRunsSynchronously() async throws {
        let base = CountingModel()
        let model: MLModel = SynchronousMLModel(base)
        let input = try MLDictionaryFeatureProvider(dictionary: ["x": 1.0])

        _ = try await model.prediction(from: input, options: MLPredictionOptions())
        _ = try await model.prediction(from: input)

        XCTAssertEqual(base.synchronous, 2)
        XCTAssertEqual(base.asynchronous, 0)
    }

    private final class CountingModel: MLModel, @unchecked Sendable {
        private(set) var synchronous = 0
        private(set) var asynchronous = 0

        override init() { super.init() }

        override func prediction(from input: MLFeatureProvider,
                                 options: MLPredictionOptions) throws -> MLFeatureProvider {
            synchronous += 1
            return input
        }

        override func __prediction(fromFeatures input: MLFeatureProvider, options: MLPredictionOptions,
                                   completionHandler: @escaping (MLFeatureProvider?, Error?) -> Void) {
            asynchronous += 1
            completionHandler(input, nil)
        }
    }
}
