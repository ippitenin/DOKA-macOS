import CoreML

/// Модель Core ML, которая на асинхронный запрос отвечает синхронным расчётом.
///
/// Нужна офлайновой диаризации (число спикеров задано вручную). FluidAudio
/// зовёт у неё `await prediction` с разным числом строк, и Core ML на этом
/// изредка роняет весь процесс: SIGSEGV в `E5RT::AsyncEvent`, FluidAudio #1304,
/// macOS 15, 26 и 27; вызовы в 0.17.5 и 0.18.8 те же. Под нагрузкой у автора
/// отчёта упало 22 прогона из 367, с синхронным расчётом 0 из 390. У нас не
/// воспроизвелось; результат и время с обёрткой те же. Убрать, когда починят
/// в FluidAudio.
final class SynchronousMLModel: MLModel, @unchecked Sendable {
    private let base: MLModel

    init(_ base: MLModel) {
        self.base = base
        super.init()
    }

    override var modelDescription: MLModelDescription { base.modelDescription }
    override var configuration: MLModelConfiguration { base.configuration }

    override func prediction(from input: MLFeatureProvider) throws -> MLFeatureProvider {
        try base.prediction(from: input)
    }

    override func prediction(from input: MLFeatureProvider,
                             options: MLPredictionOptions) throws -> MLFeatureProvider {
        try base.prediction(from: input, options: options)
    }

    /// Сюда приходит `await prediction(from:options:)`: в Swift это надстройка
    /// над методом Objective-C, переопределить можно только его.
    override func __prediction(fromFeatures input: MLFeatureProvider, options: MLPredictionOptions,
                               completionHandler: @escaping (MLFeatureProvider?, Error?) -> Void) {
        do {
            completionHandler(try base.prediction(from: input, options: options), nil)
        } catch {
            completionHandler(nil, error)
        }
    }

    override func predictions(from inputBatch: MLBatchProvider,
                              options: MLPredictionOptions) throws -> MLBatchProvider {
        try base.predictions(from: inputBatch, options: options)
    }
}
