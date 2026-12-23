import EddyKit
import XCTest

final class ReaderPreferencesTests: XCTestCase {
    private let margins = ReaderPageMargin.allCases

    func testMarginPresets() throws {
        XCTAssertEqual(ReaderPageMargin.storageKey, "reader.pageMargin")
        XCTAssertEqual(ReaderPageMargin.defaultPreset, .standard)
        XCTAssertEqual(margins.map(\.id), ["compact", "standard", "wide", "extraWide"])
        XCTAssertEqual(margins.map(\.label), ["Compact", "Standard", "Wide", "Extra Wide"])
        XCTAssertEqual(margins.map(\.compactSideInset), [12, 20, 32, 44])
        XCTAssertEqual(margins.map(\.wideMinSideInset), [20, 28, 40, 56])
        XCTAssertEqual(margins.map(\.maxMeasure), [900, 760, 660, 560])
        let encoded = try JSONEncoder().encode(margins)
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: encoded), margins.map(\.id))
    }

    func testCompactLayouts() {
        check(375, compact: true, insets: [12, 20, 32, 44], widths: [351, 335, 311, 287])
        check(390, compact: true, insets: [12, 20, 32, 44], widths: [366, 350, 326, 302])
    }

    func testWideLayoutsCenterCappedColumns() {
        check(768, compact: false, insets: [20, 28, 54, 104], widths: [728, 712, 660, 560])
        check(1000, compact: false, insets: [50, 120, 170, 220], widths: [900, 760, 660, 560])
        check(1440, compact: false, insets: [270, 340, 390, 440], widths: [900, 760, 660, 560])
    }

    func testSmallContainersRetainReadableWidth() {
        check(240, compact: true, insets: [12, 20, 20, 20], widths: [216, 200, 200, 200])
        check(240, compact: false, insets: [20, 20, 20, 20], widths: [200, 200, 200, 200])
        for compact in [true, false] {
            check(160, compact: compact, insets: [8, 8, 8, 8], widths: [144, 144, 144, 144])
            for margin in margins {
                for width: CGFloat in [-20, 0, 10] {
                    XCTAssertEqual(margin.readableWidth(containerWidth: width, compactLayout: compact), 0)
                }
            }
        }
    }

    private func check(_ width: CGFloat, compact: Bool, insets: [CGFloat], widths: [CGFloat], line: UInt = #line) {
        XCTAssertEqual(margins.map { $0.horizontalInset(containerWidth: width, compactLayout: compact) }, insets, line: line)
        XCTAssertEqual(margins.map { $0.readableWidth(containerWidth: width, compactLayout: compact) }, widths, line: line)
    }

    func testLegacyColumnWidthThresholds() {
        let widths = [900.0, 830, 829.9, 710, 709.9, 610, 609.9, 500]
        XCTAssertEqual(widths.map(ReaderPageMargin.fromLegacyMacColumnWidth),
                       [.compact, .compact, .standard, .standard, .wide, .wide, .extraWide, .extraWide])
    }

    func testLanguageChoicesTrimWhitespaceAndRespectCustomValues() {
        XCTAssertEqual(AiLanguagePreset.common,
                       ["简体中文", "繁體中文", "English", "日本語", "한국어", "Français", "Deutsch", "Español"])
        XCTAssertEqual(AiLanguagePreset.otherValue, "__other__")
        for language in AiLanguagePreset.common {
            XCTAssertTrue(AiLanguagePreset.isPreset("  \(language)\n"))
            XCTAssertEqual(AiLanguagePreset.pickerValue(for: "\t\(language) "), language)
        }
        for language in ["", "   ", "english", "Italiano", "__other__"] {
            XCTAssertFalse(AiLanguagePreset.isPreset(language))
            XCTAssertEqual(AiLanguagePreset.pickerValue(for: language), AiLanguagePreset.otherValue)
        }
    }
}
