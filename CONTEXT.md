# KeyTypist

A free, local-first macOS writing assistant forked from [TabType](https://github.com/nilava/TabType). The goal is useful Cotypist capabilities, including Pro/Labs, implemented independently and verified rather than inferred from source or marketing.

## Current state

- KeyTypist `2.11.0` (build `27`) offers local English paragraph review with Harper. Red marks corrections and orange marks optional writing suggestions. Click the count to browse issues. On request the selected local model can preview a concise, friendly or professional rewrite of a sentence or short paragraph. Local rules flag contextual word choices, tone and user-defined terms. Remembering repeated spelling rejections is opt-in on this Mac. Underlines after a pause default to On and respect a saved Off choice. KeyTypist skips automatic warnings already visibly marked by the editor when available through Accessibility. **⌃⌥P** retains the full review. Grammar changes require confirmation. KeyTypist checks macOS spelling before fixing obvious typos. Text Tools uses a single **Fix typos automatically** toggle and an editable list of local exceptions. The former Suggest only preference becomes Off. A single immediate Backspace restores the original spelling for the session. See [autocorrect](docs/implementation/autocorrect.md). Word choices show up to three options. English synonyms use sentence context and grammatical form. Common word spacing issues and mistyped prefixes require approval. Automatic alternatives and synonyms remain opt-in. The [release roadmap](https://github.com/DevAnuhas/keytypist/issues/35) tracks the sequence through v3.0.0. KeyTypist 2.5.0 and later can update in About. KeyWeave 2.4.0 and earlier stay on their frozen feed and need a manual install with new permissions. See [fork identity](docs/FORK-IDENTITY.md).
- The installed `2.2.1` launch and core suggestions were confirmed working by the user. Startup opens Setup, requires its own Accessibility grant, and loads only an installed local model; downloads remain explicit.
- Optional services require their local controls; defaults remain off. App/domain exclusions and secure fields constrain acquisition, and consent changes invalidate in-flight/cached results. Sync cannot grant privacy consent from another Mac. Sparkle checks the KeyTypist-owned signed feed daily; installation requires user action. Remote catalog refresh and model-download resume remain disabled. Full Pro/Labs parity is unfinished.
- Bundle/preferences ID `dev.anuhas.keytypist` and isolated storage, Keychain and iCloud namespaces stay unchanged. Never automatically access or migrate TabType/Cotypist data.
- Captures bind to a specific window/field, clipboard restoration preserves newer copies, and erasure generations prevent stale sync payloads restoring deleted writing. Synthetic two-peer sync tests do not establish live cross-Mac iCloud delivery; broad host compatibility, live input methods and editors with incomplete Accessibility data still need verification.

## References

- [Milestone](docs/MILESTONE.md), [fork isolation](docs/FORK-IDENTITY.md), [research](docs/research/README.md), [release instructions](docs/runbooks/releasing.md).
- [Gate 0 verification](docs/implementation/gate0-isolation.md) and [AX fallback](docs/implementation/ax-context-fallback.md).

Preserve upstream MIT attribution. Keep personal writing, proprietary app material, credentials and raw platform receipts outside git. No paid services, purchases or Cotypist decompilation are authorized.
