use harper_core::{
    Dialect, Document,
    linting::{LintGroup, LintKind, Suggestion},
    parsers::PlainEnglish,
    spell::FstDictionary,
};
use serde_json::{Value, json};
use std::{
    ffi::{CString, c_char},
    panic::catch_unwind,
    ptr,
};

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
    for (rule, lints) in group.organized_lints(&doc) {
        for lint in lints {
            use LintKind::*;
            if !matches!(
                lint.lint_kind,
                Agreement
                    | BoundaryError
                    | Grammar
                    | Miscellaneous
                    | Punctuation
                    | Repetition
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
            let replacement: String = match lint.suggestions.first() {
                Some(Suggestion::ReplaceWith(s)) => s.iter().collect(),
                Some(Suggestion::InsertAfter(s)) => span.iter().chain(s).collect(),
                _ => continue,
            };
            if replacement == original
                || replacement.is_empty()
                || replacement.encode_utf16().count() > 20
            {
                continue;
            }
            results.push(json!({
                "rule": rule, "category":lint.lint_kind.to_string_key(),
                "location": offsets[start], "length": offsets[end] - offsets[start],
                "original":original, "replacement":replacement, "message":lint.message
            }));
        }
    }
    results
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
}
