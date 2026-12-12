# Testing and verification

## Evidence levels

- Inspect current files, diff and relevant upstream contracts. Static review is useful but does not execute native Windows tools. The supplied repository does not contain a test framework; do not invent test files or assert a suite passed. For new regression tests, prefer controlled, dependency-free PowerShell 5.1 fixtures or an explicitly approved test harness. Avoid new permanent dependencies without justification.
- When Windows PowerShell is available, parse the file without executing it:

```powershell
$tokens = $null
$errors = $null
$path = (Resolve-Path -LiteralPath '.\src\smplayer_build_bootstrapper.ps1').Path
$null = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
if ($errors.Count -ne 0) { $errors | Out-String | Write-Error; exit 1 }
```

A successful parse does not validate APIs, runtime control flow or compatibility of native tools. PowerShell 7 parsing is not equivalent to 5.1 verification. Never run or dot-source the production script merely to load functions; its top-level body can install packages and mutate source/cache/output. For unit-level probes isolate testable helper logic without executing the entry point.
- Perform authorized real Windows runs in a disposable VM or controlled workspace with separate source/cache/output roots. Do not use the user's primary checkout as a destructive test fixture. Avoid network and installations unless authorized; fixtures should not modify system dependencies. Record OS, PS version, selected source revision, actual toolchain, commands, exit codes and observed artifacts. Report skipped checks and reasons.

Run `tests/Test-Targets.ps1` and `tests/Test-Downloads.ps1` offline. The target fixture binds the real parameter block and substitutes native tools. On Windows also exercise the console and both native builds.

## Regression matrix (select affected cases)

| Area | Positive and negative cases |
| --- | --- |
| Host/paths | x64 PS 5.1; unsupported host; accept ordinary spaces in source/cache/output, reject non-ASCII and prohibited metacharacters in source/cache; nested or equal roots; invalid options before mutation. |
| Input | Empty input, whitespace and invalid keys followed by each of 0–3. Verify no default selection, immediate exit, Y, N, Enter without confirmation, explicit legacy true/false, selector conflict, missing selector with `-AssumeYes`, redirected stdin, `-AssumeYes`/`-NoPause` independently; no unexpected interactive prompts in automation. |
| Source | first clone, reuse without fetch, explicit checkout from script root or `-RepoDir`, archive revision 0; dirty/divergent update rejected, wrong origin/branch, partial checkout and clone failure preserve data. |
| Dependency discovery | all present, none present, only one kit absent; wrong architecture/version/ABI, missing DLL/tool, cache incomplete, PATH collisions, `-NoInstall`; avoid unnecessary WinGet/Python/uv install; confirm a fully eligible local kit requires no package discovery/download; cache hit does not trigger reinstall. |
| WinGet/uv | successful WinGet install, existing uv, exact archive extraction error fallback, different error (including hash or policy) fails, failed PyPI fallback, restore `PIP_CONFIG_FILE` and `UV_*`, no global Python package changes. |
| New dynamic resolution | fixtures for declared/absent/conflicting constraints; stable deterministic selection; unsupported ABI, ambiguous asset, network/rate-limit failures, bad or missing checksum (including missing, malformed or conflicting GitHub asset digests), archive traversal, wrong actual GCC or Binutils versions despite plausible asset names, colliding cache identities and failed staging. These checks are conditional on introducing such a feature. |
| Build | portable and standard configurations, valid jobs, qmake/make/GCC nonzero exit, missing binary despite zero exit, revision header precedence, translations and shortcut handling; source files preserved. |
| Deployment | normal windeployqt; wrong qmake plugin/bin path; exact plugin failure fallback; unrelated deployment error remains fatal; missing qwindows.dll, wrong PE architecture, missing transitive DLL; local qt.conf works on clean host. |
| Optional features | absent engine/SSL, trusted existing mpv, explicit SSL pair, unavailable legacy mirror; no implicit engine or obsolete SSL download. |
| Console | Preserve section spacing, aligned settings, confirmation and final pause; readable normal and error output without duplicate headings or broken native diagnostics. |
| Future optional compression | Only if explicitly introduced: reuse verified UPX, no automatic provisioning when disabled/unrequested, `-NoInstall` prevents installation/download, requested compression with unavailable tool fails, validate compressed output startup. |
| Publication | Both creates separate manifests and hashes, failed second edition leaves no partial pair, single-target layout remains flat, no final output on required failure, previous builds/cache untouched, collision-safe timestamp, matching build-info hash, own staging cleaned, lock contention and release, PATH/Qt/TLS restored. |
| Runtime | launch published smplayer.exe on a clean compatible Windows installation without selected toolchain PATH, inspect plugin loading; test playback only with a configured trusted engine. Standard executable is not an installer. |

Use controlled stubs for native exit codes/metadata when testing error paths; do not replicate the production algorithm as the oracle. Independently validate expected output, source changes and cleanup. For a full manual run after confirmation, use the README's documented invocation and use `-Target Portable -AssumeYes -NoPause -NoInstall` for a preprovisioned unattended scenario. `-NoInstall` alone does not prohibit source cloning or an explicitly requested source update.

A successful compile is not sufficient evidence for deployment. Static imports are not sufficient evidence for runtime playback. Report both separately. For documentation-only changes, check links, baseline statements and synchronized skills; do not run the bootstrapper unnecessarily.

Run Test-Targets.ps1 for paths containing spaces. On Windows, build Both with a fresh kit and a reused kit in a path containing spaces. Check qmake dependency scanning, generated resources, revision headers and each edition. Repeat with -NoThemes and a path without spaces.
