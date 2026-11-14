import CoreGraphics
import XCTest

@testable import PicPicker

/// 逐像素实现（重构前的写法）作为参照，确认 Accelerate 版本算出来的是同一个数。
final class PixelMathTests: XCTestCase {
    // MARK: - 参照实现

    private func referenceExposureMetrics(
        _ pixels: [UInt8],
        width: Int,
        height: Int
    ) -> (mean: Double, std: Double, clipped: Double, low: Double, high: Double) {
        var histogram = [Int](repeating: 0, count: 256)
        var sum = 0.0
        var sumSquares = 0.0
        for value in pixels {
            histogram[Int(value)] += 1
            let normalized = Double(value) / 255
            sum += normalized
            sumSquares += normalized * normalized
        }
        let count = Double(pixels.count)
        let mean = sum / count
        let variance = max(0, sumSquares / count - mean * mean)
        let low = histogram[0...2].reduce(0, +)
        let high = histogram[253...255].reduce(0, +)
        return (
            mean,
            sqrt(variance),
            Double(low + high) / count,
            Double(low) / count,
            Double(high) / count
        )
    }

    private func referenceSharpness(
        _ pixels: [UInt8],
        width: Int,
        height: Int,
        rect: CGRect?
    ) -> Double {
        var region = rect ?? CGRect(x: 0, y: 0, width: width, height: height)
        region = region.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        if region.width < 3 || region.height < 3 {
            region = CGRect(x: 0, y: 0, width: width, height: height)
        }
        let x0 = max(1, Int(region.minX.rounded(.down)))
        let y0 = max(1, Int(region.minY.rounded(.down)))
        let x1 = min(width - 1, Int(region.maxX.rounded(.up)))
        let y1 = min(height - 1, Int(region.maxY.rounded(.up)))
        guard x1 - x0 > 2, y1 - y0 > 2 else { return 0 }

        var sum = 0.0
        var sumSquares = 0.0
        var sampleCount = 0
        for y in y0..<y1 {
            let row = y * width
            for x in x0..<x1 {
                let response = Int(pixels[row + x]) * 4
                    - Int(pixels[row + x - 1])
                    - Int(pixels[row + x + 1])
                    - Int(pixels[row - width + x])
                    - Int(pixels[row + width + x])
                let value = Double(response)
                sum += value
                sumSquares += value * value
                sampleCount += 1
            }
        }
        guard sampleCount > 0 else { return 0 }
        let mean = sum / Double(sampleCount)
        return max(0, sumSquares / Double(sampleCount) - mean * mean)
    }

    private func referenceBlockMeans(
        _ pixels: [UInt8],
        width: Int,
        height: Int,
        columns: Int,
        rows: Int
    ) -> [Double] {
        var cells = [Double](repeating: 0, count: columns * rows)
        for cellY in 0..<rows {
            let y0 = cellY * height / rows
            let y1 = max(y0 + 1, (cellY + 1) * height / rows)
            for cellX in 0..<columns {
                let x0 = cellX * width / columns
                let x1 = max(x0 + 1, (cellX + 1) * width / columns)
                var sum = 0
                var count = 0
                for y in y0..<min(y1, height) {
                    let row = y * width
                    for x in x0..<min(x1, width) {
                        sum += Int(pixels[row + x])
                        count += 1
                    }
                }
                cells[cellY * columns + cellX] = count > 0 ? Double(sum) / Double(count) : 0
            }
        }
        return cells
    }

    private func referenceDHash(_ pixels: [UInt8], width: Int, height: Int) -> UInt64 {
        let targetWidth = 9
        let targetHeight = 8
        let cells = referenceBlockMeans(
            pixels,
            width: width,
            height: height,
            columns: targetWidth,
            rows: targetHeight
        )
        var hash: UInt64 = 0
        var bit = 0
        for row in 0..<targetHeight {
            for column in 0..<(targetWidth - 1) {
                if cells[row * targetWidth + column] < cells[row * targetWidth + column + 1] {
                    hash |= (1 << UInt64(bit))
                }
                bit += 1
            }
        }
        return hash
    }

    private func referenceSignature(
        _ pixels: [UInt8],
        width: Int,
        height: Int
    ) -> ThumbnailSignature {
        let side = ThumbnailSignature.side
        let means = referenceBlockMeans(
            pixels,
            width: width,
            height: height,
            columns: side,
            rows: side
        )
        var luma = [UInt8](repeating: 0, count: side * side)
        for cellY in 0..<side {
            let y0 = cellY * height / side
            let y1 = max(y0 + 1, (cellY + 1) * height / side)
            for cellX in 0..<side {
                let x0 = cellX * width / side
                let x1 = max(x0 + 1, (cellX + 1) * width / side)
                let count = (min(y1, height) - y0) * (min(x1, width) - x0)
                let index = cellY * side + cellX
                luma[index] = count > 0 ? UInt8(means[index]) : 0
            }
        }

        var edge = [UInt8](repeating: 0, count: side * side)
        for y in 1..<(side - 1) {
            let row = y * side
            for x in 1..<(side - 1) {
                let gx = Int(luma[row + x + 1]) - Int(luma[row + x - 1])
                let gy = Int(luma[row + side + x]) - Int(luma[row - side + x])
                edge[row + x] = UInt8(min(255, abs(gx) + abs(gy)))
            }
        }

        let coarseSide = ThumbnailSignature.coarseSide
        let factor = side / coarseSide
        var coarse = [UInt8](repeating: 0, count: coarseSide * coarseSide)
        for cellY in 0..<coarseSide {
            for cellX in 0..<coarseSide {
                var sum = 0
                for y in 0..<factor {
                    let row = (cellY * factor + y) * side
                    for x in 0..<factor {
                        sum += Int(luma[row + cellX * factor + x])
                    }
                }
                coarse[cellY * coarseSide + cellX] = UInt8(sum / (factor * factor))
            }
        }

        return ThumbnailSignature(luma: luma, edge: edge, coarse: coarse)
    }

    // MARK: - 测试数据

    private func pattern(_ x: Int, _ y: Int) -> Double {
        let base = sin(Double(x) / 9.0) * cos(Double(y) / 11.0)
        let detail = sin(Double(x + y) / 3.5) * cos(Double(x - y) / 4.5)
        let blob = exp(-(pow(Double(x) - 90, 2) + pow(Double(y) - 160, 2)) / 2000)
        return 128 + base * 55 + detail * 25 + blob * 90
    }

    private func pixels(width: Int, height: Int, _ value: (Int, Int) -> Double) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                buffer[y * width + x] = UInt8(min(255, max(0, value(x, y).rounded())))
            }
        }
        return buffer
    }

    private func grayImage(width: Int, height: Int, pixels: [UInt8]) -> CGImage {
        var buffer = pixels
        return buffer.withUnsafeMutableBytes { raw -> CGImage in
            let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )!
            return context.makeImage()!
        }
    }

    private static let sizes: [(width: Int, height: Int)] = [
        (4, 4),
        (9, 8),
        (17, 13),
        (96, 96),
        (200, 101),
        (333, 480)
    ]

    // MARK: - 曝光统计

    func testExposureMetricsMatchScalarReference() throws {
        for size in Self.sizes {
            let buffer = pixels(width: size.width, height: size.height) { x, y in
                pattern(x, y)
            }
            let image = grayImage(width: size.width, height: size.height, pixels: buffer)
            let gray = try XCTUnwrap(GrayImage(cgImage: image))
            let metrics = gray.exposureMetrics()
            let reference = referenceExposureMetrics(
                buffer,
                width: size.width,
                height: size.height
            )

            XCTAssertEqual(metrics.mean, reference.mean, accuracy: 1e-9, "mean \(size)")
            XCTAssertEqual(
                metrics.standardDeviation,
                reference.std,
                accuracy: 1e-9,
                "std \(size)"
            )
            XCTAssertEqual(
                metrics.clippedFraction,
                reference.clipped,
                accuracy: 1e-9,
                "clipped \(size)"
            )
            XCTAssertEqual(
                metrics.shadowClipped,
                reference.low,
                accuracy: 1e-9,
                "shadow \(size)"
            )
            XCTAssertEqual(
                metrics.highlightClipped,
                reference.high,
                accuracy: 1e-9,
                "highlight \(size)"
            )
        }
    }

    func testExposureMetricsHandleUniformAndEmptyImages() throws {
        let buffer = [UInt8](repeating: 77, count: 64 * 64)
        let image = grayImage(width: 64, height: 64, pixels: buffer)
        let gray = try XCTUnwrap(GrayImage(cgImage: image))
        let metrics = gray.exposureMetrics()
        XCTAssertEqual(metrics.mean, 77.0 / 255, accuracy: 1e-12)
        XCTAssertEqual(metrics.standardDeviation, 0, accuracy: 1e-12)
        XCTAssertEqual(metrics.clippedFraction, 0, accuracy: 1e-12)
    }

    // MARK: - 清晰度

    func testSharpnessMatchesScalarReference() throws {
        let rects: [CGRect?] = [
            nil,
            CGRect(x: 10, y: 6, width: 60, height: 40),
            CGRect(x: -20, y: -20, width: 500, height: 500),
            CGRect(x: 5, y: 5, width: 2, height: 2)
        ]
        for size in Self.sizes {
            let buffer = pixels(width: size.width, height: size.height) { x, y in
                pattern(x, y) * 0.7 + Double((x * 7 + y * 13) % 23) * 3
            }
            let image = grayImage(width: size.width, height: size.height, pixels: buffer)
            let gray = try XCTUnwrap(GrayImage(cgImage: image))
            for rect in rects {
                let value = gray.sharpness(in: rect)
                let reference = referenceSharpness(
                    buffer,
                    width: size.width,
                    height: size.height,
                    rect: rect
                )
                XCTAssertEqual(
                    value,
                    reference,
                    accuracy: max(1e-6, reference * 1e-5),
                    "sharpness \(size) \(String(describing: rect))"
                )
            }
        }
    }

    // MARK: - 块平均 / dHash / 指纹

    func testBlockSumsMatchScalarReference() {
        for size in Self.sizes {
            let buffer = pixels(width: size.width, height: size.height) { x, y in
                pattern(x, y)
            }
            for grid in [
                (columns: 9, rows: 8),
                (columns: 96, rows: 96),
                (columns: 24, rows: 24)
            ] {
                let blocks = PixelMath.blockSums(
                    buffer,
                    width: size.width,
                    height: size.height,
                    columns: grid.columns,
                    rows: grid.rows
                )
                let reference = referenceBlockMeans(
                    buffer,
                    width: size.width,
                    height: size.height,
                    columns: grid.columns,
                    rows: grid.rows
                )
                for index in reference.indices {
                    let count = blocks.counts[index]
                    let mean = count > 0 ? blocks.sums[index] / Double(count) : 0
                    XCTAssertEqual(
                        mean,
                        reference[index],
                        accuracy: 1e-9,
                        "block \(grid) \(size) #\(index)"
                    )
                }
            }
        }
    }

    func testDHashMatchesScalarReference() throws {
        for size in Self.sizes {
            let buffer = pixels(width: size.width, height: size.height) { x, y in
                pattern(x, y) * 0.9 + Double((x * 5 + y * 3) % 17) * 4
            }
            let image = grayImage(width: size.width, height: size.height, pixels: buffer)
            let gray = try XCTUnwrap(GrayImage(cgImage: image))
            XCTAssertEqual(
                gray.dHash(),
                referenceDHash(buffer, width: size.width, height: size.height),
                "dHash \(size)"
            )
        }
    }

    func testThumbnailSignatureMatchesScalarReference() throws {
        for size in Self.sizes {
            let buffer = pixels(width: size.width, height: size.height) { x, y in
                pattern(x, y) * 0.85 + Double((x * 11 + y * 7) % 29) * 3
            }
            let image = grayImage(width: size.width, height: size.height, pixels: buffer)
            let gray = try XCTUnwrap(GrayImage(cgImage: image))
            let signature = gray.thumbnailSignature()
            let reference = referenceSignature(buffer, width: size.width, height: size.height)
            XCTAssertEqual(signature.luma, reference.luma, "luma \(size)")
            XCTAssertEqual(signature.edge, reference.edge, "edge \(size)")
            XCTAssertEqual(signature.coarse, reference.coarse, "coarse \(size)")
        }
    }

    // MARK: - 掩码标准差

    func testMaskedStandardDeviationMatchesScalarReference() {
        let buffer = pixels(width: 128, height: 64) { x, y in pattern(x, y) }
        var mask = [UInt8](repeating: 0, count: buffer.count)
        for index in buffer.indices where buffer[index] > 200 {
            mask[index] = 1
        }

        var count = 0.0
        var sum = 0.0
        var sumSquares = 0.0
        for index in buffer.indices where mask[index] == 1 {
            let value = Double(buffer[index])
            count += 1
            sum += value
            sumSquares += value * value
        }
        let mean = sum / count
        let reference = max(0, sumSquares / count - mean * mean).squareRoot()

        XCTAssertEqual(
            PixelMath.maskedStandardDeviation(buffer, mask: mask),
            reference,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            PixelMath.maskedStandardDeviation(buffer, mask: [UInt8](repeating: 0, count: buffer.count)),
            0
        )
    }
}
