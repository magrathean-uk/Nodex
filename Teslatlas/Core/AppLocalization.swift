//
//  AppLocalization.swift
//  Teslatlas
//
//  Centralized locale selection for string localizations.

import Foundation
import SwiftUI

enum AppLocalization {
    nonisolated static var locale: Locale {
        localeWithArabicNumerals(Locale.autoupdatingCurrent)
    }

    nonisolated static var isRightToLeft: Bool {
        let identifier = locale.language.languageCode?.identifier ?? locale.identifier
        return Locale.Language(identifier: identifier).characterDirection == .rightToLeft
    }

    nonisolated static var layoutDirection: LayoutDirection {
        isRightToLeft ? .rightToLeft : .leftToRight
    }

    nonisolated static var directionalArrow: String {
        isRightToLeft ? "←" : "→"
    }

    private static func localeWithArabicNumerals(_ locale: Locale) -> Locale {
        guard locale.language.languageCode?.identifier == "ar" else {
            return locale
        }

        let identifier = locale.identifier
        if identifier.contains("@numbers=") {
            return locale
        }

        let arabicIdentifier = identifier.contains("@")
            ? identifier + ";numbers=arab"
            : identifier + "@numbers=arab"
        return Locale(identifier: arabicIdentifier)
    }
}
