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
