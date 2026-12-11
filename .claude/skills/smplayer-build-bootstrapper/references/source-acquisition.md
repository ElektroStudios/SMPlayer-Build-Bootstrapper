# Source acquisition and revision handling

## Two supported modes

- Validate source entry points (`src/smplayer.pro`, `src/version.cpp`, `webserver`, `src/translations` in current code). Prefer explicit `-RepoDir`; otherwise a complete checkout at `$PSScriptRoot` selects existing-checkout mode. An incomplete in-tree source must fail rather than silently become a nested clone. A new standalone checkout is a `smplayer` child beside the script.
- Standalone acquisition uses the official HTTPS origin, `master`, full Git history and recursive submodules; stage privately then move into the expected destination. Preserve the revision-count semantics, do not introduce shallow clones as a performance shortcut. Validate origin, root, branch and entry points before reusing a standalone checkout.
- `-UpdateSource` is explicit and applies only to the standalone clone. Check clean working tree including untracked files, fetch official master, verify ancestry, fast-forward only and update submodules. Never reset, switch branch, stash, clean or discard divergent commits. Revalidate assumptions after changes to remote/branch handling; no silent recovery by deleting or recloning.
- Existing checkout mode builds the user-selected revision as-is, including other branches and forks; do not fetch, pull, switch or reset it. Source archives can build with revision `0` and unknown commit, with a warning. A Git checkout needs its actual commit/revision; do not treat Git command failures as an archive.
- The generated revision header belongs in the temporary build directory. Never overwrite upstream `src/svn_revision.h`; verify include precedence when changing qmake or header generation. Compare before/after Git status without discarding changes; report any unexpected modification. Preserve source files outside Git as well.

## Upstream evidence for dependency changes

Inspect the exact source revision's `src/smplayer.pro`, `compile_windows2.cmd`, `compile_windows.cmd`, build workflows and related configuration, and follow referenced files where relevant. These are evidence, not scripts to execute blindly. The inspected upstream Windows scripts discover GCC target and Qt paths/version, and use qmake and mingw32-make; they do not declare explicit minimum GCC/Binutils versions. The `.pro` file conditionally selects Qt modules/features. Do not invent a minimum version from these probes or from an example command. See the toolchain reference for compatible kit selection and future dynamic parsing.
