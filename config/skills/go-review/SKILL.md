---
name: go-review
description: Go-specific review checklist to apply before considering an implementation done
---
When writing or reviewing Go code, check specifically:

- Every returned error is handled; none are silently ignored (a bare `_ =` on an error is suspect).
- Deferred cleanup (`Close`, `Unlock`, `cancel`) is present on every path, including early returns.
- Errors are wrapped with context (`fmt.Errorf("...: %w", err)`), not swallowed or double-logged.
- Inputs at boundaries are validated; malformed or truncated input fails loudly rather than panicking
  or producing silent garbage.
- Slices and maps are bounds-checked before indexing; integer conversions cannot overflow a length.
- Exported names have doc comments; unexported helpers stay small and single-purpose.
