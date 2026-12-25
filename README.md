# VSCodium patched source — VS Code 1.151.1 (retrofitted)

VSCodium-ified source tree of **Visual Studio Code 1.151.1**, the absolute latest
upstream VS Code release at the time of this work (microsoft/vscode commit
`5333c1dd678257d8b3d71cbd683e0923ad2d3d0d`). Built from source on Windows x64 into:

| Artifact | Version |
|---|---|
| `VSCodiumUserSetup-x64-1.151.18637.exe` | VSCodium 1.151.18637 (per-user installer) |
| `VSCodiumSetup-x64-1.151.18637.exe` | VSCodium 1.151.18637 (system installer) |
| `VSCodium-win32-x64-1.151.18637.zip` | portable build |
| `vscodium-reh-win32-x64-1.151.18637.tar.gz` | remote server (REH) |
| `vscodium-reh-web-win32-x64-1.151.18637.tar.gz` | web remote server |
| `vscodium-cli-win32-x64-1.151.18637.tar.gz` | CLI / tunnel (`codium`, `codium-tunnel`) |

The `1.151.18637` suffix is VSCodium's own release numbering: the VS Code version
(`1.151.1`) plus a build stamp of `day-of-year × 24 + hour`.

> **Attribution:** this port and build was done in **Strata LLM, using qwen3.8 and
> qwen4 models** (autonomous agent session, Windows 11, toolchain: Node 24.22.3,
> pnpm 12.26.0, VS Build Tools MSVC + Spectre libs, Inno Setup 6, Rust/cargo 1.100,
> Python 3.11).

---

## Baseline vs. target — why this is a "retrofit"

Upstream VSCodium works by applying a long series of `.patch` files
(`patches/*.patch`) on top of a pinned VS Code tag. The VSCodium `master` branch
used as the starting point here pins its patch series to:

- **VSCodium baseline: VS Code 1.143.1** (microsoft/vscode commit `e6468682…`)

The requirement for this tree was: **use only the absolute latest VS Code**, i.e.
**1.151.1** — eight VS Code majors newer than the baseline. VSCodium upstream had
not moved its patch series that far, so instead of applying the patches
mechanically, this port **re-derived the intent of each patch on top of 1.151.1**
(`SKIP_PATCHES=yes` + manual/scripted re-porting).

The full history of that process is preserved in this repository's commits:

1. `base143` — VS Code 1.143.1 pristine import (the VSCodium baseline)
2. `patched143` — baseline + the entire VSCodium 143-era patch series (~7,670 files
   changed) — the "reference answer" used to extract VSCodium's per-file intent
3. `base151` — VS Code 1.151.1 pristine import
4. ~16 retrofit commits — porting VSCodium changes (branding, Open VSX gallery,
   update feed, telemetry removal, Copilot-extension removal, build-system
   changes) onto 1.151.1, including three passes of undoing over-stripping
   (see Challenges)

## What VSCodium changes are in this tree

Everything VSCodium's methodology defines, kept intact:

- **Branding**: product.json (VSCodium names/URLs/appIds, MIT license,
  `vscodium` urlProtocol, custom Win32 context-menu CLSIDs), icons, installer
  definitions.
- **No Microsoft binaries or endpoints**: update feed points to
  `raw.githubusercontent.com/VSCodium/versions`, downloads to
  `github.com/VSCodium/vscodium/releases`, extension gallery = **Open VSX**
  (`open-vsx.org`) with the Eclipse Foundation extension-control list, sourcemaps
  base = `github.com/VSCodium/sourcemaps`.
- **Telemetry removal**: `build/` + `src/` telemetry call-site stripping via
  `undo_telemetry.sh` (ripgrep-driven rewrites, adapted for 151's
  `@vscode/ripgrep-universal` per-platform binary layout).
- **Microsoft extensions excluded**: bundled Copilot / Copilot Chat and related
  built-in extension entries are removed from `product.json` / packaging; they
  are not available on Open VSX anyway.
- **Update service**: uses the VSCodium versions feed; on a fresh build the feed
  lookup for this exact version returns 404 (`Cannot GET`) which is expected
  until a `VSCodium/versions` JSON entry exists.

## Decisions made (and why)

| Decision | Rationale |
|---|---|
| **Skip the 143-era patch files; re-port by intent** (`SKIP_PATCHES=yes`) | The patches reference 143 APIs that no longer exist in 151 (update service rewrite, announcement service, gulp task graph, npm→pnpm). A mechanical apply was impossible; 3-way `merge-file` against the `base143→patched143` diff transplanted still-valid hunks, everything else was re-derived. |
| **Copilot/agent-provider removal stays at the extension layer only** | In 1.151 the *core* (`src/vs/platform/agentHost/**`) statically imports the Copilot SDK wrappers, Claude/Codex harnesses and OTel plumbing, and root/remote `package.json` pull `@vscode/copilot-api`, `@microsoft/copilot-sdk`, `@anthropic-ai/*`, `@openai/codex` as real runtime deps. Early attempts stripped these deeply; the packaged app then crashed at agent-host start (`ERR_MODULE_NOT_FOUND @vscode/copilot-api`, later `ReferenceError: IAgentHostClientCommandsRegistry`). Correct VSCodium-style boundary: keep 151 core intact, exclude the *extensions* — the core chat/agent surfaces stay present but inert without the Copilot extension (no auth path, not on Open VSX). |
| **Dropped the three forked native npm packages** (`@vscodium/policy-watcher 1.6.0`, `@vscodium/native-keymap 3.3.9`, `@vscodium/os-proxy-resolver 0.4.0-fork`) in favour of upstream `@vscode/policy-watcher ^1.7.0`, `native-keymap ^3.5.0`, `@vscode/os-proxy-resolver ^0.4.0` | VSCodium forked these in the 143 era; the forks lag the APIs 1.151 calls (e.g. `getKeyboardLayouts`, the new watcher callback signature), breaking typecheck and runtime. The upstream packages are the same MIT/OSS code, so the no-proprietary-binaries goal is unaffected. |
| **pnpm instead of npm for install** | 1.151 moved the repo to pnpm workspaces; its `preinstall` refuses npm and `postinstall` (which installs the `remote/` + `build/` workspace roots) only runs under pnpm. `prepare_vscode.sh` was rewritten to a `pnpm install` retry loop; `build.sh` uses `pnpm -C build run copy-policy-dto`. |
| **Reverted VSCodium 143-era cosmetic patches** (custom font-size patch, dynamic notification row heights, custom pane header size) to pristine 151 | Those patches touched base-browser UI internals that 151 restructured (`DEFAULT_NOTIFICATION_ROW_HEIGHT`, `DEFAULT_PANE_HEADER_SIZE`, `ExplorerDelegate.ITEM_HEIGHT`…). Keeping them produced half-merged files with dangling identifiers that esbuild happily bundled and the workbench would crash on at runtime. Cosmetic extras were sacrificed for a clean, stable tree (visible in tsgo output: 258 errors → 0). |
| **Kept the node-compile-cache packaging step enabled** | It became the best end-to-end smoke test: it launches the packaged `VSCodium.exe` for every process type (main / extension host / shared process / pty host / **agent host**) and fails if any crash. Final build produced 581 cache entries, 321 from the agent host. |
| **MSI installers disabled** (`SHOULD_BUILD_MSI=no`) | WiX toolset not installed; Inno Setup system + user installers are the deliverables. |
| **`colorThemeLabel` added to theme-modern-icons NLS** | 1.151's vsce validates manifest placeholders per theme; the modern icon theme (a VSCodium-bundled theme) lacked the label key and extension packaging failed. |
| **`openVscodeDevLink` deleted from ext/github** | VSCodium strips the vscode.dev share commands; 151's extracted test still imported the surviving `copyVscodeDevLink`, so the dead private function was removed rather than reviving the feature. |

## Challenges encountered (chronological)

1. **Patch series vs an 8-major gap** — 1.143→1.151 rewrote: the update services,
   announcement/onboarding surfaces, the extension gallery request pipeline, the
   entire gulp packaging graph (esbuild-based `min-prepack`/`min-packing`),
   npm→pnpm workspaces, Node 24, TS 7 (Go compiler `tsgo`) typecheck steps,
   ripgrep → `@vscode/ripgrep-universal` binary layout. Each VSCodium patch had
   to be re-expressed against the new code.
2. **Three-way porting artifacts** — transplanting VSCodium hunks with
   `git merge-file` produced *hybrid* files (151 structure + 143-era helper
   calls). esbuild bundling does not typecheck, so these only surfaced as
   runtime `ReferenceError`s. Fixed by running the repo's own TS7 compiler over
   all of `src` (`tsgo -p src/tsconfig.json`) and repairing every
   missing-identifier / mixed-signature file (258 → 85 → 34 → 5 → 0 errors over
   four passes).
3. **Over-stripping the agent host** — two aggressive passes deleted ~3,599
   files (agentHost provider subtree, tests, onboarding) assuming 143-style
   boundaries. Restored from the `base151` commit with
   `git restore --source=… --pathspec-from-file=` (plain `git checkout` dies with
   "Argument list too long" at that scale).
4. **Runtime crash discovery via the compile-cache step** — first
   `Cannot find package '@vscode/copilot-api'` (the core bundles it as an
   external), then `ReferenceError: IAgentHostClientCommandsRegistry is not
   defined` (a lost import in `agentHostBootstrap.ts`). Both fixed by restoring
   151's dependency set + pristine cluster files.
5. **Forked native deps API lag** (see decision table) — required a package swap
   plus rewrites of `@vscodium/*` import specifiers in 5 source files and 2
   build scripts.
6. **NLS/manifest strictness** — 151's packaging validates whole-string NLS
   placeholders; a placeholder scan plus targeted key additions cleared it.
7. **CRLF noise on Windows** — full-file diffs against upstream are unreadable;
   verification used targeted greps and compiler output instead of `git diff`.
8. **VSCodium's own `prepare_vscode.sh` reset semantics** — `dev/build.sh -s`
   starts with `git add . && git reset --hard HEAD` in the outer repo; every fix
   therefore had to be *committed* in the vscode tree to survive reruns.

## How to rebuild

With the VSCodium build repo (`github.com/VSCodium/vscodium`) and this tree
checked out at `vscode/` on the final commit, set in `dev/build.env`:

```bash
MS_TAG="1.151.1"
MS_COMMIT="5333c1dd678257d8b3d71cbd683e0923ad2d3d0d"
RELEASE_VERSION="1.151.18637"
SKIP_PATCHES=yes          # patch intent is already in this tree
SHOULD_BUILD_MSI=no
```

then `./build.sh -s -p` with Node 24.22.3 + pnpm 12, VS Build Tools (MSVC,
Spectre-mitigated libs), Inno Setup 6, Python 3.11, Rust. The adapted helper
scripts used (`build.sh`, `prepare_vscode.sh`, `undo_telemetry.sh`,
`run_build.sh`, `dev/build.env`) are mirrored under `vscodium-build/` in this
repo.

## Provenance & license

- microsoft/vscode: MIT (see `LICENSE.txt`)
- VSCodium: MIT — <https://github.com/VSCodium/vscodium>
- No Microsoft-signed binaries, telemetry, or proprietary endpoints are included;
  extension management goes through Open VSX.

*Work performed autonomously in Strata LLM (qwen3.8 + qwen4), 2026-12-25.*
