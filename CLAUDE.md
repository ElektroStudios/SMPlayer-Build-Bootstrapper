# Claude Instructions

Claude Code reads this file automatically. Shared repository instructions:

@AGENTS.md

## Project skills

Use the mandatory project skill specified in `AGENTS.md`.
Prefer `.claude/skills/smplayer-build-bootstrapper/SKILL.md`.
If unavailable, fall back to `.agents/skills/smplayer-build-bootstrapper/SKILL.md`.
Never load both copies of the same skill simultaneously. Resolve references relative to the selected skill directory. Read all mandatory and relevant task references before making changes.

If a required instruction is unavailable, report the limitation explicitly. Never invent its contents or claim compliance with unread instructions.

## Repository layout

Maintain the standalone entry point at `src/smplayer_build_bootstrapper.ps1`. Keep `tests/` at the root and run the PowerShell tests from there. Preserve the existing source, cache and output locations when changing script paths.
