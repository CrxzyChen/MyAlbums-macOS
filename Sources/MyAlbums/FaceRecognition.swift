import Accelerate
import CoreML
import Vision

/// The bounding box is in the upright thumbnail, normalized from the top left.
/// Neither the aligned image nor a cropped face is written to disk.
struct FaceSample: Codable, Equatable, Identifiable {
    var id = UUID()
    var group: UUID?
    let box: CGRect
    let quality: Float
    let vector: [Float]

    var originalPerson: UUID { group ?? id }

    static func normalized(_ values: [Float]) -> [Float]? {
        guard values.count == 128 else { return nil }
        let length = sqrt(vDSP.dot(values, values))
        guard length.isFinite, length > 0.000001 else { return nil }
        return vDSP.divide(values, length)
    }
}

enum FaceRecognition {
    enum Issue: Error { case modelMissing, invalidInput, invalidFeatures }
    private static let model: Result<MLModel, Error> = Result {
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        if let compiled = Bundle.main.url(forResource: "SFace", withExtension: "mlmodelc") {
            return try MLModel(contentsOf: compiled, configuration: config)
        }
        // SwiftPM tests and the developer CLI do not have an application bundle.
        guard Bundle.main.bundleIdentifier != "local.myalbums.frame" else { throw Issue.modelMissing }
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let file = project.appendingPathComponent("Resources/SFace.mlmodel")
        let temporary = try MLModel.compileModel(at: file)
        defer { try? FileManager.default.removeItem(at: temporary) }
        return try MLModel(contentsOf: temporary, configuration: config)
    }

    static func verifyModel() throws {
        let loaded = try model.get()
        guard loaded.modelDescription.inputDescriptionsByName["rgb"]?.multiArrayConstraint?.shape == [3, 112, 112],
              loaded.modelDescription.outputDescriptionsByName["embedding"]?.multiArrayConstraint?.shape == [128]
        else { throw Issue.invalidFeatures }
    }

    static func extract(_ observations: [VNFaceObservation], image: CGImage) throws -> [FaceSample] {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        var samples = [FaceSample]()
        for face in observations {
            let rect = face.boundingBox
            let box = CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            let pixels = min(box.width * width, box.height * height)
            let yaw = abs(face.yaw?.floatValue ?? 0)
            guard face.confidence >= 0.65, !box.isNull, pixels >= 36, yaw < 1.16,
                  let landmarks = face.landmarks else { continue }
            func points(_ region: VNFaceLandmarkRegion2D?) -> [CGPoint] {
                (region?.normalizedPoints ?? []).map {
                    CGPoint(x: (rect.minX + $0.x * rect.width) * width,
                            y: (1 - rect.minY - $0.y * rect.height) * height)
                }
            }
            func center(_ p: [CGPoint]) -> CGPoint? {
                guard !p.isEmpty else { return nil }
                return CGPoint(x: p.reduce(0) { $0 + $1.x } / CGFloat(p.count),
                               y: p.reduce(0) { $0 + $1.y } / CGFloat(p.count))
            }
            let eyes = [center(points(landmarks.leftEye)), center(points(landmarks.rightEye))]
                .compactMap { $0 }.sorted { $0.x < $1.x }
            let mouth = points(landmarks.outerLips)
            guard eyes.count == 2, let nose = points(landmarks.noseCrest).max(by: { $0.y < $1.y })
                    ?? center(points(landmarks.nose)),
                  let left = mouth.min(by: { $0.x < $1.x }), let right = mouth.max(by: { $0.x < $1.x }),
                  let transform = alignment(eyes + [nose, left, right]) else { continue }
            let feature = try embedding(image, transform: transform)
            let quality = min(1, Float(pixels) / 180) * (1 - min(0.8, yaw * 0.65)) * face.confidence
            samples.append(FaceSample(box: box, quality: quality, vector: feature))
        }
        return samples.sorted { $0.box.midX < $1.box.midX }
    }

    // Least-squares similarity fit to OpenCV SFace's five-point 112 × 112 template.
    static func alignment(_ points: [CGPoint]) -> CGAffineTransform? {
        let target = [CGPoint(x: 38.2946, y: 51.6963), CGPoint(x: 73.5318, y: 51.5014),
                      CGPoint(x: 56.0252, y: 71.7366), CGPoint(x: 41.5493, y: 92.3655),
                      CGPoint(x: 70.7299, y: 92.2041)]
        guard points.count == target.count else { return nil }
        func mean(_ p: [CGPoint]) -> CGPoint {
            CGPoint(x: p.reduce(0) { $0 + $1.x } / CGFloat(p.count),
                    y: p.reduce(0) { $0 + $1.y } / CGFloat(p.count))
        }
        let source = mean(points), dest = mean(target)
        var a: CGFloat = 0, b: CGFloat = 0, energy: CGFloat = 0
        for (p, t) in zip(points, target) {
            let u = p.x - source.x, v = p.y - source.y
            let x = t.x - dest.x, y = t.y - dest.y
            energy += u * u + v * v
            a += u * x + v * y
            b += u * y - v * x
        }
        guard energy.isFinite, energy > 1 else { return nil }
        a /= energy
        b /= energy
        let fit = CGAffineTransform(a: a, b: b, c: -b, d: a,
                                    tx: dest.x - a * source.x + b * source.y,
                                    ty: dest.y - b * source.x - a * source.y)
        let error = zip(points, target).reduce(CGFloat.zero) { sum, pair in
            let aligned = pair.0.applying(fit)
            return sum + hypot(aligned.x - pair.1.x, aligned.y - pair.1.y)
        }
        return error.isFinite && error < 46 ? fit : nil
    }

    private static let predictionLock = NSLock()

    private static func embedding(_ image: CGImage, transform t: CGAffineTransform) throws -> [Float] {
        let model = try model.get()
        let side = 112, area = side * side
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                  bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: format), let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self)
        else { throw Issue.invalidInput }
        let h = CGFloat(image.height)
        ctx.interpolationQuality = .high
        // Core Graphics draws in bottom-left coordinates. Convert both origins.
        ctx.concatenate(CGAffineTransform(a: t.a, b: -t.b, c: -t.c, d: t.d,
                                          tx: t.tx + h * t.c, ty: CGFloat(side) - t.ty - h * t.d))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let input = try MLMultiArray(shape: [3, 112, 112], dataType: .float32)
        let data = input.dataPointer.assumingMemoryBound(to: Float.self)
        withExtendedLifetime(ctx) {
            for i in 0..<area {
                data[i] = Float(bytes[i * 4])
                data[i + area] = Float(bytes[i * 4 + 1])
                data[i + 2 * area] = Float(bytes[i * 4 + 2])
            }
        }
        let provider = try MLDictionaryFeatureProvider(dictionary: ["rgb": MLFeatureValue(multiArray: input)])
        // Share a single Core ML model. Image decoding and alignment stay parallel.
        predictionLock.lock()
        defer { predictionLock.unlock() }
        let result = try model.prediction(from: provider)
        guard let features = result.featureValue(for: "embedding")?.multiArrayValue, features.count == 128,
              let vector = FaceSample.normalized((0..<128).map { features[$0].floatValue }) else {
            throw Issue.invalidFeatures
        }
        return vector
    }
}
