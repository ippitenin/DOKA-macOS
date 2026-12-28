import Accelerate
import Foundation

/// Лог-мел спектрограмма для GigaAM: 64 полосы HTK, окно Ханна 320 (20 мс),
/// шаг 160 (10 мс), БЕЗ центрирования. Повторяет `FeatureExtractor` авторов
/// (torchaudio MelSpectrogram + log) — числа сверены с их буферами,
/// см. `GigaAMFeaturesTests`. Менять константы нельзя: модель обучена на них.
final class GigaAMFeatures {
    static let bands = 64
    static let frameLength = 320
    static let hop = 160
    /// Кадров в полном окне 30 с — фиксированный вход энкодера.
    static let windowFrames = (GigaAMModelSpec.windowSamples - frameLength) / hop + 1
    /// Значение кадра без звука: логарифм нижней границы.
    static let silence = logf(1e-9)

    private static let bins = frameLength / 2 + 1

    private let setup: vDSP_DFT_Setup
    private let window: [Float]
    /// `bins × bands`, по строкам.
    private let filters: [Float]

    init() {
        // Длина 320 = 5·2⁶ — поддерживаемая vDSP, nil невозможен.
        setup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(Self.frameLength), .FORWARD)!
        window = (0..<Self.frameLength).map {
            Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(Self.frameLength)))
        }
        filters = Self.melFilters()
    }

    deinit { vDSP_DFT_DestroySetup(setup) }

    /// Сколько кадров целиком лежит в записи — `length` для энкодера.
    static func frameCount(samples: Int) -> Int {
        samples < frameLength ? 0 : (samples - frameLength) / hop + 1
    }

    /// Мел-спектрограмма первых `total` кадров: `bands × total`, по строкам
    /// (раскладка входа моделей). Короткая запись дополняется нулями: у
    /// энкодера окно всегда 30 с.
    func logMel(_ samples: [Float], frames total: Int = windowFrames) -> [Float] {
        // Кадры, в которые попал хоть один отсчёт: последние из них наполовину
        // из нулей и считаются как все. Дальше — чистая тишина.
        let active = min(total, (samples.count + Self.hop - 1) / Self.hop)
        var result = [Float](repeating: Self.silence, count: Self.bands * total)
        guard active > 0 else { return result }

        var power = [Float](repeating: 0, count: active * Self.bins)
        let half = Self.frameLength / 2
        var frame = [Float](repeating: 0, count: Self.frameLength)
        var inRe = [Float](repeating: 0, count: half), inIm = inRe, outRe = inRe, outIm = inRe
        for index in 0..<active {
            let start = index * Self.hop
            for i in 0..<Self.frameLength {
                let position = start + i
                frame[i] = position < samples.count ? samples[position] * window[i] : 0
            }
            for i in 0..<half {
                inRe[i] = frame[2 * i]
                inIm[i] = frame[2 * i + 1]
            }
            vDSP_DFT_Execute(setup, inRe, inIm, &outRe, &outIm)
            // zrop отдаёт удвоенный спектр: мощность делится на 4. Частота
            // Найквиста упакована в мнимую часть нулевого бина.
            let row = index * Self.bins
            power[row] = outRe[0] * outRe[0] / 4
            power[row + half] = outIm[0] * outIm[0] / 4
            for bin in 1..<half {
                power[row + bin] = (outRe[bin] * outRe[bin] + outIm[bin] * outIm[bin]) / 4
            }
        }

        var mel = [Float](repeating: 0, count: active * Self.bands)
        vDSP_mmul(power, 1, filters, 1, &mel, 1,
                  vDSP_Length(active), vDSP_Length(Self.bands), vDSP_Length(Self.bins))
        var low: Float = 1e-9, high: Float = 1e9
        var clipped = mel
        vDSP_vclip(mel, 1, &low, &high, &clipped, 1, vDSP_Length(mel.count))
        var count = Int32(clipped.count)
        vvlogf(&mel, clipped, &count)
        for band in 0..<Self.bands {
            for index in 0..<active {
                result[band * total + index] = mel[index * Self.bands + band]
            }
        }
        return result
    }

    /// Треугольные фильтры шкалы HTK 0…8000 Гц без нормировки
    /// (`torchaudio.functional.melscale_fbanks`, norm = None).
    private static func melFilters() -> [Float] {
        func toMel(_ hz: Double) -> Double { 2595 * log10(1 + hz / 700) }
        func toHz(_ mel: Double) -> Double { 700 * (pow(10, mel / 2595) - 1) }
        let nyquist = Double(GigaAMModelSpec.sampleRate) / 2
        let edges = (0..<(bands + 2)).map { toHz(toMel(nyquist) * Double($0) / Double(bands + 1)) }
        var result = [Float](repeating: 0, count: bins * bands)
        for bin in 0..<bins {
            let hz = nyquist * Double(bin) / Double(bins - 1)
            for band in 0..<bands {
                let rising = (hz - edges[band]) / (edges[band + 1] - edges[band])
                let falling = (edges[band + 2] - hz) / (edges[band + 2] - edges[band + 1])
                result[bin * bands + band] = Float(max(0, min(rising, falling)))
            }
        }
        return result
    }
}
