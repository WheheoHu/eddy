import CoreGraphics
import Foundation

/// In order of increasing margins, from the widest to the narrowest text column.
public enum ReaderPageMargin: String, CaseIterable, Identifiable, Codable, Sendable {
    case compact, standard, wide, extraWide

    public static let storageKey = "reader.pageMargin"
    public static let defaultPreset: ReaderPageMargin = .standard
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .compact: "Compact"
        case .standard: "Standard"
        case .wide: "Wide"
        case .extraWide: "Extra Wide"
        }
    }

    public var compactSideInset: CGFloat {
        switch self {
        case .compact: 12
        case .standard: 20
        case .wide: 32
        case .extraWide: 44
        }
    }

    public var wideMinSideInset: CGFloat {
        switch self {
        case .compact: 20
        case .standard: 28
        case .wide: 40
        case .extraWide: 56
        }
    }

    public var maxMeasure: CGFloat {
        switch self {
        case .compact: 900
        case .standard: 760
        case .wide: 660
        case .extraWide: 560
        }
    }

    public func horizontalInset(containerWidth: CGFloat, compactLayout: Bool) -> CGFloat {
        guard containerWidth > 0 else { return 0 }
        let inset = compactLayout ? compactSideInset : max(wideMinSideInset, (containerWidth - maxMeasure) / 2)
        return min(inset, max(8, (containerWidth - 200) / 2))
    }

    public func readableWidth(containerWidth: CGFloat, compactLayout: Bool) -> CGFloat {
        max(0, containerWidth - 2 * horizontalInset(containerWidth: containerWidth, compactLayout: compactLayout))
    }

    public static func fromLegacyMacColumnWidth(_ width: Double) -> ReaderPageMargin {
        switch width {
        case 830...: .compact
        case 710...: .standard
        case 610...: .wide
        default: .extraWide
        }
    }
}

public enum AiLanguagePreset {
    public static let otherValue = "__other__"
    public static let common = ["简体中文", "繁體中文", "English", "日本語", "한국어", "Français", "Deutsch", "Español"]

    public static func isPreset(_ language: String) -> Bool {
        pickerValue(for: language) != otherValue
    }

    /// Only for picker selection. Keep the original language for the custom text field.
    public static func pickerValue(for language: String) -> String {
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines)
        return common.contains(trimmed) ? trimmed : otherValue
    }
}
