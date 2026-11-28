import AppKit
import CryptoKit

/// Produces irreversible mosaic and secure-blur images from a base bitmap,
/// shared by the on-screen canvas and the exporter so both look identical.
///
/// Both effects coarsely quantize each cell and permute/blend across a
/// multi-cell neighborhood using `SHA256`. `mosaic` keeps crisp tiles;
/// `secureBlur` runs an O(W*H) separable sliding-window box blur across the
/// scrambled tiles.
final class ImageEffects {
    private let base: CGImage
    private let mosaicCache = NSCache<NSNumber, CGImage>()
    private let blurCache = NSCache<NSNumber, CGImage>()

    private static let cacheCountLimit = 8
    private static let cacheCostLimitBytes = 64 * 1024 * 1024

    init(base: CGImage) {
        self.base = base
        mosaicCache.countLimit = Self.cacheCountLimit
        mosaicCache.totalCostLimit = Self.cacheCostLimitBytes
        blurCache.countLimit = Self.cacheCountLimit
        blurCache.totalCostLimit = Self.cacheCostLimitBytes
    }

    var mosaic: CGImage? { mosaic(blockSize: nil) }
    var blurred: CGImage? { secureBlur(radius: nil) }

    func mosaic(blockSize: Int? = nil) -> CGImage? {
        let size = resolvedBlockSize(blockSize)
        guard size > 0 else { return nil }
        let key = NSNumber(value: size)
        if let cached = mosaicCache.object(forKey: key) { return cached }
        guard var buffer = scrambledBuffer(cellSize: size),
              let image = makeImage(from: &buffer.pixels, width: buffer.width, height: buffer.height) else {
            return nil
        }
        mosaicCache.setObject(image, forKey: key, cost: buffer.width * buffer.height * 4)
        return image
    }

    func secureBlur(radius: Int? = nil) -> CGImage? {
        let size = resolvedBlockSize(radius)
        guard size > 0 else { return nil }
        let key = NSNumber(value: size)
        if let cached = blurCache.object(forKey: key) { return cached }
        guard var buffer = scrambledBuffer(cellSize: size) else { return nil }
        let blurRadius = max(4, size * 2 / 3)
        smoothBoxBlur(&buffer.pixels, width: buffer.width, height: buffer.height, radius: blurRadius)
        guard let image = makeImage(from: &buffer.pixels, width: buffer.width, height: buffer.height) else {
            return nil
        }
        blurCache.setObject(image, forKey: key, cost: buffer.width * buffer.height * 4)
        return image
    }

    private func resolvedBlockSize(_ requested: Int?) -> Int {
        let width = base.width
        let height = base.height
        guard width > 0, height > 0 else { return 0 }
        let defaultSize = max(12, min(width, height) / 32)
        return max(8, min(max(width, height), requested ?? defaultSize))
    }

    private func scrambledBuffer(cellSize size: Int) -> (pixels: [UInt8], width: Int, height: Int)? {
        let width = base.width
        let height = base.height
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let context = makeRGBAContext(pixels: &pixels, width: width, height: height) else { return nil }
        context.draw(base, in: CGRect(x: 0, y: 0, width: width, height: height))

        let cols = (width + size - 1) / size
        let rows = (height + size - 1) / size
        let step = 48
        func quantize(_ value: Int) -> UInt8 {
            UInt8(clamping: ((value + step / 2) / step) * step)
        }

        var quantizedGrid = [UInt8](repeating: 0, count: cols * rows * 3)
        for cy in 0..<rows {
            let yStart = cy * size
            let yEnd = min(yStart + size, height)
            for cx in 0..<cols {
                let xStart = cx * size
                let xEnd = min(xStart + size, width)
                var rSum = 0, gSum = 0, bSum = 0, count = 0
                for y in yStart..<yEnd {
                    let rowOffset = y * bytesPerRow
                    for x in xStart..<xEnd {
                        let offset = rowOffset + x * 4
                        rSum += Int(pixels[offset])
                        gSum += Int(pixels[offset + 1])
                        bSum += Int(pixels[offset + 2])
                        count += 1
                    }
                }
                let idx = (cy * cols + cx) * 3
                if count > 0 {
                    quantizedGrid[idx] = quantize(rSum / count)
                    quantizedGrid[idx + 1] = quantize(gSum / count)
                    quantizedGrid[idx + 2] = quantize(bSum / count)
                }
            }
        }

        let seedDigest = Array(SHA256.hash(data: Data(quantizedGrid)))
        for cy in 0..<rows {
            let yStart = cy * size
            let yEnd = min(yStart + size, height)
            let minY = max(0, cy - 2)
            let maxY = min(rows - 1, cy + 2)
            for cx in 0..<cols {
                let xStart = cx * size
                let xEnd = min(xStart + size, width)
                let minX = max(0, cx - 2)
                let maxX = min(cols - 1, cx + 2)

                var neighbors: [(r: Int, g: Int, b: Int)] = []
                neighbors.reserveCapacity(25)
                var sumR = 0, sumG = 0, sumB = 0
                var minR = 255, maxR = 0, minG = 255, maxG = 0, minB = 255, maxB = 0
                for ny in minY...maxY {
                    for nx in minX...maxX {
                        let idx = (ny * cols + nx) * 3
                        let r = Int(quantizedGrid[idx])
                        let g = Int(quantizedGrid[idx + 1])
                        let b = Int(quantizedGrid[idx + 2])
                        neighbors.append((r, g, b))
                        sumR += r; sumG += g; sumB += b
                        minR = min(minR, r); maxR = max(maxR, r)
                        minG = min(minG, g); maxG = max(maxG, g)
                        minB = min(minB, b); maxB = max(maxB, b)
                    }
                }

                var hasher = SHA256()
                hasher.update(data: Data(seedDigest))
                let coords = [UInt32(cx).littleEndian, UInt32(cy).littleEndian, UInt32(size).littleEndian]
                coords.withUnsafeBytes { hasher.update(bufferPointer: $0) }
                let digest = Array(hasher.finalize())

                let nCount = neighbors.count
                let avgR = sumR / nCount
                let avgG = sumG / nCount
                let avgB = sumB / nCount
                let picked = neighbors[Int(digest[0]) % nCount]
                let weight = 96 + (Int(digest[1]) % 65)
                var r = (avgR * weight + picked.r * (256 - weight)) / 256
                var g = (avgG * weight + picked.g * (256 - weight)) / 256
                var b = (avgB * weight + picked.b * (256 - weight)) / 256

                let hasContrast = (maxR - minR) + (maxG - minG) + (maxB - minB) > 0
                if hasContrast {
                    r += (Int(digest[2]) % 33) - 16
                    g += (Int(digest[3]) % 33) - 16
                    b += (Int(digest[4]) % 33) - 16
                }

                let tileR = UInt8(clamping: r)
                let tileG = UInt8(clamping: g)
                let tileB = UInt8(clamping: b)
                for y in yStart..<yEnd {
                    let rowOffset = y * bytesPerRow
                    for x in xStart..<xEnd {
                        let offset = rowOffset + x * 4
                        pixels[offset] = tileR
                        pixels[offset + 1] = tileG
                        pixels[offset + 2] = tileB
                        pixels[offset + 3] = 255
                    }
                }
            }
        }
        return (pixels, width, height)
    }

    /// O(W*H) two-pass separable sliding-window box blur.
    private func smoothBoxBlur(_ pixels: inout [UInt8], width: Int, height: Int, radius: Int) {
        guard radius > 1, width > 1, height > 1 else { return }
        let bytesPerRow = width * 4
        var temp = pixels
        let r = min(radius, min(width - 1, height - 1))

        for _ in 0..<2 {
            for y in 0..<height {
                let rowOffset = y * bytesPerRow
                let initialRight = min(width - 1, r)
                var sumR = 0, sumG = 0, sumB = 0
                var count = initialRight + 1
                for sx in 0...initialRight {
                    let off = rowOffset + sx * 4
                    sumR += Int(pixels[off])
                    sumG += Int(pixels[off + 1])
                    sumB += Int(pixels[off + 2])
                }
                temp[rowOffset] = UInt8(sumR / count)
                temp[rowOffset + 1] = UInt8(sumG / count)
                temp[rowOffset + 2] = UInt8(sumB / count)
                temp[rowOffset + 3] = 255

                for x in 1..<width {
                    let enterX = x + r
                    if enterX < width {
                        let off = rowOffset + enterX * 4
                        sumR += Int(pixels[off])
                        sumG += Int(pixels[off + 1])
                        sumB += Int(pixels[off + 2])
                        count += 1
                    }
                    let leaveX = x - r - 1
                    if leaveX >= 0 {
                        let off = rowOffset + leaveX * 4
                        sumR -= Int(pixels[off])
                        sumG -= Int(pixels[off + 1])
                        sumB -= Int(pixels[off + 2])
                        count -= 1
                    }
                    let dst = rowOffset + x * 4
                    temp[dst] = UInt8(sumR / count)
                    temp[dst + 1] = UInt8(sumG / count)
                    temp[dst + 2] = UInt8(sumB / count)
                    temp[dst + 3] = 255
                }
            }

            for x in 0..<width {
                let colOffset = x * 4
                let initialBottom = min(height - 1, r)
                var sumR = 0, sumG = 0, sumB = 0
                var count = initialBottom + 1
                for sy in 0...initialBottom {
                    let off = sy * bytesPerRow + colOffset
                    sumR += Int(temp[off])
                    sumG += Int(temp[off + 1])
                    sumB += Int(temp[off + 2])
                }
                pixels[colOffset] = UInt8(sumR / count)
                pixels[colOffset + 1] = UInt8(sumG / count)
                pixels[colOffset + 2] = UInt8(sumB / count)
                pixels[colOffset + 3] = 255

                for y in 1..<height {
                    let enterY = y + r
                    if enterY < height {
                        let off = enterY * bytesPerRow + colOffset
                        sumR += Int(temp[off])
                        sumG += Int(temp[off + 1])
                        sumB += Int(temp[off + 2])
                        count += 1
                    }
                    let leaveY = y - r - 1
                    if leaveY >= 0 {
                        let off = leaveY * bytesPerRow + colOffset
                        sumR -= Int(temp[off])
                        sumG -= Int(temp[off + 1])
                        sumB -= Int(temp[off + 2])
                        count -= 1
                    }
                    let dst = y * bytesPerRow + colOffset
                    pixels[dst] = UInt8(sumR / count)
                    pixels[dst + 1] = UInt8(sumG / count)
                    pixels[dst + 2] = UInt8(sumB / count)
                    pixels[dst + 3] = 255
                }
            }
        }
    }

    private func makeImage(from pixels: inout [UInt8], width: Int, height: Int) -> CGImage? {
        makeRGBAContext(pixels: &pixels, width: width, height: height)?.makeImage()
    }

    private func makeRGBAContext(pixels: inout [UInt8], width: Int, height: Int) -> CGContext? {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        return CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )
    }
}
