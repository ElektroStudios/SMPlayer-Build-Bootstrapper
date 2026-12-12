# Lessons and regression boundaries

## User-reported failures and corresponding current code

The prior Windows logs and the supplied script establish the following history. The presence of a fix is not proof of successful end-to-end testing.

### WinGet uv extraction failure

Python installation and source cloning succeeded, but WinGet downloading `astral-sh.uv` reported that the archive could not be extracted, after installer hash validation. Exit `-1978335140` / `0x8A15005C` identifies `APPINSTALLER_CLI_ERROR_EXTRACT_ARCHIVE_FAILED`. The underlying extraction cause was not established. The script now handles that specific condition with the official PyPI wheel in an isolated temporary environment. Keep the exact fallback boundary; do not replace it with unrestricted catch-and-install or disable integrity checks. Verify that aqtinstall still uses uv for its normal environment.

### Qt platform plugin discovery

The user reached `Compiling simple_web_server.exe` and `Preparing application distribution`, then windeployqt returned exit 1 with `Unable to find the platform plugin.` stdout/stderr were interleaved. The script already required `plugins/platforms/qwindows.dll`; existence alone did not establish discovery. The underlying cause was not definitively reproduced. Current code checks qmake paths, captures deployment diagnostics and provides explicit deployment for unexpected paths or the exact plugin error. It validates static x64 PE imports in the manual fallback and writes app-local `qt.conf`. Do not reintroduce a fatal dependency on the failing discovery path or ignore unrelated errors. Re-run real Windows deployment tests when changing this flow.

## Static review boundaries, not reported runtime defects

- The baseline supports fixed compatible Qt/MinGW cache identities, not arbitrary preinstalled kits. It validates GCC version/target and required files, but does not independently probe all Binutils components or ABI dimensions. Dynamic resolution, stronger provenance manifests and richer validation require focused implementation and tests, not documentation claims.
- Toolchain staging currently checks required files before moves; additional version/ABI checks occur after placement. Review pre-publication validation and recovery of partial caches when changing provisioning. Do not claim transactional publication of an entire kit pair without implementing it.
- Lexical path containment is not a complete reparse-point security proof. Review physical path/ownership boundaries when changing destructive paths.
- The fallback's static imports do not capture all runtime-loaded modules. Git working-tree status comparison is not byte-for-byte verification of every source file. Do not claim full runtime or source integrity on these checks alone.

Keep historical failures and verified changes separate from hypotheses. When new regressions arise, record reproduction, actual root cause if established, correction and test evidence. Do not copy obsolete instructions from unrelated projects or make transient error logs permanent policy unless they express a durable invariant.

## Windows path regression checks

Shorten temporary build, Python environment and aqt paths. Check required Qt and MinGW staging paths before downloading the kits. Spaces are supported in source and toolchain paths. Keep the existing printable ASCII and shell character restrictions. Choose a short `-BaseDir` to leave room for nested Qt headers. Exercise `tests/Test-Layout.ps1` at the 259/260 file and 247/248 directory boundaries. Keep staging under the selected parent and preserve the complete random GUID in its compact representation.
