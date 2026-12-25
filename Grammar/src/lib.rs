use harper_core::{
    Dialect, Document, IrregularVerbs, Span, Token, TokenStringExt,
    linting::{Lint, LintGroup, LintKind, Suggestion},
    parsers::PlainEnglish,
    spell::{Dictionary, FstDictionary},
};
use serde_json::{Value, json};
use std::{
    ffi::{CString, c_char},
    panic::catch_unwind,
    ptr,
};

/// "has falled" needs a participle and "she falled" needs the simple past.
fn needs_participle(before: &[char]) -> bool {
    let before: String = before.iter().collect();
    let mut pronouns = 0;
    for word in before.to_lowercase().split_whitespace().rev().take(4) {
        match word {
            "have" | "has" | "had" | "having" | "haven't" | "hasn't" | "hadn't" | "is" | "are"
            | "was" | "were" | "be" | "been" | "being" | "isn't" | "aren't" | "wasn't"
            | "weren't" => return true,
            _ if word.ends_with("'ve") || word.ends_with("’ve") => return true,
            "i" | "you" | "we" | "they" | "he" | "she" | "it" if pronouns == 0 => pronouns = 1,
            "not" | "never" | "ever" | "just" | "already" | "also" | "always" | "even"
            | "almost" => {}
            _ => return false,
        }
    }
    false
}

/// A report followed by a second clause with a bare count noun, as in
/// "We tested the editor, sidebar doesn't open". Only consider the first
/// comma. A leading condition such as "When we tested..." needs its comma.
fn missing_article_after_comma(sentence: &[Token], source: &[char]) -> Option<Lint> {
    let index = sentence.iter_comma_indices().next()?;
    let mut opening = sentence[..index].iter_words();
    let subject = opening.next()?;
    let verb = opening.next()?;
    if !subject.kind.is_subject_pronoun()
        || !(verb.kind.is_verb_past_form() || verb.kind.is_verb_simple_past_form())
        || opening.next().is_none()
    {
        return None;
    }

    let [comma, space, noun, rest @ ..] = &sentence[index..] else {
        return None;
    };
    if !space.kind.is_space()
        || !noun.kind.is_singular_noun()
        || noun.kind.is_plural_noun()
        || !noun.kind.is_countable_noun()
        || noun.kind.is_mass_noun()
        || noun.kind.is_pronoun()
        || noun.kind.is_proper_noun()
        || noun.kind.is_determiner()
        || noun.kind.is_conjunction()
        || noun.kind.is_adverb()
        || !noun.get_ch(source).iter().all(char::is_ascii_lowercase)
    {
        return None;
    }
    // Harper also lists several words that stand alone as count nouns.
    let word = noun.get_str(source);
    if matches!(
        word.as_str(),
        "why" | "today" | "tomorrow" | "yesterday" | "tonight" | "mom" | "dad"
    ) {
        return None;
    }
    let mut predicate = rest.iter().filter(|t| !t.kind.is_space());
    match predicate.next()?.get_str(source).as_str() {
        "doesn't" | "doesn’t" => {}
        "does" if predicate.next()?.get_str(source) == "not" => {}
        _ => return None,
    }
    if !predicate.next()?.kind.is_verb_lemma() {
        return None;
    }
    let fix = format!(". The {word}");
    Some(Lint {
        span: Span::new(comma.span.start, noun.span.end),
        lint_kind: LintKind::Grammar,
        suggestions: vec![Suggestion::ReplaceWith(fix.chars().collect())],
        message: "Start a new sentence and add “The” before the noun.".into(),
        ..Default::default()
    })
}

fn check(text: &str) -> Vec<Value> {
    // A new group confines Harper's sentence caches to this request.
    let mut group = LintGroup::new_curated(FstDictionary::curated(), Dialect::American);
    group.config.set_rule_enabled("SpellCheck", false);
    // General compound splitting mistakes product names for two words.
    // Specific rules such as OpenCompounds still catch "alot".
    group.config.set_rule_enabled("SplitWords", false);
    let doc = Document::new_curated(text, &PlainEnglish);
    let chars: Vec<char> = text.chars().collect();
    let mut offsets = vec![0];
    for ch in &chars {
        offsets.push(offsets.last().unwrap() + ch.len_utf16());
    }
    let mut results = vec![];
    let mut rules = group.organized_lints(&doc);
    for sentence in doc.iter_sentences() {
        if let Some(lint) = missing_article_after_comma(sentence, &chars) {
            rules
                .entry("MissingArticleAfterComma".into())
                .or_default()
                .push(lint);
        }
    }
    for (rule, lints) in rules {
        for lint in lints {
            use LintKind::*;
            if !matches!(
                lint.lint_kind,
                Agreement
                    | BoundaryError
                    | Enhancement
                    | Grammar
                    | Miscellaneous
                    | Punctuation
                    | Readability
                    | Redundancy
                    | Repetition
                    | Style
                    | Typo
                    | Usage
                    | WordChoice
                    | WordOrder
            ) {
                continue;
            }
            let (start, end) = (lint.span.start, lint.span.end);
            let Some(span) = chars.get(start..end) else {
                continue;
            };
            if span.is_empty() || span.len() > 60 {
                continue;
            }
            let original: String = span.iter().collect();
            if lint.lint_kind == Repetition
                && matches!(
                    original.to_lowercase().as_str(),
                    "had had" | "that that" | "very very" | "so so" | "can can" | "really really"
                )
            {
                continue;
            }
            // Limit optional writing advice to phrases. Do not expand individual
            // abbreviations or suggest stylistic changes to unfamiliar names.
            let wording = matches!(
                lint.lint_kind,
                Enhancement | Readability | Redundancy | Style
            );
            if wording && original.split_whitespace().count() < 2 {
                continue;
            }
            let mut choices = Vec::<String>::new();
            for suggestion in &lint.suggestions {
                let mut value: String = match suggestion {
                    Suggestion::ReplaceWith(s) => s.iter().collect(),
                    Suggestion::InsertAfter(s) => span.iter().chain(s).collect(),
                    Suggestion::Remove => continue,
                };
                // A few exact-match style rules always return lowercase text,
                // including when the phrase starts a sentence.
                if wording && span[0].is_uppercase() && value.starts_with(char::is_lowercase) {
                    let mut letters = value.chars();
                    let first = letters.next().unwrap();
                    value = first.to_uppercase().chain(letters).collect();
                }
                if value == original
                    || value.trim().is_empty()
                    || value.encode_utf16().count() > 20
                    || value.contains(char::is_control)
                    || choices.iter().any(|v| v.trim_end() == value.trim_end())
                {
                    continue;
                }
                choices.push(value);
            }
            // Harper returns these in a random order.
            if rule == "RegularIrregulars" {
                let verbs = IrregularVerbs::curated();
                let participle = needs_participle(&chars[..start]);
                choices.sort_by_key(|v| {
                    let past = verbs
                        .get_past_participle_for_preterite(&v.to_lowercase())
                        .is_some_and(|p| p != v.to_lowercase());
                    (past == participle, v.clone())
                });
            }
            choices.truncate(3);
            let Some((replacement, alternatives)) = choices.split_first() else {
                continue;
            };
            results.push(json!({
                "rule": rule, "category":lint.lint_kind.to_string_key(),
                "location": offsets[start], "length": offsets[end] - offsets[start],
                "original":original, "replacement":replacement, "alternatives":alternatives, "message":lint.message
            }));
        }
    }
    results
}

/// Fallback when macOS can tag a word but has no English lemma dictionary.
/// Use the same local dictionary as proofreading, including irregular verbs.
fn inflected(word: &str, verb: bool) -> bool {
    let dict = FstDictionary::curated();
    let Some(entry) = dict.get_word_metadata_str(word) else {
        return false;
    };
    if verb {
        entry.is_verb() && !entry.is_verb_lemma()
    } else {
        entry.is_plural_noun_only()
    }
}

/// # Safety
/// The caller supplies a readable UTF-8 buffer for this call only.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kt_inflected(bytes: *const u8, count: usize, verb: bool) -> bool {
    if bytes.is_null() || count == 0 || count > 160 {
        return false;
    }
    catch_unwind(|| {
        let bytes = unsafe { std::slice::from_raw_parts(bytes, count) };
        std::str::from_utf8(bytes).is_ok_and(|word| inflected(word, verb))
    })
    .unwrap_or(false)
}

/// # Safety
/// The caller provides a readable UTF-8 buffer valid for this call. The returned
/// JSON must be released exactly once with kt_free_review.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kt_review(bytes: *const u8, count: usize) -> *mut c_char {
    if bytes.is_null() || count == 0 || count > 8192 {
        return ptr::null_mut();
    }
    catch_unwind(|| {
        let bytes = unsafe { std::slice::from_raw_parts(bytes, count) };
        let text = std::str::from_utf8(bytes).ok()?;
        let data = serde_json::to_vec(&check(text)).ok()?;
        Some(CString::new(data).ok()?.into_raw())
    })
    .ok()
    .flatten()
    .unwrap_or(ptr::null_mut())
}

/// # Safety
/// The pointer must be the unmodified result of kt_review, or null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kt_free_review(json: *mut c_char) {
    if !json.is_null() {
        drop(unsafe { CString::from_raw(json) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn grammatical_forms_without_system_lemmas() {
        for word in ["walked", "writing", "bought", "wrote"] {
            assert!(inflected(word, true), "{word}");
        }
        assert!(!inflected("buy", true));
        assert!(inflected("vehicles", false));
        assert!(!inflected("vehicle", false));
    }

    #[test]
    fn split_only_when_the_second_clause_needs_an_article() {
        for text in [
            "We tested the editor, sidebar doesn't show updates",
            "I checked the editor, sidebar does not show updates.",
        ] {
            assert!(
                check(text)
                    .iter()
                    .any(|e| e["original"] == ", sidebar" && e["replacement"] == ". The sidebar"),
                "{text}"
            );
        }
        for text in [
            "When we tested the editor, sidebar doesn't show updates.",
            "I checked the editor, sidebar and toolbar.",
            "I checked the editor, and it doesn't show updates.",
            "I checked the editor, it doesn't show updates.",
            "I checked the editor, the sidebar doesn't show updates.",
            "I checked the editor, Sidebar doesn't show updates.",
            "I checked the editor, software doesn't show updates.",
            "I compared the schedules, tomorrow doesn't work for me.",
            "I checked the list, mom doesn't have a ticket.",
            "I checked the list, why doesn't everyone have a ticket?",
            "I checked the editor, sidebar doesn't",
            "I checked the editor. In this version, sidebar doesn't show updates.",
        ] {
            assert!(
                !check(text)
                    .iter()
                    .any(|e| e["rule"] == "MissingArticleAfterComma"),
                "{text}"
            );
        }
    }

    #[test]
    fn clarity_and_alternatives() {
        let edits = check("Send an email to the team. This is sufficient enough for now.");
        assert!(edits.iter().any(|e| e["original"] == "Send an email to"
            && e["replacement"] == "Email"
            && e["category"] == "Style"));
        assert!(edits.iter().any(|e| e["category"] == "Redundancy"
            && e["replacement"] == "sufficient"
            && e["alternatives"] == json!(["enough"])));
        let edits = check("The results are very good.");
        assert!(
            edits
                .iter()
                .any(|e| e["category"] == "Enhancement" && e["replacement"] == "excellent")
        );
        let edits = check("Their going to the office.");
        assert!(
            edits
                .iter()
                .any(|e| e["replacement"] == "They're" && e["alternatives"] == json!([]))
        );
    }

    #[test]
    fn english_edits() {
        let fixes = check("👋 I should of sent the the invoice.");
        assert!(
            fixes.iter().any(|e| e["location"] == 5
                && e["length"] == 9
                && e["replacement"] == "should have")
        );
        assert!(fixes.iter().any(|e| e["replacement"] == "the"));
        assert!(
            check("Please send it,thanks.")
                .iter()
                .any(|e| e["replacement"] == ", ")
        );
        assert!(check("I use KeyTypist, Raycast and Supabase.").is_empty());
        assert!(check("I had had enough.").is_empty());
        assert!(check("Please use raycast for this task.").is_empty());
    }

    #[test]
    fn irregular_verbs_follow_the_sentence() {
        for (text, fix) in [
            ("She falled asleep.", "fell"),
            ("He has falled asleep.", "fallen"),
            ("Have you ever falled asleep?", "fallen"),
        ] {
            let edits = check(text);
            let edit = edits.iter().find(|e| e["original"] == "falled").unwrap();
            assert_eq!(edit["replacement"], fix, "{text}");
        }
    }
}
