import Foundation

/// GigaAM Multilingual v2 (Сбер, MIT) в готовой Core ML сборке. ЕДИНСТВЕННЫЙ
/// источник ревизии, состава файлов, хэшей и констант модели.
///
/// Конвертации сторонние (модель — smkrv, детектор речи — ilsvls), поэтому
/// закреплены и ревизии, и SHA-256 каждого файла: подмена в репозитории до
/// пользователя не дойдёт. Смена ревизии = новый список файлов +
/// `LiveSmokeTests`.
enum GigaAMModelSpec {
    /// Репозиторий HuggingFace с закреплённой ревизией.
    struct Source: Sendable, Equatable {
        let repository: String
        let revision: String
    }

    struct File: Sendable, Equatable {
        /// Путь внутри репозитория и внутри папки модели — один и тот же.
        let path: String
        let bytes: Int64
        /// hex, нижний регистр.
        let sha256: String
        let source: Source

        init(_ path: String, _ bytes: Int64, _ sha256: String, from source: Source = modelSource) {
            self.path = path
            self.bytes = bytes
            self.sha256 = sha256
            self.source = source
        }
    }

    static let modelSource = Source(repository: "smkrv/gigaam-multilingual-v2-e2e-rnnt-int8-coreml",
                                    revision: "8ee71e116efaeef497562c970d561d6ecaeb0a7c")
    /// Из этого репозитория — только детектор речи: саму модель здесь делят на
    /// пять частей, и первая подготовка занимает больше минуты.
    static let vadSource = Source(repository: "ilsvls/gigaam-multilingual-v2-int8-coreml",
                                  revision: "85430bb0be8cda3a04997705fa873aff5b3d408e")

    static let encoder = "GigaAMMultilingualEncoder.mlmodelc"
    static let decoderStep = "GigaAMMultilingualDecoderStep.mlmodelc"
    static let jointStep = "GigaAMMultilingualJointStep.mlmodelc"
    static let tokens = "tokens.json"
    /// Детектор речи — единственный нескомпилированный: `.mlmodelc` движок
    /// собирает рядом при первой загрузке.
    static let vad = "vad.mlpackage"
    static let compiledVAD = "vad.mlmodelc"

    /// Только то, что нужно для работы: окно и фильтры мела считаются в
    /// `GigaAMFeatures`, остальное в репозитории — документация и примеры.
    static let files: [File] = [
        File("\(decoderStep)/analytics/coremldata.bin", 243,
             "ad9380721dc7348f377c5bce38dbb1b1a21ef536f29b74c769e33f6a4199c920"),
        File("\(decoderStep)/coremldata.bin", 461,
             "04932083a2273bbd174e50a3a110f34775cbb0702fd45690de3d57a1030e0e42"),
        File("\(decoderStep)/metadata.json", 2_970,
             "529877aa0fe9796154c70db73088b43d84f721d3406a76fdd0918e2937f38cf6"),
        File("\(decoderStep)/model.mil", 4_753,
             "5df202d0925cbe428177198ef424d9b334643b0a17a42cedf7d890a3b28fe555"),
        File("\(decoderStep)/weights/weight.bin", 8_436_800,
             "89c43903bd7668fb7e4c6e93299462fe46e49b94df772287a6358ec46411fee0"),
        File("\(jointStep)/analytics/coremldata.bin", 243,
             "40a5c154831b1020fdaa1658c635ca65c627a02ba522018ccfc90f9b54cdf833"),
        File("\(jointStep)/coremldata.bin", 393,
             "95d70fabf22e6c49d40117a9ad664a5dcf6ed666ca8fe63750a75eafc1b42adc"),
        File("\(jointStep)/metadata.json", 1_920,
             "68396f9fc6e814f2335f5a92ead51fcbb0b3d19e27406e57f7fcec8923b45411"),
        File("\(jointStep)/model.mil", 2_163,
             "15dd0586113e0acc0539a73e6cc38ffabea470cb69b128d32ccb31d9e42a7e91"),
        File("\(jointStep)/weights/weight.bin", 6_894_016,
             "0675042d1346b0c3135a9f73950b3e80b8ab92197b1acfafa8da60e15321c204"),
        File("\(encoder)/analytics/coremldata.bin", 243,
             "2f310ba8c45f7276195d1cc18651eee2d046c9e7d6ff6b32a2abae5b1a34bfd4"),
        File("\(encoder)/coremldata.bin", 456,
             "c75bd3c745f72b830b8d2d18b3b1379fce303cef392a23a5aea617531a4e0548"),
        File("\(encoder)/metadata.json", 3_356,
             "12460939ddbce89c52d77da21c145577ee4c0bf65c9729b0bc513bf563b3451e"),
        File("\(encoder)/model.mil", 5_865_318,
             "5ee9299817b280ce96a27b7cc256ff199c9405ec5235181471240fcebadf4ac0"),
        File("\(encoder)/weights/weight.bin", 821_448_512,
             "55f9404fa11479c234ddc884b5ea31268d10e34c8b8db7c7690d2d9deff77b93"),
        File(tokens, 33_449,
             "bb6d45fe0d6d5c3c5df0fb1a07c654b54039d4c664da84c347b8314b37d5b7e5"),
        File("vad.mlpackage/Manifest.json", 617,
             "fe3fc1de2989d3646cead86a394e2044bc970c2afd7cf3d54192e38c388b5eb9", from: vadSource),
        File("vad.mlpackage/Data/com.apple.CoreML/model.mlmodel", 137_729,
             "d1463d6aa27a3c551ca4eabcd39f1de4688b1450427d094d648b39055e4da6eb", from: vadSource),
        File("vad.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 7_887_936,
             "46550017a727ac97366cdca8a3dbeaed1b58d60ca6b17d0a377f5fc22ebca484", from: vadSource)
    ]

    static let totalBytes = files.reduce(Int64(0)) { $0 + $1.bytes }

    static func url(for file: File) -> URL {
        URL(string: "https://huggingface.co/\(file.source.repository)/resolve/\(file.source.revision)/\(file.path)")!
    }

    /// Все файлы на месте и нужного размера. Хэш проверен при установке —
    /// здесь только дешёвый stat, как у языковой модели.
    static func isComplete(in folder: URL) -> Bool {
        files.allSatisfy { isInstalled($0, in: folder) }
    }

    static func isInstalled(_ file: File, in folder: URL) -> Bool {
        let path = folder.appendingPathComponent(file.path).path
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber
        return size?.int64Value == file.bytes
    }

    // MARK: - Константы модели (model_info.json репозитория)

    static let sampleRate = 16_000
    /// Вход энкодера фиксирован: 30 с звука, короткая запись дополняется нулями.
    static let windowSamples = 30 * sampleRate
    static let encoderChannels = 1024
    static let vocabularySize = 4026
    /// Пустой символ RNNT идёт сразу за словарём.
    static let blankToken = vocabularySize
    static let maxSymbolsPerFrame = 3
    static let decoderHidden = 320
    /// Шаг кадра энкодера, секунды.
    static let frameDuration: TimeInterval = 0.04

    /// Вектор языка: 32 места, занято 22 (место 0 — автоопределение).
    static let languageSlotCount = 32
    static let autoSlot = 0
    static let languageSlots: [String: Int] = [
        "ru": 1, "en": 2, "kk": 3, "ky": 4, "uz": 5, "be": 6, "fr": 7, "es": 8, "ba": 9, "ka": 10,
        "hy": 11, "ro": 12, "tk": 13, "az": 14, "tg": 15, "de": 16, "it": 17, "nl": 18, "pl": 19,
        "pt": 20, "tt": 21
    ]
}
