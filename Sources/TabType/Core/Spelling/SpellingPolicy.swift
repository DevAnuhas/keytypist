import AppKit

enum NativeSpelling: Equatable {
    case recognized, noCorrection, unavailable, proposed(String)

    /// Query only the candidate word. Never add to or enumerate the user's dictionary.
    @MainActor static func check(_ word: String, language: String) -> Self {
        let checker = NSSpellChecker.shared
        if checker.hasLearnedWord(word) { return .recognized }
        let matches: (String) -> Bool = { $0.split(whereSeparator: { $0 == "_" || $0 == "-" }).first.map(String.init) == language }
        guard let locale = checker.userPreferredLanguages.first(where: matches)
                ?? checker.availableLanguages.first(where: matches) else { return .unavailable }
        let tag = NSSpellChecker.uniqueSpellDocumentTag()
        defer { checker.closeSpellDocument(withTag: tag) }
        let range = NSRange(location: 0, length: word.utf16.count)
        guard checker.checkSpelling(of: word, startingAt: 0, language: locale, wrap: false,
                                    inSpellDocumentWithTag: tag, wordCount: nil) == range else { return .recognized }
        guard let fix = checker.correction(forWordRange: range, in: word, language: locale,
                                           inSpellDocumentWithTag: tag) else { return .noCorrection }
        return .proposed(fix)
    }
}

enum SpellingPolicy {
    static func eligible(_ word: String) -> Bool {
        (3...40).contains(word.count) && word.allSatisfy { $0.isLetter && !$0.isUppercase }
            && word == word.lowercased()
    }

    /// Match the entire whitespace-delimited token, never the tail of a path or identifier.
    static func token(before: String) -> String? {
        guard before.last == " " || before.last == "\u{a0}" else { return nil }
        let line = before.dropLast()
        let word = String(line.reversed().prefix { !$0.isWhitespace }.reversed())
        return eligible(word) ? word : nil
    }

    /// The word just finished in the field. The keystrokes confirm that the field
    /// has caught up. They can also begin with text from before a click or an
    /// approved edit, so they never decide where the word starts.
    static func typedToken(before: String, keystrokes: String) -> String? {
        guard let word = token(before: before), keystrokes.hasSuffix(word + " ") else { return nil }
        return word
    }

    static func word(before: String) -> String? {
        guard let word = token(before: before) else { return nil }
        let earlier = before.dropLast(word.count + 1)
        guard !earlier.split(whereSeparator: { !$0.isLetter }).contains(where: { $0.lowercased() == word }) else { return nil }
        return word
    }

    static func protected(_ word: String, exceptions: Set<String>, rejected: Set<String>, partial: Bool) -> Bool {
        if partial {
            return exceptions.contains { $0.hasPrefix(word) } || rejected.contains { $0.hasPrefix(word) }
        }
        return exceptions.contains(word) || rejected.contains(word)
    }

    // Short tokens and arbitrary substitutions are especially ambiguous. Only
    // allow specific common slips, or obvious mechanical errors in longer words.
    // macOS must propose the same word before anything is changed.
    static let commonSlips = [
        "teh": "the", "adn": "and", "hte": "the", "tihs": "this", "taht": "that",
        "wiht": "with", "thsi": "this", "woudl": "would", "coudl": "could", "shoudl": "should",
        "recieve": "receive", "recieved": "received", "definately": "definitely",
        "definitly": "definitely", "seperate": "separate", "occured": "occurred",
        "neccessary": "necessary", "becuase": "because", "tommorow": "tomorrow",
        "tommorrow": "tomorrow", "untill": "until",
        "accomodate": "accommodate", "accomodation": "accommodation", "acheive": "achieve",
        "apparantly": "apparently", "appearence": "appearance", "arguement": "argument",
        "basicly": "basically", "beautifull": "beautiful", "begining": "beginning",
        "beleive": "believe", "buisness": "business", "calender": "calendar",
        "comming": "coming", "commitee": "committee", "completly": "completely",
        "concious": "conscious", "diffrent": "different", "dissapointed": "disappointed",
        "embarass": "embarrass", "embarassed": "embarrassed", "embarassing": "embarrassing",
        "enviroment": "environment", "excelent": "excellent", "existance": "existence",
        "experiance": "experience", "familar": "familiar", "finaly": "finally",
        "foriegn": "foreign", "fourty": "forty", "freind": "friend",
        "freinds": "friends", "garantee": "guarantee", "goverment": "government",
        "grammer": "grammar", "happend": "happened", "immediatly": "immediately",
        "independant": "independent", "intrested": "interested", "intresting": "interesting",
        "knowlege": "knowledge", "lenght": "length", "liason": "liaison",
        "libary": "library", "maintainance": "maintenance", "noticable": "noticeable",
        "occassion": "occasion", "occurence": "occurrence", "occuring": "occurring",
        "percieve": "perceive", "posession": "possession", "prefered": "preferred",
        "priviledge": "privilege", "probaly": "probably", "pronounciation": "pronunciation",
        "questionaire": "questionnaire", "realy": "really", "reccomend": "recommend",
        "recomend": "recommend", "recomendation": "recommendation", "refered": "referred",
        "rember": "remember", "responsability": "responsibility", "restaraunt": "restaurant",
        "resturant": "restaurant", "sentance": "sentence", "similiar": "similar",
        "speach": "speech", "strenght": "strength", "succesful": "successful",
        "successfull": "successful", "sucessful": "successful", "suprise": "surprise",
        "suprised": "surprised", "thier": "their", "tomorow": "tomorrow",
        "tounge": "tongue", "transfered": "transferred", "truely": "truly",
        "unfortunatly": "unfortunately", "usualy": "usually", "vegitable": "vegetable",
        "wierd": "weird", "writting": "writing"
    ]

    /// A known slip beats a mechanically similar but unrelated word.
    /// This is only used to populate choices for explicit approval.
    static func commonCompletions(_ prefix: String) -> [String] {
        Set(commonSlips.filter { $0.key.hasPrefix(prefix) }.values)
            .sorted { ($0.count, $0) < ($1.count, $1) }
    }

    static func permits(_ word: String, fix: String, language: String,
                        native: NativeSpelling) -> Bool {
        guard eligible(word), fix != word, fix.allSatisfy(\.isLetter), native == .proposed(fix) else { return false }
        if language == "en", commonSlips[word] == fix { return true }
        guard word.count >= 5, SymSpell.damerauOSA(word, fix, max: 1) == 1 else { return false }
        if word.count == fix.count {
            // At distance one, two differing positions can only be an adjacent swap.
            return zip(word, fix).filter { $0 != $1 }.count == 2
        }
        // A triple keypress is a strong signal. A missing or extra letter alone isn't.
        return word.count == fix.count + 1 && word.contains { letter in
            word.contains(String(repeating: String(letter), count: 3)) &&
                !fix.contains(String(repeating: String(letter), count: 3))
        }
    }
}
