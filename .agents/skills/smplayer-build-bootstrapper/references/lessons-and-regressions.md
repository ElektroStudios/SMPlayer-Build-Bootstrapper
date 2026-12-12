# Lessons and regression boundaries

## User-reported failures and corresponding current code

The prior Windows logs and the supplied script establish the following history. The presence of a fix is not proof of successful end-to-end testing.

### WinGet uv extraction failure

WinGet previously failed to extract uv (0x8A15005C). The bootstrapper now uses the verified portable release ZIP directly. Do not retry failed integrity checks with another installation channel.

### Qt platform plugin discovery

The user reached `Compiling simple_web_server.exe` and `Preparing application distribution`, then windeployqt returned exit 1 with `Unable to find the platform plugin.` stdout/stderr were interleaved. The script already required `plugins/platforms/qwindows.dll`; existence alone did not establish discovery. The underlying cause was not definitively reproduced. Current code checks qmake paths, captures deployment diagnostics and provides explicit deployment for unexpected paths or the exact plugin error. It validates static x64 PE imports in the manual fallback and writes app-local `qt.conf`. Do not reintroduce a fatal dependency on the failing discovery path or ignore unrelated errors. Re-run real Windows deployment tests when changing this flow.

## Static review boundaries, not reported runtime defects

- The baseline supports fixed compatible Qt/MinGW cache identities, not arbitrary preinstalled kits. It validates GCC version/target and required files, but does not independently probe all Binutils components or ABI dimensions. Dynamic resolution, stronger provenance manifests and richer validation require focused implementation and tests, not documentation claims.
- Toolchain staging currently checks required files before moves; additional version/ABI checks occur after placement. Review pre-publication validation and recovery of partial caches when changing provisioning. Do not claim transactional publication of an entire kit pair without implementing it.
- Lexical path containment is not a complete reparse-point security proof. Review physical path/ownership boundaries when changing destructive paths.
- The fallback's static imports do not capture all runtime-loaded modules. Git working-tree status comparison is not byte-for-byte verification of every source file. Do not claim full runtime or source integrity on these checks alone.

Keep historical failures and verified changes separate from hypotheses. When new regressions arise, record reproduction, actual root cause if established, correction and test evidence. Do not copy obsolete instructions from unrelated projects or make transient error logs permanent policy unless they express a durable invariant.

## Windows path regression checks

Shorten temporary build, Python environment and aqt paths. Check required Qt and MinGW staging paths before downloading the kits. Spaces are supported in source and toolchain paths. Keep the existing printable ASCII and shell character restrictions. Choose a short `-BaseDir` to leave room for nested Qt headers. Exercise `tests/Test-Layout.ps1` at the 259/260 file and 247/248 directory boundaries. Keep staging under the selected parent and use a 12-digit random hexadecimal suffix with collision checks.

## Compact paths and cache reuse

New cache names for MinGit and uv archives use 16 hexadecimal digits of the digest. The bootstrapper checks the full digest and can reuse existing files with longer names. Run `tests/Test-Layout.ps1` for legacy cache reuse and path limits. Qt generator commands use the selected tool names on the build process PATH when the Qt directory contains spaces or parentheses.
