# PowerShell coding standards and engineering discipline

## Language and formatting

- Windows PowerShell 5.1 is the compatibility floor. Verify syntax, parameter availability and .NET APIs against it, not just PowerShell 7. Do not introduce `??`, `?.`, ternary operators, `&&`/`||`, PowerShell 7 native-command semantics or newer-only .NET helpers without a deliberate compatibility design.
- Preserve existing UTF-8 BOM, line endings, four-space indentation, casing and organization of the `.ps1` file. New Markdown instructions use UTF-8. No whole-file formatting churn. English identifiers, comments, diagnostics, help and documentation; no decorative emoji in console output.
- Preserve `#Requires`, `CmdletBinding`, parameter names, types/defaults, validation attributes and comment-based help. Keep public behavior explicit; new nontrivial helpers need concise purpose, parameters, output and failure/ownership notes where useful. Do not blindly impose .NET/XML conventions on PowerShell.
- Keep `Set-StrictMode -Version Latest` and fail-fast error policy. Validate real preconditions before mutations; expected absence and optional features may have explicit branches. Avoid silent null checks that skip required work, catch-all default substitution and unchecked native calls.

## Functions and native execution

- Maintain the `Run` / `Capture` separation. `Run` displays native stdout to the host without leaking it into the function result; `Capture` returns intended text only and checks exit code. For a tool requiring both streams for diagnostics, capture intentionally (as `Invoke-QtDeployment` does); do not change global stream handling to hide errors.
- Use explicit executable paths from verified tools and argument arrays. Do not concatenate shell commands or use `Invoke-Expression`. Handle native argument quoting on Windows PowerShell 5.1, including spaces, quotes, empty arguments and trailing backslashes. `Start-Process -ArgumentList` is not a universal argv-preserving API: verify actual quoting and use `-Wait -PassThru` and `ExitCode` where appropriate.
- Capture `$LASTEXITCODE` immediately after the native invocation; do not confuse `$?`, exceptions or stderr with exit status. Preserve temporary `$ErrorActionPreference` changes with `try/finally`. Native stderr may carry normal diagnostics; neither treat every stderr line as fatal nor ignore a nonzero exit code.
- Return a single well-defined object/string/bool/collection; suppress incidental cmdlet and method output. Explicitly handle empty, one-element and multi-element collections (`@(...)` when necessary), strict-mode property access and scalar unrolling. Use culture-invariant version parsing and ordinal comparison for exact identifiers; validate parser formats and fail on ambiguity.
- Prefer explicit loops, deterministic ordering, bounded discovery and iterative traversal. Avoid unnecessary recursive searches, global scans, avoidable work, or speculative optimizations. Measure before claiming performance improvement.

## Environment and failure behavior

- Use `-LiteralPath` where available; for APIs without it use validated paths and literal-safe .NET methods. Do not pass untrusted paths through wildcard expansion. Use `Join-Path` rather than hand-building path separators. Preserve path semantics in qmake arguments and any generated metadata.
- Keep process-scoped PATH, TLS, Qt and uv changes local and restore prior values (including unset) in `finally`. Refresh PATH only when needed; never permanently rewrite user/machine PATH. Do not leak credentials, tokens or local private paths into public artifacts.
- Dispose locks and restore pushed locations on every exit. Clean only paths/processes explicitly owned by the current operation. Preserve primary errors when cleanup also fails; surface cleanup failures separately.
- Preserve Y/N confirmation before provisioning, success/failure/cancellation exit behavior, redirected input handling and final pause semantics. Only explicit selection can start a build. `-AssumeYes` requires a selector and skips confirmation and `-NoPause` skips the final pause. Do not introduce unattended prompts or forcibly close external processes.
- No incidental dependency upgrades, global installs, package migrations, broad redesigns or weakened validation. Fix root causes with narrowly scoped recovery for verified recoverable conditions; document and test exceptions.

## Console presentation

Preserve the current `Step` convention (a blank line before the `=== ... ===` heading), aligned configuration labels, existing Y/N prompt layout, readable success/error summaries and final pause behavior. Avoid redundant blank lines, doubled headings, misleading install notices, cursor manipulation or incidental cosmetic churn. Keep progress output legible and preserve native exit codes when merging diagnostic streams. Review both success and failure transcripts after any console-output change; do not import formatting assumptions from unrelated repositories.

## Console input

Read an entire line with `Read-Host`. Wait for Enter before acting on a menu selection or Y/N confirmation. Reject blank input and invalid or multiple choices. Never use a default or act on a single keystroke. Keep 0 as an explicit exit. Print one blank line after each response and avoid a second separator when a stage follows. Test the menu in a terminal, including editing a choice before pressing Enter.
