// SPDX-License-Identifier: MIT

import CoreGraphics

struct RulerMeasurement: Equatable {
    let originPixel: CGPoint
    let left: Int
    let right: Int
    let up: Int
    let down: Int
    let horizontalPx: Int
    let verticalPx: Int
    let horizontalPt: CGFloat
    let verticalPt: CGFloat
    let horizontalSegment: (CGPoint, CGPoint)
    let verticalSegment: (CGPoint, CGPoint)

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.originPixel == rhs.originPixel
            && lhs.left == rhs.left
            && lhs.right == rhs.right
            && lhs.up == rhs.up
            && lhs.down == rhs.down
            && lhs.horizontalPx == rhs.horizontalPx
            && lhs.verticalPx == rhs.verticalPx
            && lhs.horizontalPt == rhs.horizontalPt
            && lhs.verticalPt == rhs.verticalPt
            && lhs.horizontalSegment.0 == rhs.horizontalSegment.0
            && lhs.horizontalSegment.1 == rhs.horizontalSegment.1
            && lhs.verticalSegment.0 == rhs.verticalSegment.0
            && lhs.verticalSegment.1 == rhs.verticalSegment.1
    }
}

enum CaptureRuler {
    private static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let rgbaFormat = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

    static func measure(
        at pixelPoint: CGPoint,
        in image: CGImage,
        scale: CGFloat,
        colorThreshold: Int = 24,
        maxDistance: Int = 4000
    ) -> RulerMeasurement? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let px = Int(floor(pixelPoint.x))
        let py = Int(floor(pixelPoint.y))
        guard px >= 0, px < width, py >= 0, py < height else { return nil }

        let limit = max(0, maxDistance)
        let minX = max(0, px - limit)
        let maxX = min(width - 1, px + limit)
        let hSpan = maxX - minX + 1

        let minY = max(0, py - limit)
        let maxY = min(height - 1, py + limit)
        let vSpan = maxY - minY + 1

        guard let hCrop = image.cropping(to: CGRect(x: minX, y: py, width: hSpan, height: 1)),
              let hCtx = CGContext(data: nil, width: hSpan, height: 1, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: srgb, bitmapInfo: rgbaFormat),
              let hData = hCtx.data else {
            return nil
        }
        hCtx.interpolationQuality = .none
        hCtx.draw(hCrop, in: CGRect(x: 0, y: 0, width: hSpan, height: 1))

        guard let vCrop = image.cropping(to: CGRect(x: px, y: minY, width: 1, height: vSpan)),
              let vCtx = CGContext(data: nil, width: 1, height: vSpan, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: srgb, bitmapInfo: rgbaFormat),
              let vData = vCtx.data else {
            return nil
        }
        vCtx.interpolationQuality = .none
        vCtx.draw(vCrop, in: CGRect(x: 0, y: 0, width: 1, height: vSpan))

        let hBytes = hData.assumingMemoryBound(to: UInt8.self)
        let vBytes = vData.assumingMemoryBound(to: UInt8.self)
        let vStride = vCtx.bytesPerRow
        let originXIndex = px - minX
        let r0 = Int(hBytes[originXIndex * 4])
        let g0 = Int(hBytes[originXIndex * 4 + 1])
        let b0 = Int(hBytes[originXIndex * 4 + 2])

        @inline(__always)
        func matches(_ bytes: UnsafePointer<UInt8>, byteOffset: Int) -> Bool {
            let dr = abs(Int(bytes[byteOffset]) - r0)
            let dg = abs(Int(bytes[byteOffset + 1]) - g0)
            let db = abs(Int(bytes[byteOffset + 2]) - b0)
            return max(dr, max(dg, db)) <= colorThreshold
        }

        var left = 0
        while originXIndex - left - 1 >= 0, left < limit, matches(hBytes, byteOffset: (originXIndex - left - 1) * 4) {
            left += 1
        }
        var right = 0
        while originXIndex + right + 1 < hSpan, right < limit, matches(hBytes, byteOffset: (originXIndex + right + 1) * 4) {
            right += 1
        }

        let originYIndex = py - minY
        var up = 0
        while originYIndex - up - 1 >= 0, up < limit, matches(vBytes, byteOffset: (originYIndex - up - 1) * vStride) {
            up += 1
        }
        var down = 0
        while originYIndex + down + 1 < vSpan, down < limit, matches(vBytes, byteOffset: (originYIndex + down + 1) * vStride) {
            down += 1
        }

        let horizontalPx = left + 1 + right
        let verticalPx = up + 1 + down
        let safeScale = scale > 0 ? scale : 1.0
        let hStart = CGPoint(x: CGFloat(px - left), y: CGFloat(py) + 0.5)
        let hEnd = CGPoint(x: CGFloat(px + right + 1), y: CGFloat(py) + 0.5)
        let vStart = CGPoint(x: CGFloat(px) + 0.5, y: CGFloat(py - up))
        let vEnd = CGPoint(x: CGFloat(px) + 0.5, y: CGFloat(py + down + 1))

        return RulerMeasurement(
            originPixel: CGPoint(x: px, y: py),
            left: left,
            right: right,
            up: up,
            down: down,
            horizontalPx: horizontalPx,
            verticalPx: verticalPx,
            horizontalPt: CGFloat(horizontalPx) / safeScale,
            verticalPt: CGFloat(verticalPx) / safeScale,
            horizontalSegment: (hStart, hEnd),
            verticalSegment: (vStart, vEnd)
        )
    }
}
