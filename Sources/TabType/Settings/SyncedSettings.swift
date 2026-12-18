import Foundation

/// The preferences that follow the author between Macs (machine-specific ones —
/// menu bar icon, accessory button, logging, enabled state — stay local).
struct SyncedSettings: Codable, Equatable {
    var ghostOpacity: Double
    var acceptWordKey, acceptAllKey, dismissKey, toggleKey, forceActivateKey, appPauseKey,
        wordAlternativesKey: KeyBinding
    var emojiEnabled, macrosEnabled, autocorrectEnabled, skipOnTypo, emoticonsEnabled: Bool
    var autocorrectMode: String? // Read 2.7.0 snapshots. New snapshots omit this key.
    var emojiSkinTone, emojiGender: String
    var emojiIncludeNeutral: Bool
    var includeTrailingSpace, includeTrailingPunctuation: Bool
    var escapeBehavior, autocorrectLanguage: String
    var batteryOnDemandOnly, batteryShorterCompletions, batterySmallerModel: Bool
    var useScreenContext, useClipboardContext, useScreenshotAppearance: Bool
    var completionLength, authorName, writingStyle, customInstructions: String
    var alternativesAfterDelay, synonymsAfterDelay: Bool
    var labsDelay: Double
    var personalizationStrength: String
    var recordWithoutAccepts, collectTypingHistory: Bool
    var disabledDomains: Set<String>
    var appOverrides: [String: AppOverride]

    /// Normalize both the last published baseline and incoming 2.7.0 preferences.
    /// A format change alone must not give this Mac a newer settings timestamp.
    @MainActor var migrated: Self {
        guard let mode = autocorrectMode else { return self }
        var result = self
        result.autocorrectMode = nil
        (result.autocorrectEnabled, result.appOverrides) = AppSettings.migrateAutocorrectMode(mode, overrides: appOverrides)
        return result
    }
}

extension AppSettings {
    var syncSnapshot: SyncedSettings {
        SyncedSettings(
            ghostOpacity: ghostOpacity,
            acceptWordKey: acceptWordKey, acceptAllKey: acceptAllKey, dismissKey: dismissKey, toggleKey: toggleKey,
            forceActivateKey: forceActivateKey, appPauseKey: appPauseKey, wordAlternativesKey: wordAlternativesKey,
            emojiEnabled: emojiEnabled, macrosEnabled: macrosEnabled, autocorrectEnabled: autocorrectEnabled,
            skipOnTypo: skipOnTypo, emoticonsEnabled: emoticonsEnabled,
            emojiSkinTone: emojiSkinTone, emojiGender: emojiGender, emojiIncludeNeutral: emojiIncludeNeutral,
            includeTrailingSpace: includeTrailingSpace, includeTrailingPunctuation: includeTrailingPunctuation,
            escapeBehavior: escapeBehavior, autocorrectLanguage: autocorrectLanguage,
            batteryOnDemandOnly: batteryOnDemandOnly, batteryShorterCompletions: batteryShorterCompletions,
            batterySmallerModel: batterySmallerModel,
            // Device consent never travels with ordinary writing preferences.
            useScreenContext: false, useClipboardContext: false,
            useScreenshotAppearance: false,
            completionLength: completionLength, authorName: authorName, writingStyle: writingStyle,
            customInstructions: customInstructions,
            alternativesAfterDelay: alternativesAfterDelay, synonymsAfterDelay: synonymsAfterDelay, labsDelay: labsDelay,
            personalizationStrength: personalizationStrength,
            recordWithoutAccepts: false, collectTypingHistory: false,
            disabledDomains: disabledDomains, appOverrides: appOverrides)
    }

    func apply(_ s: SyncedSettings) {
        ghostOpacity = s.ghostOpacity
        acceptWordKey = s.acceptWordKey; acceptAllKey = s.acceptAllKey; dismissKey = s.dismissKey
        toggleKey = s.toggleKey; forceActivateKey = s.forceActivateKey; appPauseKey = s.appPauseKey
        wordAlternativesKey = s.wordAlternativesKey
        emojiEnabled = s.emojiEnabled; macrosEnabled = s.macrosEnabled
        skipOnTypo = s.skipOnTypo; emoticonsEnabled = s.emoticonsEnabled
        emojiSkinTone = s.emojiSkinTone; emojiGender = s.emojiGender; emojiIncludeNeutral = s.emojiIncludeNeutral
        includeTrailingSpace = s.includeTrailingSpace; includeTrailingPunctuation = s.includeTrailingPunctuation
        escapeBehavior = s.escapeBehavior; autocorrectLanguage = s.autocorrectLanguage
        batteryOnDemandOnly = s.batteryOnDemandOnly; batteryShorterCompletions = s.batteryShorterCompletions
        batterySmallerModel = s.batterySmallerModel
        // Screen, clipboard, capture and learning consent remain local even
        // when an older peer includes those fields in its settings payload.
        completionLength = s.completionLength; authorName = s.authorName; writingStyle = s.writingStyle
        customInstructions = s.customInstructions
        alternativesAfterDelay = s.alternativesAfterDelay; synonymsAfterDelay = s.synonymsAfterDelay
        labsDelay = s.labsDelay
        personalizationStrength = s.personalizationStrength
        disabledDomains.formUnion(s.disabledDomains)
        var merged = s
        for key in Set(merged.appOverrides.keys).union(appOverrides.keys) {
            let local = appOverrides[key]
            if var incoming = merged.appOverrides[key] {
                incoming.readConversation = local?.readConversation
                incoming.learnFromWriting = local?.learnFromWriting
                if local?.enabled == false { incoming.enabled = false }
                merged.appOverrides[key] = incoming
            } else if let local {
                merged.appOverrides[key] = local
            }
        }
        // Normalize after merging so an old per-app On cannot be reintroduced as a local fallback.
        let migrated = merged.migrated
        autocorrectEnabled = migrated.autocorrectEnabled
        appOverrides = migrated.appOverrides
    }
}
