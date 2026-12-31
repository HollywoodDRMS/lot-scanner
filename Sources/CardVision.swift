import UIKit
import CoreML
import Accelerate

/// Recognises a card by its picture. A small neural network (CardVision.mlpackage) turns a card picture into a
/// "fingerprint": a short list of numbers that stays nearly the same through glare, blur and bad light.
/// pictures.bin holds the fingerprint of every card's real picture, so the closest ones are the likeliest cards.
/// Everything runs on the phone.
final class CardVision {
    static let shared = CardVision()

    /// The network's picture size
    static let width = 224, height = 308

    /// Fingerprints of every card we have a picture for
    struct Index {
        let version: Int
        let dim: Int
        let ids: [Int]
        let rows: [Int: Int]
        /// ids.count x dim, each row has length 1
        let matrix: [Float]

        /// File: "LSV1", then count, size of a fingerprint, network version (32-bit numbers), the card ids (32-bit),
        /// then the fingerprints (one signed byte per number)
        init?(_ data: Data) {
            guard data.count > 16, data.prefix(4) == Data("LSV1".utf8) else { return nil }
            func u32(_ at: Int) -> Int {
                (0..<4).reduce(0) { $0 | Int(data[data.startIndex + at + $1]) << (8 * $1) }
            }
            let n = u32(4), d = u32(8), v = u32(12)
            guard n > 0, d > 0, data.count == 16 + n * 4 + n * d else { return nil }
            version = v
            dim = d
            ids = (0..<n).map { u32(16 + $0 * 4) }
            rows = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            var m = [Float](repeating: 0, count: n * d)
            let start = 16 + n * 4
            data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                let bytes = raw.baseAddress!.advanced(by: start).assumingMemoryBound(to: Int8.self)
                m.withUnsafeMutableBufferPointer { out in
                    vDSP_vflt8(bytes, 1, out.baseAddress!, 1, vDSP_Length(n * d))
                    for r in 0..<n {
                        let row = out.baseAddress! + r * d
                        var sum: Float = 0
                        vDSP_svesq(row, 1, &sum, vDSP_Length(d))
                        var scale = 1 / max(sum.squareRoot(), 0.0001)
                        vDSP_vsmul(row, 1, &scale, row, 1, vDSP_Length(d))
                    }
                }
            }
            matrix = m
        }

        /// How alike the picture is to every card: 1 is the same picture, 0 is nothing alike
        func compare(_ print: [Float]) -> [Float] {
            var out = [Float](repeating: 0, count: ids.count)
            guard print.count == dim else { return out }
            // sizes: rows of the answer, columns of the answer, numbers multiplied for each answer
            vDSP_mmul(matrix, 1, print, 1, &out, 1, vDSP_Length(ids.count), 1, vDSP_Length(dim))
            return out
        }
    }

    private let lock = NSLock()
    private var stored: Index?
    private let model: MLModel?
    /// Which network the app has; fingerprints made by another one can't be compared
    let modelVersion: Int

    var index: Index? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
    var ready: Bool { model != nil && index != nil }

    private static var cacheFile: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("pictures.bin")
    }

    private init() {
        let config = MLModelConfiguration()
        #if targetEnvironment(simulator)
        config.computeUnits = .cpuOnly
        #else
        config.computeUnits = .all
        #endif
        let url = Bundle.main.url(forResource: "CardVision", withExtension: "mlmodelc")
        model = url.flatMap { try? MLModel(contentsOf: $0, configuration: config) }
        let meta = model?.modelDescription.metadata[MLModelMetadataKey.creatorDefinedKey] as? [String: String]
        modelVersion = Int(meta?["version"] ?? "") ?? 0
        let bundled = Bundle.main.url(forResource: "pictures", withExtension: "bin").flatMap { try? Data(contentsOf: $0) }.flatMap(Index.init)
        let saved = (try? Data(contentsOf: CardVision.cacheFile)).flatMap(Index.init)
        // the saved copy has newer sets, unless the app itself was updated since
        stored = [saved, bundled].compactMap { $0 }.filter { $0.version == modelVersion }.max { $0.ids.count < $1.ids.count }
    }

    /// Gets the fingerprints of newly released cards
    func refresh() async {
        guard model != nil,
              let info = URL(string: "https://raw.githubusercontent.com/HollywoodDRMS/lot-scanner/vision/vision.json"),
              let file = URL(string: "https://raw.githubusercontent.com/HollywoodDRMS/lot-scanner/vision/pictures.bin") else { return }
        var request = URLRequest(url: info)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30
        guard let (small, _) = try? await URLSession.shared.data(for: request),
              let root = try? JSONSerialization.jsonObject(with: small) as? [String: Any],
              root["version"] as? Int == modelVersion, let count = root["cards"] as? Int,
              count > (index?.ids.count ?? 0) else { return }
        guard let (data, response) = try? await URLSession.shared.data(from: file),
              (response as? HTTPURLResponse)?.statusCode == 200, let fresh = Index(data),
              fresh.version == modelVersion else { return }
        lock.lock()
        stored = fresh
        lock.unlock()
        try? data.write(to: CardVision.cacheFile, options: .atomic)
    }

    /// A picture in the size a network needs
    static func pixels(_ cg: CGImage, _ w: Int, _ h: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let options = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
        CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, options, &buffer)
        guard let buffer, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return buffer
    }

    /// The fingerprint of a flat picture of one card (the right way up)
    func fingerprint(_ cg: CGImage) -> [Float]? {
        guard let model, let buffer = CardVision.pixels(cg, CardVision.width, CardVision.height),
              let input = try? MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: buffer)]),
              let output = try? model.prediction(from: input),
              let array = output.featureValue(for: "fingerprint")?.multiArrayValue else { return nil }
        var v = (0..<array.count).map { array[$0].floatValue }
        let length = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard length > 0.0001, length.isFinite else { return nil }
        v = v.map { $0 / length }
        return v
    }
}
