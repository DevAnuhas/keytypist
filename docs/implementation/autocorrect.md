# Autocorrect in KeyTypist

People typing names, brands and technical terms need to trust the text they just wrote. The 2.6.1 English checker returned “Sigma” for “Figma” and “Racist” for “Raycast”. The macOS checker also proposed “Recast” for “Raycast”. A spelling suggestion alone is insufficient evidence to rewrite a word.

## Release criteria

- Use one **Fix typos automatically** toggle, on by default. Preserve existing On and Off choices and app overrides. Map 2.7.0 **Suggest only** to Off, including when syncing. In that case, reset per-app On to the global default because it previously required approval for each edit.
- Keep names, mixed case, acronyms, addresses, identifiers, learned words, exceptions and repeated unfamiliar vocabulary intact. Use the same protections when deciding whether to pause predictions. Leave ambiguous cases alone. Skip automatic fixes when macOS lacks the selected language. Dictionary completions remain independent.
- Correct clear slips such as “teh” and “recieve” in supported prose fields after a space. A single immediate Backspace restores the original spelling. Avoid repeating a rejected change in this session. Offer an explicit, editable **Never correct** list on this Mac.
- Honor secure fields, exclusions and language choices. Cancel stale edits on navigation, focus or selection changes, further typing or host autocorrection. Never edit on submit. Do not log spelling pairs, silently persist typed vocabulary or send text to a remote model.
- On each release candidate, run a fixed synthetic regression set. Require zero automatic replacements in the protected set and correct output for the positive controls. Verify actual text and caret in native and web fields, including undo, disabled autocorrect and stale input. Record unsupported hosts separately.

Automatic edits depend on reliable field readback and language support. Missing a possible correction is acceptable. Replacing the system dictionary, changing its learned words, and collecting writing history are outside this change.
