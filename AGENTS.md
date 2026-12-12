# SMPlayer Build Bootstrapper

## Mandatory project skill

Use `smplayer-build-bootstrapper` for every repository task, including implementation, review, defect investigation, testing, refactoring, documentation and release preparation.

Select exactly one local copy:
- OpenAI Codex and compatible agents: `.agents/skills/smplayer-build-bootstrapper/SKILL.md`.
- Claude Code: `.claude/skills/smplayer-build-bootstrapper/SKILL.md`.
- Other agents: use native discovery or the `.agents/skills/` copy.

If the preferred copy is unavailable, use the identical alternative. Never load both copies. Resolve references relative to the selected skill. Explicitly report inaccessible instructions; do not claim compliance with unread material.

## Non-negotiable requirements

- Read the skill and its mandatory references in full, then the task-specific references. Inspect the current script and README before relying on any baseline. Explicit user instructions and verified contracts take precedence over general defaults.
- Maintain a self-contained, interactive PowerShell bootstrapper for x64 Windows with Windows PowerShell 5.1 support. Keep the existing standalone and existing-checkout modes, command-line contracts, and distinct source, toolchain and output roots. Do not require PowerShell 7 or introduce unrelated project systems.
- Treat a prebuilt Qt kit and its compiler, Binutils, architecture, ABI and runtime as a compatibility unit. Derive upstream requirements only from verified declarations; do not invent GCC/Binutils constraints or select the latest compiler merely because it is available. Preserve the supported kit until a replacement is justified and validated. Prioritize verified compatible installed tools and reusable managed caches over all new downloads; do not install or upgrade tools unnecessarily.
- Use official, verified dependency sources; preserve package integrity checks and policy failures. WinLibs is not a current dependency. Any future WinLibs resolver must automatically select compatible assets only within an explicitly supported alternative-toolchain design, verify the exact GitHub release asset SHA-256 before extraction, probe real GCC and Binutils versions, and use validated identity-derived cache names. Never assume that WinLibs is compatible with the current Qt kit.
- Preserve source revisions and local changes, existing caches, previous builds and unrelated files. No forced resets, upgrades, broad recursive deletion or arbitrary PATH-based DLL resolution. Use operation-owned staging and publish validated results without overwriting existing ones.
- Require an explicit target. Never interpret Enter or invalid input as a choice or consent. Preserve the 1 Portable, 2 Standard, 3 Both and 0 Exit menu. Honor explicit legacy `-Portable` values and reject conflicting selectors. Publish Both together only after validating each edition.
- Keep `-NoInstall`, `-UpdateSource`, `-AssumeYes` and `-NoPause` meaningful. Apply `-NoInstall` to all future dependency installers, including optional UPX if ever explicitly introduced; do not add UPX by default. Preserve console spacing, aligned configuration fields and readable native output. Provision only necessary dependencies after confirmation; preserve the exact uv and Qt deployment fallback boundaries unless intentionally redesigning and testing them.
- Report errors, return meaningful exit codes, restore process-scoped environment changes and dispose owned resources. Distinguish mandatory failures from documented optional features.
- Do not claim a working Windows build or playback test on the basis of static analysis. Preserve unrelated work and keep documentation consistent with behavior.
- Do not commit, push, tag, publish, release or change version without explicit authorization. Deliver changed files in a ZIP when requested; both technical skill copies must remain byte-identical.

## Repository layout

Maintain the standalone entry point at `src/smplayer_build_bootstrapper.ps1`. Keep `tests/` at the root and run the PowerShell tests from there. Resolve standalone defaults beside the script, including when it lives in `src/`. Keep existing checkout behavior and explicit overrides.
