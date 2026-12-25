#!/usr/bin/env bash
# VSCodium 1.151.1 build: the vscode tree is pre-ported (branch vsc151-build),
# so patches/actions are skipped; deps use pnpm (VS Code 1.151 switched from npm).
# Run from Git Bash with the build PATH prefix (node24, tools\bin, python, cargo, Inno).
set -o pipefail

export SKIP_PATCHES="yes"
# Skip WiX/MSI packaging (we want the Inno Setup .exe installers)
export SHOULD_BUILD_MSI="no"
export SHOULD_BUILD_MSI_NOUP="no"

cd /d/vscodium_build/name_using_latest_vscode/vscodium || exit 1

./dev/build.sh -s -p 2>&1 | tee /d/vscodium_build/name_using_latest_vscode/build.log
exit ${PIPESTATUS[0]}
