---
name: smplayer-build-bootstrapper
description: Maintain and review the standalone SMPlayer Windows PowerShell 5.1 build bootstrapper, including explicit Portable, Standard and Both target selection, Git source acquisition, Qt and MinGW compatibility, GCC and Binutils discovery, portable Git/Python/uv/aqtinstall provisioning, cache integrity, native compilation, deployment, regression verification, documentation and releases.
---
# SMPlayer Build Bootstrapper engineering protocol

Use this skill for every task in this repository. Read the complete mandatory references before editing; consult every relevant task reference. The current source and explicit user requirements override stale descriptive baseline details. A reference's proposed enhancement is not evidence that it is already implemented.

## Mandatory references (all tasks)

- [Repository and contracts](references/repository-and-contracts.md): scope, build modes, inputs and outputs, actual baseline.
- [Coding standards](references/coding-standards.md): PowerShell compatibility, defensive programming and process semantics.
- [Safety and integrity](references/safety-and-integrity.md): filesystem ownership, network trust, dependency and publication safeguards.

## Task-specific references

- [Source acquisition](references/source-acquisition.md): standalone cloning, explicit checkouts and update policy.
- [Toolchain resolution](references/toolchain-resolution.md): dependency discovery, Qt/MinGW pairing, version resolution, WinLibs evaluation and future dynamic cache design.
- [Build and deployment](references/build-and-deployment.md): qmake, GCC, translation compilation, Qt plugin discovery and runtime validation.
- [Testing and verification](references/testing-and-verification.md): static and real Windows validation, regression matrix.
- [Lessons and regressions](references/lessons-and-regressions.md): historical WinGet and Qt failures and remaining review boundaries.
- [Delivery and release](references/delivery-and-release.md): scope, changed-only ZIP delivery, synchronized skills and user-facing documentation.

## Workflow

1. Inspect the actual checkout, script, README, relevant upstream files and history. Identify what is verified, what is a current implementation detail and what is merely proposed. Do not execute downloaded code simply to inspect it.
2. Define scope, required invariants, failure and cancellation behavior, external installations and authorized side effects. Preserve both build modes and existing user contracts.
3. For dependency work, establish the supported Qt/compiler pair and architecture from source and vendor metadata before selecting tools. Prefer compatible local tools; use the existing official provisioning path unless a validated alternative is required. Never infer ABI compatibility from GCC major version alone.
4. Implement focused changes; trace native exit codes, paths, cache locking, temporary resource ownership, integrity, cleanup and publishing. Avoid broad catch-and-continue workarounds.
5. Add or describe executable regression checks for the actual fault and negative cases. Run authorized checks and report exact outcomes and limitations. Do not equate successful compilation with a usable playback distribution.
6. Update README and skill references if their contracts actually change. Keep agent skill copies identical. Deliver only the requested changes and identify obsolete paths to remove; do not mutate Git history or remote state.

## Dependency recovery

Public file transfers can switch from `curl.exe` to foreground BITS and then `Invoke-WebRequest` on recoverable network or HTTP errors. Cancellation and failed integrity checks do not authorize installation.

Reuse working Git or cached MinGit first. If the GitHub API is unavailable, read MinGit metadata from Scoop Main and verify the official GitHub archive. If portable acquisition is unavailable, install Git for Windows via WinGet.

For uv, try the GitHub ZIP and then the SHA-256 verified PyPI wheel before WinGet. For Python 3.12, try the private uv runtime and then the SHA-512 verified NuGet package before WinGet. Keep aqtinstall in its isolated environment.

When a package requires WinGet, the script checks the client, tries to register App Installer, then uses `Microsoft.WinGet.Client` to install or repair WinGet and verifies it again. This may install the NuGet provider and the module from PowerShell Gallery for the current user. `-NoInstall` blocks these changes. Windows policies or missing AppX components can prevent setup.

Run `tests/Test-Fallbacks.ps1` offline and test setup on a disposable Windows VM.

## Windows menus and publication

Check target-independent workspace paths before the menu. Use `Read-BuildSelection` and `Read-MenuChoice` for line input with Enter, no default, `[0] Exit` and a blank line after each response. Keep configuration labels aligned. Format displayed counts with regional N0 and fractional measurements with N1. Preserve exact versions, hashes, native tool output and machine input.

Use `Get-BuildOutputPath` for Windows publication folders. The invariant local format is `yyyy∕MM∕dd HH∶mm∶ss` with U+2215 and U+2236. Use the first free name, adding ` (2)` only on collision, then ` (3)` and so on. Never overwrite previous results or include build options, random IDs or milliseconds in the folder name. Keep private staging names unique. Run `tests/Test-Consistency.ps1` and the project-specific publication tests.

Always publish Portable and Standard in their own named subdirectories, including single-edition builds. Publish both together only after both pass validation.


## Cross-project consistency

Keep each script self-contained. Run `tests/Test-Consistency.ps1` locally and add `-CompareSiblings` when all six projects share a parent. Update matching functions and their callers together. Use `.staging-` for publication, `.work-` for source snapshots, `.kit-` for extracted tools and `.dl-*.part` for transfers. Keep temporary names private. Clean up only owned paths and never follow directory links.
Lock the toolchain and source before modifying them. Validate a new checkout under `.clone-` before moving it into place. Only update a clean checkout by fast-forward.
