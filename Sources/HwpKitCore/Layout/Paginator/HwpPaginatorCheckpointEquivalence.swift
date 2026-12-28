import CoreGraphics
import CoreHwp
import Foundation

// 두 체크포인트에서 이어 조판하면 같은 쪽이 나오는지 판정한다.
//
// 틀리게 "같다"고 하면 옛 쪽이 화면에 남고, 틀리게 "다르다"고 하면 몇 쪽을 더 조판할
// 뿐이다. 그래서 싸고 확실하게 비교할 수 없는 값(표·글상자·각주 블록, 메모 풍선)이 있으면
// 다르다고 답한다. 그런 값이 걸친 쪽 경계는 드물어 다음 경계에서 다시 만난다.

extension HwpPaginatorCheckpoint {
    func isEquivalent(to other: HwpPaginatorCheckpoint) -> Bool {
        cursor == other.cursor
            && pageCount == other.pageCount
            && state.isEquivalent(to: other.state)
    }
}

extension HwpPaginatorState {
    func isEquivalent(to other: HwpPaginatorState) -> Bool {
        hasSamePlacement(as: other)
            && memoBalloons.isEmpty && other.memoBalloons.isEmpty
            && hasSameParagraphContext(as: other)
            && hasSameTableLimits(as: other)
            && Self.areEquivalent(blocks, other.blocks)
            && band.isEquivalent(to: other.band)
            && notes.isEquivalent(to: other.notes)
            && chrome.isEquivalent(to: other.chrome)
            && sectionDef == other.sectionDef
    }

    private func hasSamePlacement(as other: HwpPaginatorState) -> Bool {
        contentHeightUsed == other.contentHeightUsed
            && nextLogicalPageNumber == other.nextLogicalPageNumber
            && pendingPageNumber == other.pendingPageNumber
            && paragraphAnchorTop == other.paragraphAnchorTop
            && lastPlacedSpacingBottom == other.lastPlacedSpacingBottom
            && paragraphMargins == other.paragraphMargins
            && firstPlacedPage == other.firstPlacedPage
            && tablesPlacedBeforeText == other.tablesPlacedBeforeText
            && leavesEmptyPage == other.leavesEmptyPage
            && sideCaptions == other.sideCaptions
            && hasSameProgress(as: other)
    }

    private func hasSameProgress(as other: HwpPaginatorState) -> Bool {
        chromeRegisteredBeforeText == other.chromeRegisteredBeforeText
            && chromeScannedBefore == other.chromeScannedBefore
            && outlineReachedLimit == other.outlineReachedLimit
            && cachePlacer == other.cachePlacer
            && pageGeometry == other.pageGeometry
            && trailingSpacesBelowLineBox == other.trailingSpacesBelowLineBox
            && trackChangeParagraphIds == other.trackChangeParagraphIds
    }

    private func hasSameParagraphContext(as other: HwpPaginatorState) -> Bool {
        switch (paragraphContext, other.paragraphContext) {
        case (nil, nil):
            true
        case let (context?, otherContext?):
            context.blockFrame == otherContext.blockFrame && context.lines == otherContext.lines
        default:
            false
        }
    }

    private func hasSameTableLimits(as other: HwpPaginatorState) -> Bool {
        guard truncatedTableRowLimits.count == other.truncatedTableRowLimits.count else {
            return false
        }
        return truncatedTableRowLimits.allSatisfy { id, records in
            guard let others = other.truncatedTableRowLimits[id] else { return false }
            return records.elementsEqual(others) { record, otherRecord in
                record.rowLimit == otherRecord.rowLimit && record.table == otherRecord.table
            }
        }
    }

    private static func areEquivalent(_ blocks: [AnyHwpBlock], _ others: [AnyHwpBlock]) -> Bool {
        blocks.elementsEqual(others) { block, other in
            // 컨테이너 블록의 `==`는 안쪽 글자의 속성을 보지 않는다.
            switch block.payload {
            case .table, .textbox, .footnote, .chart:
                false
            case .shape, .image, nil:
                block == other
                    && areIdentical(block.attributedString, other.attributedString)
            }
        }
    }

    /// 글자와 속성이 모두 같은가. `NSAttributedString`의 비교는 속성 값까지 본다.
    static func areIdentical(_ text: NSAttributedString?, _ other: NSAttributedString?) -> Bool {
        switch (text, other) {
        case (nil, nil):
            true
        case let (text?, other?):
            text === other || text.isEqual(to: other)
        default:
            false
        }
    }
}

private extension HwpColumnBandController {
    func isEquivalent(to other: HwpColumnBandController) -> Bool {
        currentColumnDef == other.currentColumnDef
            && columnFrames == other.columnFrames
            && columnIndex == other.columnIndex
            && bandUsedBottom == other.bandUsedBottom
            && bandHasNonTextContent == other.bandHasNonTextContent
            && bandTrailingLineSpacing == other.bandTrailingLineSpacing
            && dividersEmitted == other.dividersEmitted
            && bandTextBlocks.elementsEqual(other.bandTextBlocks) { block, other in
                block.blockIndex == other.blockIndex
                    && block.lines == other.lines
                    && block.heightIsMeasured == other.heightIsMeasured
                    && block.startsParagraph == other.startsParagraph
                    && block.paraShape == other.paraShape
                    && HwpPaginatorState.areIdentical(
                        block.metricsReference, other.metricsReference
                    )
            }
    }
}

private extension HwpPageChromeBuilder.State {
    func isEquivalent(to other: HwpPageChromeBuilder.State) -> Bool {
        pageHideMask == other.pageHideMask
            && sectionHideMask == other.sectionHideMask
            && activePageNumberPosition == other.activePageNumberPosition
            && Self.areEquivalent(latest, other.latest)
            && Self.areEquivalent(activeHeaders, other.activeHeaders)
            && Self.areEquivalent(activeFooters, other.activeFooters)
    }

    private static func areEquivalent(
        _ bands: [CoreHwp.HwpHeaderFooterApplyScope: HwpPageChromeBuilder.Band],
        _ others: [CoreHwp.HwpHeaderFooterApplyScope: HwpPageChromeBuilder.Band]
    ) -> Bool {
        bands.count == others.count && bands.allSatisfy { scope, band in
            others[scope].map { areEquivalent(band, $0) } ?? false
        }
    }

    private static func areEquivalent(
        _ band: HwpPageChromeBuilder.Band, _ other: HwpPageChromeBuilder.Band
    ) -> Bool {
        // `HwpParagraph`의 `==`는 문단 번호표(paraId)를 보지 않는데 블록에는 새겨진다.
        other.numbers == band.numbers && other.list == band.list
            && paragraphIds(of: other.list) == paragraphIds(of: band.list)
    }

    private static func areEquivalent(
        _ latest: [HwpPageChromeBuilder.Slot: HwpPageChromeBuilder.Latest],
        _ others: [HwpPageChromeBuilder.Slot: HwpPageChromeBuilder.Latest]
    ) -> Bool {
        latest.count == others.count && latest.allSatisfy { slot, entry in
            guard let other = others[slot], entry.position == other.position,
                  entry.hasCaption == other.hasCaption
            else { return false }
            return switch (entry.decoration, other.decoration) {
            case let (.band(band), .band(otherBand)): areEquivalent(band, otherBand)
            case let (.pageNumberPosition(position), .pageNumberPosition(otherPosition)): position == otherPosition
            default: false
            }
        }
    }
}

private func paragraphIds(of list: CoreHwp.HwpListControl) -> [UInt32] {
    list.listArray.flatMap(\.paragraphArray).map(\.paraHeader.paraId)
}

private extension HwpFootnoteCoordinator.ResumableState {
    /// 대기 각주는 여러 쪽 뒤에 그려지므로 하나하나 견준다.
    func isEquivalent(to other: HwpFootnoteCoordinator.ResumableState) -> Bool {
        footnoteCounter == other.footnoteCounter
            && endnoteCounter == other.endnoteCounter
            && noteSequence == other.noteSequence
            && footnoteReservedHeight == other.footnoteReservedHeight
            && reservationStopsAtSplit == other.reservationStopsAtSplit
            && Self.areEquivalent(pendingFootnotes, other.pendingFootnotes)
            && Self.areEquivalent(pendingEndnotes, other.pendingEndnotes)
    }

    private static func areEquivalent(
        _ notes: HwpFootnoteLayout.PendingNotes, _ others: HwpFootnoteLayout.PendingNotes
    ) -> Bool {
        notes.stamp?.footnoteShape == others.stamp?.footnoteShape
            && (notes.stamp == nil) == (others.stamp == nil)
            && notes.elementsEqual(others) { $0.isEquivalent(to: $1) }
    }
}

private extension HwpFootnoteLayout.Input {
    /// `sourceLayout`은 나머지 값에서 다시 만들 수 있는 조판 결과라 폭과 글자만 본다.
    func isEquivalent(to other: HwpFootnoteLayout.Input) -> Bool {
        number == other.number
            && noteId == other.noteId
            && placedLineCount == other.placedLineCount
            && placedLength == other.placedLength
            && sizeResolver == other.sizeResolver
            && hasSameNumbering(as: other)
            && hasSameMeasurement(as: other)
            && paragraph.paraHeader.paraId == other.paragraph.paraHeader.paraId
            && paragraph == other.paragraph
    }

    private func hasSameMeasurement(as other: HwpFootnoteLayout.Input) -> Bool {
        (measuredShape == nil) == (other.measuredShape == nil)
            && measuredShape?.footnoteShape == other.measuredShape?.footnoteShape
            && noteFacts?.paragraphsAfter == other.noteFacts?.paragraphsAfter
            && noteFacts?.carriesObjects == other.noteFacts?.carriesObjects
            && sourceLayout?.width == other.sourceLayout?.width
            && HwpPaginatorState.areIdentical(
                sourceLayout?.attributed, other.sourceLayout?.attributed
            )
    }

    /// 각주 안의 표처럼 더 안쪽 문단의 번호는 그릴 때 번호 표에서 꺼내므로 표까지 같아야 한다.
    private func hasSameNumbering(as other: HwpFootnoteLayout.Input) -> Bool {
        switch (numbering, other.numbering) {
        case (nil, nil):
            true
        case let (scope?, otherScope?):
            scope.path == otherScope.path
                && scope.numbering.sharesStorage(with: otherScope.numbering)
        default:
            false
        }
    }
}
