import Accelerate
import Foundation

/// 像素热路径的 Accelerate 实现。
///
/// 这里只做等价改写：整数运算在 Float/Double 里都能精确表示，也没有换成近似核
/// （例如没有用 Lanczos 缩放去代替块平均），所以输出与原标量版本一致，
/// `GroupingProfile` 里标定过的阈值不需要重新标定。
enum PixelMath {
    static let binCount = 256

    /// 一次 SIMD 扫描算出 256 桶直方图，替代逐像素循环。
    static func histogram(_ pixels: [UInt8], width: Int, height: Int) -> [Int] {
        var bins = [vImagePixelCount](repeating: 0, count: binCount)
        guard width > 0, height > 0, pixels.count >= width * height else {
            return bins.map { Int($0) }
        }

        pixels.withUnsafeBufferPointer { buffer in
            var image = vImage_Buffer(
                data: UnsafeMutableRawPointer(mutating: buffer.baseAddress),
                height: vImagePixelCount(height),
                width: vImagePixelCount(width),
                rowBytes: width
            )
            _ = vImageHistogramCalculation_Planar8(&image, &bins, vImage_Flags(kvImageNoFlags))
        }
        return bins.map { Int($0) }
    }

    /// 3×3 拉普拉斯 `[0,-1,0; -1,4,-1; 0,-1,0]` 响应在指定区域上的方差。
    ///
    /// 逐行用 vDSP 做邻居求和与缩放，响应值与标量版本一样是精确整数；只有每行的
    /// 和/平方和用 Float 累加（相对误差 ~1e-7，远小于 `blurRawCap` 一类的阈值）。
    /// 调用方负责把区域裁剪到 `[1, width-1) × [1, height-1)` 之内。
    static func laplacianVariance(
        _ pixels: [UInt8],
        width: Int,
        height: Int,
        xStart: Int,
        yStart: Int,
        xEnd: Int,
        yEnd: Int
    ) -> Double {
        let regionWidth = xEnd - xStart
        let regionHeight = yEnd - yStart
        guard regionWidth > 2, regionHeight > 2,
              xStart >= 1, yStart >= 1,
              xEnd <= width - 1, yEnd <= height - 1,
              pixels.count >= width * height else {
            return 0
        }

        let rows = UnsafeMutableBufferPointer<Float>.allocate(capacity: 3 * width)
        let scratch = UnsafeMutableBufferPointer<Float>.allocate(capacity: 4 * regionWidth)
        defer {
            rows.deallocate()
            scratch.deallocate()
        }
        guard let rowsBase = rows.baseAddress, let scratchBase = scratch.baseAddress else {
            return 0
        }

        // 三行滚动缓冲：up / mid / down 指向同一块内存里的三行。
        var up = rowsBase
        var mid = rowsBase + width
        var down = rowsBase + 2 * width
        let neighbor = scratchBase
        let vertical = scratchBase + regionWidth
        let scaled = scratchBase + 2 * regionWidth
        let response = scratchBase + 3 * regionWidth

        let length = vDSP_Length(regionWidth)
        var four: Float = 4
        var total = 0.0
        var totalSquares = 0.0

        pixels.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            vDSP_vfltu8(base + (yStart - 1) * width, 1, up, 1, vDSP_Length(width))
            vDSP_vfltu8(base + yStart * width, 1, mid, 1, vDSP_Length(width))

            for y in yStart..<yEnd {
                vDSP_vfltu8(base + (y + 1) * width, 1, down, 1, vDSP_Length(width))

                // 上下左右四个邻居之和，只取 [xStart, xEnd) 这一段。
                vDSP_vadd(mid + xStart - 1, 1, mid + xStart + 1, 1, neighbor, 1, length)
                vDSP_vadd(up + xStart, 1, down + xStart, 1, vertical, 1, length)
                vDSP_vadd(neighbor, 1, vertical, 1, neighbor, 1, length)

                vDSP_vsmul(mid + xStart, 1, &four, scaled, 1, length)
                vDSP_vsub(neighbor, 1, scaled, 1, response, 1, length)

                var rowSum: Float = 0
                var rowSquares: Float = 0
                vDSP_sve(response, 1, &rowSum, length)
                vDSP_svesq(response, 1, &rowSquares, length)
                total += Double(rowSum)
                totalSquares += Double(rowSquares)

                let recycled = up
                up = mid
                mid = down
                down = recycled
            }
        }

        let count = Double(regionWidth * regionHeight)
        let mean = total / count
        return max(0, totalSquares / count - mean * mean)
    }

    /// 按 `columns × rows` 个矩形块求像素和。块的划分与逐像素版本完全一致，
    /// 和是精确整数（Double 累加），调用方再决定怎么取平均。
    struct BlockSums {
        let sums: [Double]
        let counts: [Int]
    }

    static func blockSums(
        _ pixels: [UInt8],
        width: Int,
        height: Int,
        columns: Int,
        rows: Int
    ) -> BlockSums {
        var sums = [Double](repeating: 0, count: max(0, columns * rows))
        var counts = [Int](repeating: 0, count: max(0, columns * rows))
        guard width > 0, height > 0, columns > 0, rows > 0,
              pixels.count >= width * height else {
            return BlockSums(sums: sums, counts: counts)
        }

        let accumulator = UnsafeMutableBufferPointer<Double>.allocate(capacity: width)
        let running = UnsafeMutableBufferPointer<Double>.allocate(capacity: width)
        let planes = UnsafeMutableBufferPointer<Float>.allocate(capacity: 2 * width)
        defer {
            accumulator.deallocate()
            running.deallocate()
            planes.deallocate()
        }
        guard let accumulatorBase = accumulator.baseAddress,
              let runningBase = running.baseAddress,
              let planesBase = planes.baseAddress else {
            return BlockSums(sums: sums, counts: counts)
        }
        let rowBuffer = planesBase
        let vertical = planesBase + width

        // 列边界与逐像素版本的 `cellX * width / columns` / `max(x0 + 1, ...)` 保持一致。
        let columnEdges = (0...columns).map { index -> (start: Int, end: Int) in
            let start = index * width / columns
            guard index < columns else { return (start, start) }
            let end = min(max(start + 1, (index + 1) * width / columns), width)
            return (start, end)
        }
        let rowEdges = (0...rows).map { index -> (start: Int, end: Int) in
            let start = index * height / rows
            guard index < rows else { return (start, start) }
            let end = min(max(start + 1, (index + 1) * height / rows), height)
            return (start, end)
        }

        var one = 1.0
        let widthCount = vDSP_Length(width)

        pixels.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            for row in 0..<rows {
                let (rowStart, rowEnd) = rowEdges[row]
                guard rowEnd > rowStart else { continue }

                // 先把这一块行内的像素按列累加：vertical[x] = Σ_y pixels[y][x]
                // 累加值不超过 255 × 行数，Float 里是精确整数。
                vDSP_vclr(vertical, 1, widthCount)
                for y in rowStart..<rowEnd {
                    vDSP_vfltu8(base + y * width, 1, rowBuffer, 1, widthCount)
                    vDSP_vadd(vertical, 1, rowBuffer, 1, vertical, 1, widthCount)
                }
                // 再对列做前缀和；列方向累加可能超过 Float 的整数精度，所以换成 Double，
                // 这样任意列区间求和都是两次查表，且结果精确。
                vDSP_vspdp(vertical, 1, accumulatorBase, 1, widthCount)
                vDSP_vrsumD(accumulatorBase, 1, &one, runningBase, 1, widthCount)

                for column in 0..<columns {
                    let (columnStart, columnEnd) = columnEdges[column]
                    guard columnEnd > columnStart else { continue }
                    let index = row * columns + column
                    // vDSP_vrsum 的前缀和从第二个元素开始（C[0] = 0 且不包含 A[0]），
                    // 所以首列要补回第一列，其余列取两次查表之差。
                    let first = accumulatorBase[0]
                    let before = columnStart > 0 ? runningBase[columnStart - 1] + first : 0
                    sums[index] = runningBase[columnEnd - 1] + first - before
                    counts[index] = (columnEnd - columnStart) * (rowEnd - rowStart)
                }
            }
        }

        return BlockSums(sums: sums, counts: counts)
    }

    /// 掩码像素（`mask` 取 0/1）的标准差，用于 RAW 高光/阴影区域的平坦度判断。
    static func maskedStandardDeviation(_ pixels: [UInt8], mask: [UInt8]) -> Double {
        let count = min(pixels.count, mask.count)
        guard count > 1 else { return 0 }

        let masked = UnsafeMutableBufferPointer<Double>.allocate(capacity: count)
        let maskValues = UnsafeMutableBufferPointer<Double>.allocate(capacity: count)
        defer {
            masked.deallocate()
            maskValues.deallocate()
        }
        guard let maskedBase = masked.baseAddress, let maskBase = maskValues.baseAddress else {
            return 0
        }

        let length = vDSP_Length(count)
        var selected = 0.0
        var sum = 0.0
        var sumSquares = 0.0
        pixels.withUnsafeBufferPointer { values in
            mask.withUnsafeBufferPointer { flags in
                guard let valuesBase = values.baseAddress, let flagsBase = flags.baseAddress else {
                    return
                }
                vDSP_vfltu8D(valuesBase, 1, maskedBase, 1, length)
                vDSP_vfltu8D(flagsBase, 1, maskBase, 1, length)
                vDSP_vmulD(maskedBase, 1, maskBase, 1, maskedBase, 1, length)
                vDSP_sveD(maskBase, 1, &selected, length)
                vDSP_sveD(maskedBase, 1, &sum, length)
                vDSP_svesqD(maskedBase, 1, &sumSquares, length)
            }
        }

        guard selected > 0 else { return 0 }
        let mean = sum / selected
        return max(0, sumSquares / selected - mean * mean).squareRoot()
    }
}
