import Foundation
import Combine

/// User-configurable settings, persisted in `UserDefaults`.
/// Observable so SwiftUI views and the engine react to changes live.
@MainActor
final class AppSettings: ObservableObject {
    enum InputMonitoringState: Equatable {
        case needsAccessibility, active, failed
    }

    /// Runtime state only; never persisted or restored from another session.
    @Published var inputMonitoringState: InputMonitoringState = .needsAccessibility

    /// Read by asynchronous work before publishing; unlike UI observers this
    /// token must reflect a revoked consent before the setter returns.
    private(set) var privacyRevision = UUID()

    enum ScreenCropMode: String, CaseIterable, Codable {
        case fullWindow = "Full Window"
        case columnar = "Columnar Sorting"
        case caretCropped = "Caret-Aware Cropping (Default)"
    }

    static let shared = AppSettings()

    private let defaults: UserDefaults

    // MARK: General
    @Published var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Keys.isEnabled)
            privacyRevision = UUID()
        }
    }
    /// Max words shown per suggestion (display cap — the main "length" knob).
    @Published var maxWords: Int { didSet { defaults.set(maxWords, forKey: Keys.maxWords) } }
    /// Ghost-text opacity, 0.15–1.0.
    @Published var ghostOpacity: Double { didSet { defaults.set(ghostOpacity, forKey: Keys.ghostOpacity) } }


    // MARK: Shortcuts
    @Published var acceptWordKey: KeyBinding { didSet { saveBinding(acceptWordKey, Keys.acceptWordKey) } }
    @Published var acceptAllKey: KeyBinding { didSet { saveBinding(acceptAllKey, Keys.acceptAllKey) } }
    @Published var dismissKey: KeyBinding { didSet { saveBinding(dismissKey, Keys.dismissKey) } }
    @Published var toggleKey: KeyBinding { didSet { saveBinding(toggleKey, Keys.toggleKey) } }
    @Published var forceActivateKey: KeyBinding { didSet { saveBinding(forceActivateKey, Keys.forceActivateKey) } }
    @Published var appPauseKey: KeyBinding { didSet { saveBinding(appPauseKey, Keys.appPauseKey) } }
    @Published var wordAlternativesKey: KeyBinding { didSet { saveBinding(wordAlternativesKey, Keys.wordAlternativesKey) } }
    @Published var proofreadKey: KeyBinding { didSet { saveBinding(proofreadKey, Keys.proofreadKey) } }
    @Published var writingGoals = WritingGoals() {
        didSet {
            AppPolicyStore.writingGoals = writingGoals
            defaults.set(try? JSONEncoder().encode(writingGoals), forKey: Keys.writingGoals)
            privacyRevision = UUID()
        }
    }
    @Published var englishConvention: EnglishConvention {
        didSet {
            defaults.set(englishConvention.rawValue, forKey: Keys.englishConvention)
            privacyRevision = UUID()
        }
    }
    @Published var proofreadAfterPause: Bool {
        didSet { defaults.set(proofreadAfterPause, forKey: Keys.proofreadAfterPause) }
    }

    // MARK: Text tools
    @Published var emojiEnabled: Bool { didSet { defaults.set(emojiEnabled, forKey: Keys.emojiEnabled) } }
    @Published var macrosEnabled: Bool { didSet { defaults.set(macrosEnabled, forKey: Keys.macrosEnabled) } }
    @Published var autocorrectEnabled: Bool {
        didSet { defaults.set(autocorrectEnabled, forKey: Keys.autocorrectEnabled) }
    }
    // Device only. No rule or rejection history enters SyncedSettings.
    @Published var writingRules: [WritingRule] = [] {
        didSet {
            defaults.set(try? JSONEncoder().encode(writingRules), forKey: Keys.writingRules)
            privacyRevision = UUID()
        }
    }
    @Published var learnRejections = false {
        didSet {
            defaults.set(learnRejections, forKey: Keys.learnRejections)
            if !learnRejections { rejections = [:] }
            privacyRevision = UUID()
        }
    }
    @Published private(set) var rejections: [String: Int] = [:] {
        didSet {
            defaults.set(rejections, forKey: Keys.rejections)
            privacyRevision = UUID()
        }
    }
    var learnedWords: Set<String> { Set(rejections.filter { $0.value >= 2 }.keys) }
    var protectedWords: Set<String> {
        spellingExceptions.union(learnedWords)
    }

    func rejected(_ word: String) {
        guard learnRejections, SpellingPolicy.eligible(word),
              rejections.count < 100 || rejections[word] != nil else { return }
        rejections[word] = min(2, (rejections[word] ?? 0) + 1)
    }

    func forget(_ word: String) { rejections.removeValue(forKey: word) }

    // Device only, like the rejections above. Off until the writer opts in.
    @Published var learnCorrections = false {
        didSet {
            defaults.set(learnCorrections, forKey: Keys.learnCorrections)
            if !learnCorrections { corrections = [:] }
            privacyRevision = UUID()
        }
    }
    @Published private(set) var corrections: [String: LearnedCorrection] = [:] {
        didSet { defaults.set(try? JSONEncoder().encode(corrections), forKey: Keys.corrections) }
    }
    var preferredCorrections: [String: String] {
        corrections.filter { $0.value.preferred }.mapValues(\.replacement)
    }

    func approved(_ correction: LearnedCorrection) {
        let word = correction.original
        guard learnCorrections, !spellingExceptions.contains(word),
              corrections.count < LearnedCorrection.limit || corrections[word] != nil else { return }
        // The latest choice wins, so a new replacement starts over.
        let earlier = corrections[word].flatMap { $0.replacement == correction.replacement ? $0 : nil }
        corrections[word] = earlier?.approvedAgain() ?? correction
        if rejections[word] != nil { forget(word) }
    }

    /// An undo, an ignore or Forget. Work already in flight must not use it.
    func reversed(_ word: String) {
        guard corrections.removeValue(forKey: word.lowercased()) != nil else { return }
        privacyRevision = UUID()
    }

    func clearLearned() {
        rejections = [:]
        corrections = [:]
    }

    @Published var spellingExceptions: Set<String> {
        didSet { defaults.set(spellingExceptions.sorted(), forKey: Keys.spellingExceptions) }
    }
    @Published var skipOnTypo: Bool { didSet { defaults.set(skipOnTypo, forKey: Keys.skipOnTypo) } }
    @Published var emoticonsEnabled: Bool { didSet { defaults.set(emoticonsEnabled, forKey: Keys.emoticonsEnabled) } }
    @Published var emojiSkinTone: String { didSet { defaults.set(emojiSkinTone, forKey: Keys.emojiSkinTone) } }
    /// Preferred variant of gendered emoji: "any" | "neutral" | "woman" | "man".
    @Published var emojiGender: String { didSet { defaults.set(emojiGender, forKey: Keys.emojiGender) } }
    /// Keep the gender-neutral variant in the list next to the preferred one.
    @Published var emojiIncludeNeutral: Bool { didSet { defaults.set(emojiIncludeNeutral, forKey: Keys.emojiIncludeNeutral) } }

    // MARK: Shortcuts behavior
    @Published var includeTrailingSpace: Bool { didSet { defaults.set(includeTrailingSpace, forKey: Keys.includeTrailingSpace) } }
    @Published var includeTrailingPunctuation: Bool { didSet { defaults.set(includeTrailingPunctuation, forKey: Keys.includeTrailingPunctuation) } }
    /// "dismiss" | "pause"
    @Published var escapeBehavior: String { didSet { defaults.set(escapeBehavior, forKey: Keys.escapeBehavior) } }

    // MARK: TabType Labs (experimental)
    @Published var autocorrectLanguage: String { didSet { defaults.set(autocorrectLanguage, forKey: Keys.autocorrectLanguage) } }

    // MARK: On battery power (Cotypist's battery options)
    @Published var batteryOnDemandOnly: Bool { didSet { defaults.set(batteryOnDemandOnly, forKey: Keys.batteryOnDemandOnly) } }
    @Published var batteryShorterCompletions: Bool { didSet { defaults.set(batteryShorterCompletions, forKey: Keys.batteryShorterCompletions) } }
    @Published var batterySmallerModel: Bool { didSet { defaults.set(batterySmallerModel, forKey: Keys.batterySmallerModel) } }

    /// One length step shorter (capped at medium) — "slightly shorter" on battery.
    static func shorterWords(for length: String) -> Int {
        switch length {
        case "verylong", "long": return words(for: "medium")
        default: return words(for: "short")
        }
    }

    // MARK: Advanced
    /// Characters of the field before the caret that are read (the prompt
    /// assembler budgets them further).
    static let inputContextChars = 2000
    /// Read the surrounding on-screen conversation (chat transcripts) as context.
    @Published var useScreenContext: Bool {
        didSet {
            if !AppSafetyPolicy.screenContextEnabled && useScreenContext {
                useScreenContext = false
                return
            }
            defaults.set(useScreenContext, forKey: Keys.useScreenContext)
            privacyRevision = UUID()
        }
    }
    /// Use the clipboard contents as additional context (opt-in; may be sensitive).
    @Published var useClipboardContext: Bool {
        didSet {
            if !AppSafetyPolicy.clipboardContextEnabled && useClipboardContext {
                useClipboardContext = false
                return
            }
            defaults.set(useClipboardContext, forKey: Keys.useClipboardContext)
            privacyRevision = UUID()
        }
    }
    /// Sample the caret area to match ghost-text colour to the field (screenshot-assisted).
    @Published var useScreenshotAppearance: Bool {
        didSet {
            if !AppSafetyPolicy.screenshotAppearanceEnabled && useScreenshotAppearance {
                useScreenshotAppearance = false
                return
            }
            defaults.set(useScreenshotAppearance, forKey: Keys.useScreenshotAppearance)
            privacyRevision = UUID()
        }
    }
    /// One-time hint flags.
    var didShowGoogleDocsHint: Bool {
        get { defaults.bool(forKey: Keys.didShowGoogleDocsHint) }
        set { defaults.set(newValue, forKey: Keys.didShowGoogleDocsHint) }
    }

    // MARK: General polish
    @Published var showMenuBarIcon: Bool { didSet { defaults.set(showMenuBarIcon, forKey: Keys.showMenuBarIcon) } }
    @Published var showAccessoryButton: Bool { didSet { defaults.set(showAccessoryButton, forKey: Keys.showAccessoryButton) } }
    @Published var disableMacOSPredictiveText: Bool { didSet { defaults.set(disableMacOSPredictiveText, forKey: Keys.disableMacOSPredictiveText) } }
    /// "short" | "medium" | "long" → maps to maxWords.
    @Published var completionLength: String {
        didSet {
            defaults.set(completionLength, forKey: Keys.completionLength)
            maxWords = AppSettings.words(for: completionLength)
        }
    }
    static func words(for length: String) -> Int {
        // Cotypist's steps; medium is the recommended default.
        switch length {
        case "short": return 2
        case "long": return 7
        case "verylong": return 10
        default: return 4
        }
    }

    // MARK: Personalization
    @Published var authorName: String { didSet { defaults.set(authorName, forKey: Keys.authorName) } }
    @Published var writingStyle: String { didSet { defaults.set(writingStyle, forKey: Keys.writingStyle) } }
    @Published var customInstructions: String { didSet { defaults.set(customInstructions, forKey: Keys.customInstructions) } }

    /// Local, encrypted typing-history collection for personalization (off by
    /// default — matches Cotypist's own default). Nothing collected here ever
    /// leaves the Mac; see `TypingHistoryStore`.
    /// Labs (Cotypist's): the alternatives picker / synonyms for a selected word
    /// appear by themselves after `labsDelay` seconds, not only on the shortcut.
    @Published var alternativesAfterDelay: Bool {
        didSet { defaults.set(alternativesAfterDelay, forKey: Keys.alternativesAfterDelay) }
    }
    @Published var synonymsAfterDelay: Bool {
        didSet { defaults.set(synonymsAfterDelay, forKey: Keys.synonymsAfterDelay) }
    }
    @Published var labsDelay: Double { didSet { defaults.set(labsDelay, forKey: Keys.labsDelay) } }
    /// How strongly the author's own phrasing steers suggestions:
    /// "gentle" | "balanced" | "strong" (Cotypist's personalization strength).
    @Published var personalizationStrength: String {
        didSet { defaults.set(personalizationStrength, forKey: Keys.personalizationStrength) }
    }
    /// Also learn from text written without accepting any suggestion.
    @Published var recordWithoutAccepts: Bool {
        didSet {
            if !AppSafetyPolicy.writingEnabled && recordWithoutAccepts {
                recordWithoutAccepts = false
                return
            }
            defaults.set(recordWithoutAccepts, forKey: Keys.recordWithoutAccepts)
            privacyRevision = UUID()
        }
    }
    /// Log-space bonus for the author's own continuation, and the factor on the
    /// show bar for a phrase they've used repeatedly.
    var personalization: (bonus: Double, repeatedPhraseBar: Double) {
        switch personalizationStrength {
        case "gentle": return (log(1.5), 0.75)
        case "strong": return (log(6), 0.35)
        default: return (log(3), 0.5)
        }
    }
    @Published var collectTypingHistory: Bool {
        didSet {
            if !AppSafetyPolicy.writingEnabled && collectTypingHistory {
                collectTypingHistory = false
                return
            }
            defaults.set(collectTypingHistory, forKey: Keys.collectTypingHistory)
            privacyRevision = UUID()
        }
    }

    /// Browser domains where suggestions are disabled (bare hosts, e.g. "mail.google.com").
    @Published var disabledDomains: Set<String> {
        didSet {
            defaults.set(Array(disabledDomains), forKey: Keys.disabledDomains)
            privacyRevision = UUID()
        }
    }

    /// Per-app behavior overrides, keyed by bundle id.
    @Published var appOverrides: [String: AppOverride] {
        didSet {
            AppPolicyStore.userOverrides = appOverrides
            if let data = try? JSONEncoder().encode(appOverrides) {
                defaults.set(data, forKey: Keys.appOverrides)
            }
            privacyRevision = UUID()
        }
    }

    private var loggingTimer: Task<Void, Never>?
    /// A short diagnostic window, never restored on launch.
    @Published var verboseLog: Bool {
        didSet {
            loggingTimer?.cancel()
            if verboseLog {
                loggingTimer = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(900))
                    if !Task.isCancelled { self?.verboseLog = false }
                }
            }
            Log.shared.verbose = verboseLog
        }
    }

    // MARK: Apps (per-app enable/disable by bundle identifier)

    init(defaults: UserDefaults = AppPreferences.current) {
        self.defaults = defaults
        isEnabled = defaults.object(forKey: Keys.isEnabled) as? Bool ?? true
        // The length setting is the source of truth (older builds stored 8 here).
        maxWords = AppSettings.words(for: defaults.string(forKey: Keys.completionLength) ?? "medium")
        ghostOpacity = defaults.object(forKey: Keys.ghostOpacity) as? Double ?? 0.45
        batteryOnDemandOnly = defaults.object(forKey: Keys.batteryOnDemandOnly) as? Bool ?? false
        batteryShorterCompletions = defaults.object(forKey: Keys.batteryShorterCompletions) as? Bool ?? false
        batterySmallerModel = defaults.object(forKey: Keys.batterySmallerModel) as? Bool ?? false
        // Default OFF: OCR of the focused window repeatedly bled unrelated on-screen
        // text (plans, docs, code) into suggestions. Opt-in for those who want it.
        useScreenContext = AppSafetyPolicy.screenContextEnabled && (defaults.object(forKey: Keys.useScreenContext) as? Bool ?? false)
        useClipboardContext = AppSafetyPolicy.clipboardContextEnabled && (defaults.object(forKey: Keys.useClipboardContext) as? Bool ?? false)
        useScreenshotAppearance = AppSafetyPolicy.screenshotAppearanceEnabled && (defaults.object(forKey: Keys.useScreenshotAppearance) as? Bool ?? false)
        showMenuBarIcon = defaults.object(forKey: Keys.showMenuBarIcon) as? Bool ?? true
        showAccessoryButton = defaults.object(forKey: Keys.showAccessoryButton) as? Bool ?? false
        disableMacOSPredictiveText = defaults.object(forKey: Keys.disableMacOSPredictiveText) as? Bool ?? false
        completionLength = defaults.string(forKey: Keys.completionLength) ?? "medium"
        // Prefill from the Mac's account name on first run — writing style/custom
        // instructions have no sensible universal default, so those stay blank.
        authorName = defaults.string(forKey: Keys.authorName) ?? NSFullUserName()
        writingStyle = defaults.string(forKey: Keys.writingStyle) ?? ""
        customInstructions = defaults.string(forKey: Keys.customInstructions) ?? ""
        collectTypingHistory = AppSafetyPolicy.writingEnabled && (defaults.object(forKey: Keys.collectTypingHistory) as? Bool ?? false)
        personalizationStrength = defaults.string(forKey: Keys.personalizationStrength) ?? "balanced"
        alternativesAfterDelay = defaults.object(forKey: Keys.alternativesAfterDelay) as? Bool ?? false
        synonymsAfterDelay = defaults.object(forKey: Keys.synonymsAfterDelay) as? Bool ?? false
        labsDelay = defaults.object(forKey: Keys.labsDelay) as? Double ?? 1.5
        recordWithoutAccepts = AppSafetyPolicy.writingEnabled && (defaults.object(forKey: Keys.recordWithoutAccepts) as? Bool ?? false)
        disabledDomains = Set(defaults.stringArray(forKey: Keys.disabledDomains) ?? [])
        if let data = defaults.data(forKey: Keys.appOverrides),
           let decoded = try? JSONDecoder().decode([String: AppOverride].self, from: data) {
            appOverrides = decoded
        } else {
            appOverrides = [:]
        }
        verboseLog = false
        emojiEnabled = defaults.object(forKey: Keys.emojiEnabled) as? Bool ?? true
        macrosEnabled = defaults.object(forKey: Keys.macrosEnabled) as? Bool ?? true
        autocorrectEnabled = defaults.object(forKey: Keys.autocorrectEnabled) as? Bool ?? true
        learnRejections = defaults.bool(forKey: Keys.learnRejections)
        if defaults.bool(forKey: Keys.learnRejections) { rejections = defaults.dictionary(forKey: Keys.rejections) as? [String: Int] ?? [:] }
        learnCorrections = defaults.bool(forKey: Keys.learnCorrections)
        if defaults.bool(forKey: Keys.learnCorrections), let data = defaults.data(forKey: Keys.corrections),
           let saved = try? JSONDecoder().decode([String: LearnedCorrection].self, from: data) {
            corrections = saved.filter { $0.key == $0.value.original && $0.value.valid }
        }
        if let data = defaults.data(forKey: Keys.writingRules),
           let rules = try? JSONDecoder().decode([WritingRule].self, from: data) {
            writingRules = Array(rules.filter { $0.valid }.prefix(100))
        }
        spellingExceptions = Set(defaults.stringArray(forKey: Keys.spellingExceptions) ?? [])
        skipOnTypo = defaults.object(forKey: Keys.skipOnTypo) as? Bool ?? true
        emoticonsEnabled = defaults.object(forKey: Keys.emoticonsEnabled) as? Bool ?? true
        emojiSkinTone = defaults.string(forKey: Keys.emojiSkinTone) ?? "none"
        emojiGender = defaults.string(forKey: Keys.emojiGender) ?? "any"
        emojiIncludeNeutral = defaults.object(forKey: Keys.emojiIncludeNeutral) as? Bool ?? true
        includeTrailingSpace = defaults.object(forKey: Keys.includeTrailingSpace) as? Bool ?? false
        includeTrailingPunctuation = defaults.object(forKey: Keys.includeTrailingPunctuation) as? Bool ?? false
        escapeBehavior = defaults.string(forKey: Keys.escapeBehavior) ?? "dismiss"
        // Default autocorrect language to the system language if we ship it, else English.
        let sysLang = Locale.current.language.languageCode?.identifier ?? "en"
        autocorrectLanguage = defaults.string(forKey: Keys.autocorrectLanguage)
            ?? (SpellChecker.supported.contains(sysLang) ? sysLang : "en")
        acceptWordKey = AppSettings.loadBinding(Keys.acceptWordKey, default: .tab, defaults: defaults)
        acceptAllKey = AppSettings.loadBinding(Keys.acceptAllKey, default: .shiftTab, defaults: defaults)
        dismissKey = AppSettings.loadBinding(Keys.dismissKey, default: .escape, defaults: defaults)
        toggleKey = AppSettings.loadBinding(Keys.toggleKey, default: .unset, defaults: defaults)
        forceActivateKey = AppSettings.loadBinding(Keys.forceActivateKey, default: .controlBacktick, defaults: defaults)
        appPauseKey = AppSettings.loadBinding(Keys.appPauseKey, default: .controlOptionCommandP, defaults: defaults)
        wordAlternativesKey = AppSettings.loadBinding(Keys.wordAlternativesKey, default: .controlOptionSpace, defaults: defaults)
        proofreadKey = AppSettings.loadBinding(Keys.proofreadKey, default: KeyBinding(keyCode: 35, flags: [.maskControl, .maskAlternate]), defaults: defaults)
        if let data = defaults.data(forKey: Keys.writingGoals),
           let decoded = try? JSONDecoder().decode(WritingGoals.self, from: data) {
            writingGoals = decoded
        }
        englishConvention = defaults.string(forKey: Keys.englishConvention).flatMap(EnglishConvention.init) ?? .document
        proofreadAfterPause = defaults.object(forKey: Keys.proofreadAfterPause) as? Bool ?? true

        Log.shared.verbose = verboseLog
        AppPolicyStore.userOverrides = appOverrides
        AppPolicyStore.writingGoals = writingGoals
        if let mode = defaults.string(forKey: Keys.autocorrectMode) {
            let migrated = Self.migrateAutocorrectMode(mode, overrides: appOverrides)
            autocorrectEnabled = migrated.enabled
            if migrated.overrides != appOverrides { appOverrides = migrated.overrides }
            defaults.removeObject(forKey: Keys.autocorrectMode)
        }
    }

    /// In 2.7.0, per-app On under Suggest only still required explicit acceptance.
    /// Let those apps follow the new Off setting instead of enabling automatic edits.
    static func migrateAutocorrectMode(_ mode: String, overrides: [String: AppOverride])
        -> (enabled: Bool, overrides: [String: AppOverride]) {
        guard mode == "suggest" else { return (mode == "automatic", overrides) }
        var migrated = overrides
        for (key, value) in overrides where value.autocorrectEnabled == true {
            migrated[key]?.autocorrectEnabled = nil
            if migrated[key]?.isDefault == true { migrated.removeValue(forKey: key) }
        }
        return (false, migrated)
    }

    private func saveBinding(_ b: KeyBinding, _ key: String) {
        if let data = try? JSONEncoder().encode(b) { defaults.set(data, forKey: key) }
    }
    private static func loadBinding(_ key: String, default def: KeyBinding, defaults: UserDefaults) -> KeyBinding {
        guard let data = defaults.data(forKey: key),
              let b = try? JSONDecoder().decode(KeyBinding.self, from: data) else { return def }
        return b
    }

    /// Global enable only — per-app enablement lives in `appOverrides`/`AppPolicy`.
    func isEnabled(forBundleId bundleId: String?) -> Bool {
        isEnabled
    }

    private enum Keys {
        static let isEnabled = "isEnabled"
        static let maxWords = "maxWords"
        static let ghostOpacity = "ghostOpacity"
        static let batteryOnDemandOnly = "batteryOnDemandOnly"
        static let batteryShorterCompletions = "batteryShorterCompletions"
        static let batterySmallerModel = "batterySmallerModel"
        static let useScreenContext = "useScreenContext"
        static let useClipboardContext = "useClipboardContext"
        static let useScreenshotAppearance = "useScreenshotAppearance"
        static let didShowGoogleDocsHint = "didShowGoogleDocsHint"
        static let showMenuBarIcon = "showMenuBarIcon"
        static let showAccessoryButton = "showAccessoryButton"
        static let completionLength = "completionLength"
        static let disableMacOSPredictiveText = "disableMacOSPredictiveText"
        static let authorName = "authorName"
        static let writingStyle = "writingStyle"
        static let customInstructions = "customInstructions"
        static let collectTypingHistory = "collectTypingHistory"
        static let personalizationStrength = "personalizationStrength"
        static let alternativesAfterDelay = "alternativesAfterDelay"
        static let synonymsAfterDelay = "synonymsAfterDelay"
        static let labsDelay = "labsDelay"
        static let recordWithoutAccepts = "recordWithoutAccepts"
        static let disabledDomains = "disabledDomains"
        static let appOverrides = "appOverrides"
        static let emojiEnabled = "emojiEnabled"
        static let macrosEnabled = "macrosEnabled"
        static let autocorrectMode = "autocorrectMode"
        static let writingRules = "writingRules"
        static let learnRejections = "learnRejections"
        static let rejections = "spellingRejections"
        static let learnCorrections = "learnCorrections"
        static let corrections = "learnedCorrections"
        static let spellingExceptions = "spellingExceptions"
        static let autocorrectEnabled = "autocorrectEnabled"
        static let skipOnTypo = "skipOnTypo"
        static let autocorrectLanguage = "autocorrectLanguage"
        static let emoticonsEnabled = "emoticonsEnabled"
        static let emojiSkinTone = "emojiSkinTone"
        static let emojiGender = "emojiGender"
        static let emojiIncludeNeutral = "emojiIncludeNeutral"
        static let includeTrailingSpace = "includeTrailingSpace"
        static let includeTrailingPunctuation = "includeTrailingPunctuation"
        static let escapeBehavior = "escapeBehavior"
        static let acceptWordKey = "acceptWordKey"
        static let acceptAllKey = "acceptAllKey"
        static let dismissKey = "dismissKey"
        static let toggleKey = "toggleKey"
        static let forceActivateKey = "forceActivateKey"
        static let appPauseKey = "appPauseKey"
        static let wordAlternativesKey = "wordAlternativesKey"
        static let proofreadKey = "proofreadKey"
        static let writingGoals = "writingGoals"
        static let englishConvention = "englishConvention"
        static let proofreadAfterPause = "proofreadAfterPause"
    }
}
