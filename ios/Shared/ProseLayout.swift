import CoreText
import UIKit

/// Measures the lines once for drawing, selection and tap handling.
struct ProseLayout {
    struct LineInfo {
        let line: CTLine
        /// Baseline Y in top-down UIKit coordinates.
        let baselineY: CGFloat
        let originX: CGFloat
        let visibleWidth: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
        let utf16Range: Range<Int>

        var top: CGFloat { baselineY - ascent }
        var bottom: CGFloat { baselineY + descent }
    }

    let proposedWidth: CGFloat
    let contentWidth: CGFloat
    let size: CGSize
    let isAllLeftAligned: Bool
    let firstBaseline: CGFloat
    let lines: [LineInfo]

    static func makeParagraphStyle(rtl: Bool) -> CTParagraphStyle {
        var dir: CTWritingDirection = rtl ? .rightToLeft : .natural
        var align: CTTextAlignment = rtl ? .right : .natural
        var wrap: CTLineBreakMode = .byWordWrapping
        return withUnsafePointer(to: &dir) { dirPtr in
            withUnsafePointer(to: &align) { alignPtr in
                withUnsafePointer(to: &wrap) { wrapPtr in
                    let settings = [
                        CTParagraphStyleSetting(spec: .baseWritingDirection, valueSize: MemoryLayout<CTWritingDirection>.size, value: dirPtr),
                        CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: alignPtr),
                        CTParagraphStyleSetting(spec: .lineBreakMode, valueSize: MemoryLayout<CTLineBreakMode>.size, value: wrapPtr),
                    ]
                    return CTParagraphStyleCreate(settings, settings.count)
                }
            }
        }
    }

    static func build(
        framesetter: CTFramesetter, fullLength: Int, font: CTFont, width: CGFloat, lineSpacing: CGFloat? = nil
    ) -> ProseLayout {
        let safeWidth = max(1, width)
        let targetFirstBaseline = ceil(CTFontGetAscent(font))
        guard fullLength > 0 else {
            let lineH = ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
            return ProseLayout(
                proposedWidth: safeWidth,
                contentWidth: 0,
                size: CGSize(width: 0, height: lineH),
                isAllLeftAligned: true,
                firstBaseline: targetFirstBaseline,
                lines: []
            )
        }

        // Single-pass typesetting: lay out in a tall box once and reuse the
        // resulting lines for sizing, drawing, hit-testing, and underlining.
        var pathHeight: CGFloat = 10_000
        var frame: CTFrame
        while true {
            let path = CGPath(rect: CGRect(x: 0, y: 0, width: safeWidth, height: pathHeight), transform: nil)
            frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            if visible.length >= fullLength || pathHeight >= 1_000_000 { break }
            pathHeight *= 4
        }

        let ctLines = (CTFrameGetLines(frame) as? [CTLine]) ?? []
        var origins = Array(repeating: CGPoint.zero, count: ctLines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: ctLines.count), &origins)

        let rawFirstBaseline = origins.first.map { pathHeight - $0.y } ?? targetFirstBaseline
        // Align line 0's baseline to SwiftUI's firstTextBaseline without ever
        // pushing taller scripts/diacritics above y = 0.
        let baselineShift = max(0, targetFirstBaseline - rawFirstBaseline)
        // Include the extra leading in the geometry shared by drawing, hits and underlines.
        let lineSpacing = lineSpacing ?? (CTFontGetSize(font) * 0.12).rounded()

        var infos: [LineInfo] = []
        infos.reserveCapacity(ctLines.count)
        var maxLineWidth: CGFloat = 0
        var maxBottom: CGFloat = 0
        var allLeft = true
        for i in ctLines.indices {
            let line = ctLines[i]
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let rawWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            let trailing = CGFloat(CTLineGetTrailingWhitespaceWidth(line))
            let visibleWidth = max(0, rawWidth - trailing)
            maxLineWidth = max(maxLineWidth, visibleWidth)
            let originX = origins[i].x
            if originX > 0.5 { allLeft = false }
            let baselineY = (pathHeight - origins[i].y) + baselineShift + CGFloat(i) * lineSpacing
            let range = CTLineGetStringRange(line)
            let info = LineInfo(
                line: line,
                baselineY: baselineY,
                originX: originX,
                visibleWidth: visibleWidth,
                ascent: ascent,
                descent: descent,
                utf16Range: range.location..<(range.location + range.length)
            )
            infos.append(info)
            maxBottom = max(maxBottom, info.bottom)
        }

        let contentWidth = min(ceil(maxLineWidth), safeWidth)
        // Right-aligned lines use the original column width for their origins.
        // Shrinking even a single line here moves it between drawing and tapping.
        let sizeWidth = allLeft ? contentWidth : safeWidth
        return ProseLayout(
            proposedWidth: safeWidth,
            contentWidth: contentWidth,
            size: CGSize(width: sizeWidth, height: ceil(maxBottom)),
            isAllLeftAligned: allLeft,
            firstBaseline: infos.first?.baselineY ?? targetFirstBaseline,
            lines: infos
        )
    }

    func matches(width: CGFloat) -> Bool {
        if isAllLeftAligned {
            return width >= contentWidth - 0.5 && (lines.count <= 1 || width <= proposedWidth + 0.5)
        }
        return abs(width - proposedWidth) < 0.5
    }

    /// Exact visual horizontal spans `[minX, maxX]` in view coordinates for `targetRange` on `lineInfo`.
    /// Inspects `CTRun` glyph geometry directly so LTR, RTL, mixed BiDi, ligatures,
    /// and combining marks map accurately without cursor-boundary ambiguity.
    static func segments(for targetRange: Range<Int>, in lineInfo: LineInfo) -> [(minX: CGFloat, maxX: CGFloat)] {
        let clampedLow = max(targetRange.lowerBound, lineInfo.utf16Range.lowerBound)
        let clampedHigh = min(targetRange.upperBound, lineInfo.utf16Range.upperBound)
        guard clampedLow < clampedHigh else { return [] }

        let runs = CTLineGetGlyphRuns(lineInfo.line) as! [CTRun]
        var result: [(minX: CGFloat, maxX: CGFloat)] = []
        for run in runs {
            let runRange = CTRunGetStringRange(run)
            let ovLow = max(clampedLow, runRange.location)
            let ovHigh = min(clampedHigh, runRange.location + runRange.length)
            guard ovLow < ovHigh else { continue }

            let glyphCount = CTRunGetGlyphCount(run)
            guard glyphCount > 0 else { continue }
            // CoreText can lend us the run's buffers for as long as the run
            // lives. Only copy the attributes it doesn't store contiguously.
            defer { withExtendedLifetime(run) {} }
            let range = CFRange(location: 0, length: glyphCount)
            let indices = CTRunGetStringIndicesPtr(run)
            let positions = CTRunGetPositionsPtr(run)
            let advances = CTRunGetAdvancesPtr(run)
            var indexCopy: [CFIndex] = [], positionCopy: [CGPoint] = [], advanceCopy: [CGSize] = []
            if indices == nil {
                indexCopy = Array(repeating: 0, count: glyphCount)
                CTRunGetStringIndices(run, range, &indexCopy)
            }
            if positions == nil {
                positionCopy = Array(repeating: .zero, count: glyphCount)
                CTRunGetPositions(run, range, &positionCopy)
            }
            if advances == nil {
                advanceCopy = Array(repeating: .zero, count: glyphCount)
                CTRunGetAdvances(run, range, &advanceCopy)
            }

            var minX = CGFloat.greatestFiniteMagnitude
            var maxX = -CGFloat.greatestFiniteMagnitude
            var fallbackMinX = CGFloat.greatestFiniteMagnitude
            var fallbackMaxX = -CGFloat.greatestFiniteMagnitude
            var foundAdvancing = false
            var foundAny = false

            for g in 0..<glyphCount {
                let sIdx = indices?[g] ?? indexCopy[g]
                guard sIdx >= ovLow && sIdx < ovHigh else { continue }
                let x0 = lineInfo.originX + (positions?[g] ?? positionCopy[g]).x
                let advance = (advances?[g] ?? advanceCopy[g]).width
                let x1 = x0 + advance
                let lo = min(x0, x1)
                let hi = max(x0, x1)
                fallbackMinX = min(fallbackMinX, lo)
                fallbackMaxX = max(fallbackMaxX, hi)
                foundAny = true
                if abs(advance) > 0.001 {
                    minX = min(minX, lo)
                    maxX = max(maxX, hi)
                    foundAdvancing = true
                }
            }

            if foundAdvancing && maxX > minX {
                result.append((minX, maxX))
            } else if foundAny && fallbackMaxX > fallbackMinX {
                result.append((fallbackMinX, fallbackMaxX))
            }
        }

        guard result.count > 1 else { return result }
        result.sort { $0.minX < $1.minX }
        var merged: [(minX: CGFloat, maxX: CGFloat)] = [result[0]]
        for seg in result.dropFirst() {
            if seg.minX <= merged[merged.count - 1].maxX + 0.5 {
                merged[merged.count - 1].maxX = max(merged[merged.count - 1].maxX, seg.maxX)
            } else {
                merged.append(seg)
            }
        }
        return merged
    }

    func underlineRects(for wordUTF16Range: Range<Int>, leadUTF16: Int, font: CTFont) -> [CGRect] {
        let absRange = (wordUTF16Range.lowerBound + leadUTF16)..<(wordUTF16Range.upperBound + leadUTF16)
        let thickness = max(1.0, CTFontGetUnderlineThickness(font))
        let offset = -CTFontGetUnderlinePosition(font)
        var rects: [CGRect] = []
        for info in lines {
            let segs = Self.segments(for: absRange, in: info)
            for seg in segs {
                rects.append(CGRect(x: seg.minX, y: info.baselineY + offset, width: seg.maxX - seg.minX, height: thickness))
            }
        }
        return rects
    }

    func hitWord(at point: CGPoint, wordUTF16Ranges: [Range<Int>], leadUTF16: Int) -> Int? {
        guard !lines.isEmpty, !wordUTF16Ranges.isEmpty, point.y >= -4, point.y <= size.height + 4 else { return nil }
        var lineIndex: Int?
        for i in lines.indices {
            let upper: CGFloat = (i == 0) ? -4 : (lines[i - 1].bottom + lines[i].top) * 0.5
            let lower: CGFloat = (i == lines.count - 1) ? (size.height + 4) : (lines[i].bottom + lines[i + 1].top) * 0.5
            if point.y >= upper && point.y <= lower {
                lineIndex = i
                break
            }
        }
        guard let li = lineIndex else { return nil }
        let info = lines[li]

        let caret = CTLineGetStringIndexForPosition(info.line, CGPoint(x: point.x - info.originX, y: 0))
        guard caret != kCFNotFound else { return nil }
        let localCaret = caret - leadUTF16
        guard localCaret >= 0 else { return nil }

        // Binary search for the unique word whose closed range contains the caret.
        var lo = 0
        var hi = wordUTF16Ranges.count - 1
        var candidate: Int?
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let range = wordUTF16Ranges[mid]
            if localCaret < range.lowerBound {
                hi = mid - 1
            } else if localCaret > range.upperBound {
                lo = mid + 1
            } else {
                candidate = mid
                break
            }
        }
        guard let wordIndex = candidate else { return nil }
        let range = wordUTF16Ranges[wordIndex]
        let absRange = (range.lowerBound + leadUTF16)..<(range.upperBound + leadUTF16)
        let segs = Self.segments(for: absRange, in: info)
        let slop: CGFloat = 3.0
        for seg in segs {
            if point.x >= seg.minX - slop && point.x <= seg.maxX + slop {
                return wordIndex
            }
        }
        return nil
    }
}
