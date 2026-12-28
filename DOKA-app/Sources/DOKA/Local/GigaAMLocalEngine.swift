import Accelerate
import AVFoundation
import CoreML
import Foundation

/// GigaAM Multilingual v2 на Core ML. Готового SDK нет (ни FluidAudio, ни
/// WhisperKit её не умеют), поэтому признаки, нарезка и цикл RNNT — свои:
/// `GigaAMFeatures`, `GigaAMWindows`, `GigaAMDecoder`.
@MainActor
final class GigaAMLocalEngine: LocalTranscriptionEngine {
    let model = LocalModel.gigaam
    private let folder: URL
    private var runtime: GigaAMRuntime?

    init(folder: URL = LocalModelStore.gigaamFolder) {
        self.folder = folder
    }

    func load() async throws {
        guard runtime == nil else { return }
        let runtime = GigaAMRuntime()
        try await runtime.load(from: folder)
        self.runtime = runtime
    }

    func transcribeDictation(wavURL: URL, language: String?) async throws -> String {
        try await transcribeFile(wavURL: wavURL, language: language).fullText
    }

    func transcribeFile(wavURL: URL, language: String?) async throws -> LocalFileTranscription {
        guard let runtime else { throw LocalEngineError.modelMissing }
        let result = try await runtime.transcribe(wavURL: wavURL, language: language)
        try Task.checkCancellation()
        guard let first = result.words.first, let last = result.words.last else {
            throw TranscriptionClient.ClientError.emptyText
        }
        let text = result.words.map(\.text).joined(separator: " ")
        // Как у Parakeet: один сегмент на всю запись, предложения нарежет
        // `TranscriptSegmentSplitter` по пословным тайм-кодам.
        let segment = TranscriptSegment(speaker: nil, start: first.start, end: last.end, text: text)
        return LocalFileTranscription(fullText: text, language: result.language,
                                      segments: [segment], words: result.words)
    }

    func unload() {
        runtime = nil
    }
}

/// Загруженная модель. Свой последовательный исполнитель, как у
/// `LocalLLMEngine`: вызов энкодера — сотни миллисекунд синхронной работы, и
/// в кооперативном пуле он занимал бы чужой поток.
private actor GigaAMRuntime {
    private let queue = DispatchSerialQueue(label: "com.doka.gigaam", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private struct Loaded {
        let encoder: MLModel
        let decoder: MLModel
        let joint: MLModel
        let detector: MLModel
        let vocabulary: [String]
    }

    private var loaded: Loaded?
    private let features = GigaAMFeatures()

    func load(from folder: URL) throws {
        // Энкодер — GPU: на Neural Engine эта сборка не рассчитана (рекомендация
        // автора конвертации), а процессор занимать на каждую диктовку незачем.
        let gpu = MLModelConfiguration()
        gpu.computeUnits = .cpuAndGPU
        // Шаги декодера крошечные и вызываются сотнями: пересылка на
        // ускоритель стоила бы дороже самого счёта.
        let cpu = MLModelConfiguration()
        cpu.computeUnits = .cpuOnly

        let vocabulary = try JSONDecoder().decode(
            [String].self, from: Data(contentsOf: folder.appendingPathComponent(GigaAMModelSpec.tokens)))
        guard vocabulary.count == GigaAMModelSpec.vocabularySize else {
            throw LocalEngineError.modelMissing
        }
        let models = Loaded(
            encoder: try MLModel(contentsOf: folder.appendingPathComponent(GigaAMModelSpec.encoder), configuration: gpu),
            decoder: try MLModel(contentsOf: folder.appendingPathComponent(GigaAMModelSpec.decoderStep), configuration: cpu),
            joint: try MLModel(contentsOf: folder.appendingPathComponent(GigaAMModelSpec.jointStep), configuration: cpu),
            detector: try Self.detector(in: folder, configuration: cpu),
            vocabulary: vocabulary)
        // Первый проход энкодера после загрузки в разы дольше следующих:
        // Metal готовит конвейер. Прячем его за статусом «Подготовка модели…».
        _ = try Self.encode([Float](repeating: 0, count: GigaAMModelSpec.sampleRate), language: [],
                            features: features, model: models.encoder)
        loaded = models
    }

    /// Распознать WAV 16 кГц mono; пустой список слов — в записи нет речи.
    func transcribe(wavURL: URL, language: String?) throws -> (words: [TranscriptWord], language: String?) {
        guard let loaded else { throw LocalEngineError.modelMissing }
        let audio = try GigaAMAudio(url: wavURL)
        let windows = GigaAMWindows.plan(speech: try speech(in: audio, detector: loaded.detector),
                                         samples: audio.sampleCount)
        var known = GigaAMLanguage.known(language)
        var words: [TranscriptWord] = []
        for window in windows {
            try Task.checkCancellation()
            try autoreleasepool {
                let samples = try audio.samples(of: window)
                var found = try recognize(samples, of: window, language: known ?? [], loaded: loaded)
                if known == nil, !found.isEmpty {
                    // «Авто» решается первым окном с речью. Русскую речь
                    // перечитываем смесью ru + en ради английских вставок,
                    // остальные языки «Авто» и так пишет верно.
                    let text = found.map(\.text).joined(separator: " ")
                    if GigaAMLanguage.isRussian(text) {
                        known = GigaAMLanguage.russianMix
                        let mixed = try recognize(samples, of: window, language: GigaAMLanguage.russianMix,
                                                  loaded: loaded)
                        if !mixed.isEmpty { found = mixed }
                    } else {
                        known = []
                    }
                }
                words += found
            }
        }
        return (words, known?.first)
    }

    private func recognize(_ samples: [Float], of window: GigaAMWindows.Window, language: [String],
                           loaded: Loaded) throws -> [TranscriptWord] {
        let encoded = try Self.encode(samples, language: language,
                                      features: features, model: loaded.encoder)
        // Огрызок короче одного кадра: распознавать нечего.
        guard encoded.frames > 0 else { return [] }
        try Task.checkCancellation()
        let stepper = try CoreMLStepper(decoder: loaded.decoder, joint: loaded.joint, encoded: encoded)
        let emissions = try GigaAMDecoder.greedy(frames: encoded.frames, stepper: stepper)
        return TokenWords.words(from: emissions.compactMap { emission in
            // 0 — `<unk>`: непонятый кусок, в текст не идёт (как у авторов).
            guard emission.token > 0, emission.token < loaded.vocabulary.count else { return nil }
            let start = window.time(at: Double(emission.frame) * GigaAMModelSpec.frameDuration)
            return (token: loaded.vocabulary[emission.token], start: start,
                    end: start + GigaAMModelSpec.frameDuration)
        })
    }

    // MARK: - Детектор речи

    /// Детектор в репозитории лежит исходником: компилируем один раз и кладём
    /// рядом. Не вышло положить — работаем с временной копией.
    private static func detector(in folder: URL, configuration: MLModelConfiguration) throws -> MLModel {
        let compiled = folder.appendingPathComponent(GigaAMModelSpec.compiledVAD)
        if let model = try? MLModel(contentsOf: compiled, configuration: configuration) { return model }
        let temporary = try MLModel.compileModel(at: folder.appendingPathComponent(GigaAMModelSpec.vad))
        let model = try MLModel(contentsOf: temporary, configuration: configuration)
        // Прошлая копия не загрузилась (недописана, другая система) — заменяем.
        try? FileManager.default.removeItem(at: compiled)
        try? FileManager.default.moveItem(at: temporary, to: compiled)
        return model
    }

    /// Вероятность речи на каждые 40 мс записи. Детектор берёт до 10 с за раз.
    private func speech(in audio: GigaAMAudio, detector: MLModel) throws -> [Float] {
        let hop = GigaAMFeatures.hop
        let frames = GigaAMFeatures.frameCount(samples: audio.sampleCount)
        var probabilities: [Float] = []
        probabilities.reserveCapacity(frames / 4 + 1)
        for start in stride(from: 0, to: frames, by: 1000) {
            try Task.checkCancellation()
            let count = min(1000, frames - start)
            try autoreleasepool {
                let samples = try audio.read((start * hop)..<((start + count - 1) * hop + GigaAMFeatures.frameLength))
                let input = try Self.array(features.logMel(samples, frames: count),
                                           shape: [1, GigaAMFeatures.bands, count])
                let output = try detector.prediction(from: MLDictionaryFeatureProvider(dictionary: ["features": input]))
                guard let values = output.featureValue(for: "probabilities")?.multiArrayValue else {
                    throw LocalEngineError.modelMissing
                }
                probabilities += MLShapedArray<Float>(converting: values).scalars
            }
        }
        return probabilities
    }

    // MARK: - Энкодер

    /// Выход энкодера: `frames × encoderChannels`, по строкам.
    struct Encoded {
        let values: [Float]
        let frames: Int
    }

    private static func encode(_ samples: [Float], language: [String],
                               features: GigaAMFeatures, model: MLModel) throws -> Encoded {
        // Меньше одного кадра энкодер принимает, но `length = 0` ему не давали.
        guard GigaAMFeatures.frameCount(samples: samples.count) > 0 else { return Encoded(values: [], frames: 0) }
        let mel = try array(features.logMel(samples),
                            shape: [1, GigaAMFeatures.bands, GigaAMFeatures.windowFrames])
        let length = try MLMultiArray(shape: [1], dataType: .int32)
        length[0] = NSNumber(value: GigaAMFeatures.frameCount(samples: samples.count))
        let vector = try array(GigaAMLanguage.vector(language), shape: [1, GigaAMModelSpec.languageSlotCount])
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "features": mel, "length": length, "language_vector": vector
        ]))
        guard let encoded = output.featureValue(for: "encoded")?.multiArrayValue,
              let encodedLength = output.featureValue(for: "encoded_len")?.multiArrayValue,
              encoded.shape.count == 3, encoded.shape[1].intValue == GigaAMModelSpec.encoderChannels
        else { throw LocalEngineError.modelMissing }
        // Выход — Float16 с шагами строк на усмотрение Core ML:
        // `MLShapedArray` приводит и тип, и раскладку.
        let channelMajor = MLShapedArray<Float>(converting: encoded).scalars
        let columns = encoded.shape[2].intValue
        var frameMajor = [Float](repeating: 0, count: channelMajor.count)
        vDSP_mtrans(channelMajor, 1, &frameMajor, 1,
                    vDSP_Length(columns), vDSP_Length(GigaAMModelSpec.encoderChannels))
        let frames = min(max(Int(encodedLength[0].floatValue.rounded()), 0), columns)
        return Encoded(values: frameMajor, frames: frames)
    }

    fileprivate static func array(_ values: [Float], shape: [Int]) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float32)
        array.dataPointer.assumingMemoryBound(to: Float.self).update(from: values, count: values.count)
        return array
    }

    // MARK: - Шаги декодера

    /// Предсказатель (LSTM) и объединяющая сеть. Вызовы синхронные, поэтому
    /// буфер кадра один на всё окно.
    private final class CoreMLStepper: GigaAMStepper {
        struct State {
            let output: MLMultiArray
            let h: MLMultiArray
            let c: MLMultiArray
            /// Вход объединяющей сети с этим состоянием: пустых кадров
            /// большинство, и пересобирать словарь на каждый незачем.
            let jointInput: MLDictionaryFeatureProvider
        }

        private let decoder: MLModel
        private let joint: MLModel
        private let encoded: Encoded
        private let frameInput: MLMultiArray

        init(decoder: MLModel, joint: MLModel, encoded: Encoded) throws {
            self.decoder = decoder
            self.joint = joint
            self.encoded = encoded
            frameInput = try MLMultiArray(shape: [1, NSNumber(value: GigaAMModelSpec.encoderChannels)],
                                          dataType: .float32)
        }

        func initial() throws -> State {
            let zeros = [Float](repeating: 0, count: GigaAMModelSpec.decoderHidden)
            let shape = [1, 1, GigaAMModelSpec.decoderHidden]
            return try step(token: GigaAMModelSpec.blankToken,
                            h: GigaAMRuntime.array(zeros, shape: shape),
                            c: GigaAMRuntime.array(zeros, shape: shape))
        }

        func advance(_ state: State, token: Int) throws -> State {
            try step(token: token, h: state.h, c: state.c)
        }

        func best(frame: Int, state: State) throws -> Int {
            let channels = GigaAMModelSpec.encoderChannels
            encoded.values.withUnsafeBufferPointer { values in
                frameInput.dataPointer.assumingMemoryBound(to: Float.self)
                    .update(from: values.baseAddress! + frame * channels, count: channels)
            }
            let output = try joint.prediction(from: state.jointInput)
            guard let logits = output.featureValue(for: "logits")?.multiArrayValue,
                  logits.dataType == .float32, logits.count == GigaAMModelSpec.vocabularySize + 1
            else { throw LocalEngineError.modelMissing }
            var top: Float = 0
            var index: vDSP_Length = 0
            vDSP_maxvi(logits.dataPointer.assumingMemoryBound(to: Float.self), 1, &top, &index,
                       vDSP_Length(logits.count))
            return Int(index)
        }

        private func step(token: Int, h: MLMultiArray, c: MLMultiArray) throws -> State {
            let input = try MLMultiArray(shape: [1, 1], dataType: .int32)
            input[0] = NSNumber(value: token)
            let output = try decoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "token": input, "h_in": h, "c_in": c
            ]))
            guard let result = output.featureValue(for: "dec_out")?.multiArrayValue,
                  let hOut = output.featureValue(for: "h_out")?.multiArrayValue,
                  let cOut = output.featureValue(for: "c_out")?.multiArrayValue
            else { throw LocalEngineError.modelMissing }
            return State(output: result, h: hOut, c: cOut,
                         jointInput: try MLDictionaryFeatureProvider(dictionary: [
                            "enc_t": frameInput, "dec_t": result
                         ]))
        }
    }
}

/// WAV 16 кГц mono на диске. Целиком в память не поднимается: час — это
/// 230 МБ отсчётов.
private final class GigaAMAudio {
    private let file: AVAudioFile

    init(url: URL) throws {
        file = try AVAudioFile(forReading: url)
        // Все входы движка — WAV `WavWriter` (диктовка и `AudioFileDecoder`).
        guard file.processingFormat.sampleRate == Double(GigaAMModelSpec.sampleRate),
              file.processingFormat.channelCount == 1 else {
            throw AudioFileDecoder.DecoderError.readFailed
        }
    }

    var sampleCount: Int { Int(file.length) }

    /// Отсчёты окна: его куски встык.
    func samples(of window: GigaAMWindows.Window) throws -> [Float] {
        try window.ranges.flatMap { try read($0) }
    }

    func read(_ range: Range<Int>) throws -> [Float] {
        file.framePosition = AVAudioFramePosition(range.lowerBound)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(range.count)) else {
            throw AudioFileDecoder.DecoderError.readFailed
        }
        try file.read(into: buffer, frameCount: AVAudioFrameCount(range.count))
        // Недочитанный кусок сдвинул бы все следующие тайм-коды.
        guard Int(buffer.frameLength) == range.count, let channel = buffer.floatChannelData?[0] else {
            throw AudioFileDecoder.DecoderError.readFailed
        }
        return Array(UnsafeBufferPointer(start: channel, count: range.count))
    }
}
