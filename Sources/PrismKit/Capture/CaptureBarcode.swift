// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import Vision

struct CapturedBarcode: Equatable, Identifiable {
    let id: String
    let payload: String
    let symbology: String
    let isWebURL: Bool
    let boundingBox: CGRect
}

enum CaptureBarcode {
    /// Optional hook wired by App/ContentExtractor to run Vision barcode scan in short-lived isolated worker.
    static var subprocessRecognizer: ((_ image: CGImage, _ isCancelled: @escaping @Sendable () -> Bool) -> [CapturedBarcode])?

    static func recognizeInProcess(in image: CGImage) -> [CapturedBarcode] {
        guard image.width > 0, image.height > 0 else { return [] }
        return autoreleasepool {
            let request = VNDetectBarcodesRequest()
            do {
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            } catch {
                return []
            }
            let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            var results: [CapturedBarcode] = []
            for (index, observation) in (request.results ?? []).enumerated() {
                guard let payload = observation.payloadStringValue, !payload.isEmpty else { continue }
                let pixelRect = VNImageRectForNormalizedRect(observation.boundingBox, image.width, image.height)
                    .intersection(bounds)
                let symbology = observation.symbology.rawValue
                let id = "\(index)|\(symbology)|\(Int(pixelRect.minX.rounded()))|\(Int(pixelRect.minY.rounded()))"
                results.append(CapturedBarcode(
                    id: id,
                    payload: payload,
                    symbology: symbology,
                    isWebURL: isWebURL(payload),
                    boundingBox: pixelRect
                ))
            }
            return results
        }
    }

    static func recognize(in image: CGImage, isCancelled: @escaping @Sendable () -> Bool = { false }) -> [CapturedBarcode] {
        guard !isCancelled() else { return [] }
        if let subprocessRecognizer {
            return subprocessRecognizer(image, isCancelled)
        }
        return recognizeInProcess(in: image)
    }

    static func isWebURL(_ payload: String) -> Bool {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            return false
        }
        return true
    }
}
