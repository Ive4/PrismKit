// SPDX-License-Identifier: MIT

import CoreGraphics
import CoreImage
import Foundation
import Vision

/// 本地零模型一键抠图（基于 macOS 14+ Vision `VNGenerateForegroundInstanceMaskRequest`）。
enum CaptureCutout {
    /// 隔离进程或本机直接执行前景分割，返回裁剪到前景外接框且带透明通道的 `CGImage`。
    static func removeBackgroundInProcess(from image: CGImage) -> CGImage? {
        guard image.width > 0, image.height > 0 else { return nil }
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
            guard let observation = request.results?.first,
                  !observation.allInstances.isEmpty else {
                return nil
            }
            let maskedBuffer = try observation.generateMaskedImage(
                ofInstances: observation.allInstances,
                from: handler,
                croppedToInstancesExtent: true
            )
            let ciImage = CIImage(cvPixelBuffer: maskedBuffer)
            guard !ciImage.extent.isEmpty else { return nil }
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let context = CIContext(options: [.workingColorSpace: colorSpace])
            return context.createCGImage(
                ciImage,
                from: ciImage.extent,
                format: .RGBA8,
                colorSpace: colorSpace
            )
        } catch {
            return nil
        }
    }

    /// 优先通过可回收短命子进程执行抠图并导出透明 PNG，避免主进程常驻 Vision/CoreML 模型内存。
    static func removeBackgroundPNG(
        from image: CGImage,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) -> Data? {
        ContentExtractor.removeBackgroundInSubprocess(in: image, isCancelled: isCancelled)
    }
}
