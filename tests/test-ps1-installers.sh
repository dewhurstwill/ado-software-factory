#!/usr/bin/env bash
# Offline checks for the PowerShell installers (get.ps1, install.ps1). Needs no
# PowerShell: the real runs are in tests/test-installers.ps1 (cross-platform.yml,
# job "installers (windows / ...)"). This suite keeps the two files honest on every OS:
#   - they exist and are pure ASCII (Windows PowerShell 5.1 reads BOM-less UTF-8 as ANSI)
#   - no syntax newer than 5.1
#   - every install.sh / get.sh option has a parameter, so a new bash flag fails here
#   - the Git Bash finder is one block, identical in both files
#   - nothing calls exit at top level (it would close the caller's shell under iex)
#   - the README documents both commands, RELEASING.md lists the new required checks
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "FAIL: $1" >&2; exit 1; }

for f in get.ps1 install.ps1 tests/test-installers.ps1; do
  [ -f "$f" ] || fail "$f is missing"
  if LC_ALL=C grep -n -E '[^ -~'"$(printf '\t')"']' "$f" | head -3 | grep -q .; then
    fail "$f is not pure ASCII (a Windows PowerShell 5.1 parse hazard): $(LC_ALL=C grep -n -E '[^ -~'"$(printf '\t')"']' "$f" | head -3)"
  fi
  if grep -q "$(printf '\r')" "$f"; then fail "$f has CRLF line endings; .gitattributes says LF"; fi
done

# Nothing newer than Windows PowerShell 5.1.
for f in get.ps1 install.ps1 tests/test-installers.ps1; do
  if grep -n -E '\?\?|\?\.|&&|\|\||-Parallel|-ThrottleLimit' "$f" | grep -v '^[0-9]*:[[:space:]]*#' | grep -q .; then
    fail "$f uses syntax newer than PowerShell 5.1: $(grep -n -E '\?\?|\?\.|&&|\|\||-Parallel' "$f" | head -3)"
  fi
done

# No top-level exit (it would close the user's shell when run through iex).
if grep -n -E '^exit( |$)' get.ps1 | grep -q .; then fail "get.ps1 calls exit at top level"; fi

# kebab-case option -> PascalCase PowerShell parameter.
param_for() { echo "$1" | sed -E 's/^--//' | awk -F- '{ for (i = 1; i <= NF; i++) printf "%s%s", toupper(substr($i,1,1)), substr($i,2); print "" }'; }
# Long options a script's argument parser handles (case patterns such as `--no-hooks)`).
options_of() {
  grep -oE '^[[:space:]]*(-[a-z]\|)?--[a-z][a-z-]*(=\*)?[)|]' "$1" | grep -oE -- '--[a-z][a-z-]*' | sort -u | grep -v -x -e '--help'
}

install_opts=$(options_of install.sh)
get_opts=$(options_of get.sh)
[ -n "$install_opts" ] || fail "could not read the options of install.sh"
[ -n "$get_opts" ] || fail "could not read the options of get.sh"

for o in $install_opts; do
  p=$(param_for "$o")
  grep -q -E "^[[:space:]]*(\[switch\]|\[string\[\]\]|\[string\])\\\$$p\b" install.ps1 \
    || fail "install.sh option $o has no -$p parameter in install.ps1"
done
for o in $(printf '%s\n%s\n' "$install_opts" "$get_opts" | sort -u); do
  p=$(param_for "$o")
  # the param block of get.ps1 is the first one, before the shared block
  sed -n '1,/^# BEGIN shared block/p' get.ps1 | grep -q -E "^[[:space:]]*(\[switch\]|\[string\[\]\]|\[string\])\\\$$p\b" \
    || fail "option $o (install.sh or get.sh) has no -$p parameter in get.ps1"
done

# Environment variables get.sh documents, plus the ones for the options only install.sh knows.
for v in SUPER_BOARD_REF SUPER_BOARD_REPO SUPER_BOARD_TARBALL SUPER_BOARD_TARGET SUPER_BOARD_PROTECT_MAIN \
         SUPER_BOARD_NO_HOOKS SUPER_BOARD_HOSTS SUPER_BOARD_NO_HELPER_SKILLS SUPER_BOARD_GET_SH; do
  grep -q "$v" get.ps1 || fail "get.ps1 does not read $v"
done
for v in $(grep -oE 'SUPER_BOARD_[A-Z_]+' get.sh | sort -u | grep -v -e QUIET_NEXT); do
  grep -q "$v" get.ps1 || fail "get.sh reads $v but get.ps1 does not"
done

# The Git Bash finder, checks and runner are one block, identical in both files.
block() { sed -n '/^# BEGIN shared block/,/^# END shared block/p' "$1"; }
[ -n "$(block get.ps1)" ] || fail "get.ps1 has no shared block"
[ "$(block get.ps1)" = "$(block install.ps1)" ] || fail "the shared block differs between get.ps1 and install.ps1"

# The finder keeps its promises.
for needle in CLAUDE_CODE_GIT_BASH_PATH 'git.exe' 'HKLM:\\SOFTWARE\\GitForWindows' 'HKCU:\\SOFTWARE\\GitForWindows' \
              'echo ok' 'system32' 'winget install --id Git.Git -e' 'winget install --id Python.Python.3.12 -e' \
              'winget install --id jqlang.jq -e' 'winget install --id OpenJS.NodeJS.LTS -e' 'winget install --id GitHub.cli -e' \
              'CLAUDE_CODE_USE_POWERSHELL_TOOL' 'Tls12'; do
  grep -q -- "$needle" get.ps1 || fail "get.ps1 is missing: $needle"
done
grep -q 'sys.version_info >= (3,9)' get.ps1 || fail "the python3 check is missing"

# Documentation and CI.
grep -q 'get.ps1 | iex' README.md || fail "README does not document the irm | iex one-liner"
grep -q 'ExecutionPolicy Bypass' README.md || fail "README does not document the execution-policy bypass"
grep -q 'install.ps1' README.md || fail "README does not mention install.ps1"
grep -q 'Create((irm' README.md || fail "README does not document the parameter form of get.ps1"
grep -q 'ExecutionPolicy Bypass' get.ps1 && grep -q 'ExecutionPolicy Bypass' install.ps1 || fail "the .ps1 headers do not document the execution-policy bypass"
grep -q 'installers-windows\|installers (windows' .github/workflows/cross-platform.yml || fail "cross-platform.yml has no installers job"
grep -q 'installers (windows / powershell)' RELEASING.md && grep -q 'installers (windows / pwsh)' RELEASING.md \
  || fail "RELEASING.md does not list both installers checks"
grep -q '\*\.ps1 text eol=lf' .gitattributes || fail ".gitattributes does not set LF for *.ps1"

echo "PASS: test-ps1-installers.sh"
