//
//  LocalizedByteCountFormatter.swift
//  AppPorts
//
//  Created by Codex on 2026/3/12.
//

import Foundation

enum LocalizedByteCountFormatter {
    private struct CacheKey: Hashable {
        let localeIdentifier: String
        let unitsRawValue: UInt
        let bytes: Int64
    }

    private static let lock = NSLock()
    private static var cache: [CacheKey: String] = [:]

    static func string(
        fromByteCount bytes: Int64,
        allowedUnits: ByteCountFormatStyle.Units = .all
    ) -> String {
        let locale = LanguageManager.formattingLocale(for: LanguageManager.currentLanguageSnapshot)
        let key = CacheKey(
            localeIdentifier: locale.identifier,
            unitsRawValue: allowedUnits.rawValue,
            bytes: bytes
        )

        lock.lock()
        if let cached = cache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let style = ByteCountFormatStyle(
            style: .file,
            allowedUnits: allowedUnits,
            spellsOutZero: false,
            includesActualByteCount: false
        )
        let formatted = bytes.formatted(style.locale(locale))

        lock.lock()
        if cache.count >= 2048 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = formatted
        lock.unlock()
        return formatted
    }
}
