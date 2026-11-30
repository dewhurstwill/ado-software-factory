# Tests install.ps1 and get.ps1 on Windows, in Windows PowerShell 5.1 and PowerShell 7.
# Plain PowerShell: no Pester, no modules. Run from anywhere:
#   powershell -ExecutionPolicy Bypass -File tests\test-installers.ps1
#   pwsh -File tests/test-installers.ps1
# Prints PASS or FAIL per check and exits non-zero when any check failed. Needs Git for
# Windows with python3, jq and node reachable inside Git Bash (as the installers do).
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
$installPs1 = [IO.Path]::Combine($root, 'install.ps1')
$getPs1 = [IO.Path]::Combine($root, 'get.ps1')
$psExe = (Get-Process -Id $PID).Path
$work = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'sb ps1 test ' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Path $work -Force
$script:failures = 0
$script:count = 0
$allSkills = @('super-board', 'super-build', 'super-qa', 'super-review', 'super-collect', 'ui-refine-loop', 'visual', 'git-sync', 'pr-security-review')

function Check {
  param([string]$Name, [bool]$Condition, [string]$Detail)
  $script:count++
  if ($Condition) {
    Write-Host "PASS: $Name"
  } else {
    $script:failures++
    Write-Host "FAIL: $Name"
    if ($Detail) { Write-Host ('      ' + (($Detail -split "`n") -join "`n      ")) }
  }
}

function New-Project {
  param([string]$Name)
  $p = [IO.Path]::Combine($work, $Name)
  $null = New-Item -ItemType Directory -Path $p -Force
  $null = & git init -q $p 2>&1
  return $p
}

# Runs a .ps1 file in a fresh PowerShell of the same edition, the documented way.
function Invoke-Script {
  param([string]$Script, [string[]]$ScriptArgs)
  $out = & $psExe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $Script @ScriptArgs 2>&1 | Out-String
  return [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
}

# Runs PowerShell code in a fresh session, as a user typing at a prompt would.
function Invoke-Session {
  param([string]$Code)
  # No progress output: it would arrive as CLIXML on stderr and confuse the capture.
  $b64 = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes("`$ProgressPreference = 'SilentlyContinue'`n" + $Code))
  $out = & $psExe -NoProfile -NonInteractive -InputFormat None -ExecutionPolicy Bypass -OutputFormat Text -EncodedCommand $b64 2>&1 | Out-String
  return [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
}

function Test-Basic {
  param([string]$Label, [string]$Proj)
  $ok = $true
  $missing = @()
  foreach ($s in $allSkills) {
    foreach ($base in @('.agents', '.claude')) {
      $f = [IO.Path]::Combine($Proj, $base, 'skills', $s, 'SKILL.md')
      if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { $missing += "$base/skills/$s/SKILL.md" }
    }
  }
  $installSh = Get-Content -LiteralPath ([IO.Path]::Combine($root, 'install.sh')) -Raw
  $m = [regex]::Match($installSh, '(?m)^SCRIPTS="([^"]*)"')
  $scripts = @($m.Groups[1].Value -split '\s+' | Where-Object { $_ })
  if ($scripts.Count -lt 20) { $missing += 'could not read SCRIPTS from install.sh' }
  foreach ($sc in $scripts) {
    foreach ($base in @('.agents', '.claude')) {
      if (-not (Test-Path -LiteralPath ([IO.Path]::Combine($Proj, $base, 'bin', $sc)) -PathType Leaf)) { $missing += "$base/bin/$sc" }
    }
  }
  foreach ($w in @('super-board-wave.js', 'ui-refine-loop.js')) {
    foreach ($base in @('.agents', '.claude')) {
      if (-not (Test-Path -LiteralPath ([IO.Path]::Combine($Proj, $base, 'workflows', $w)) -PathType Leaf)) { $missing += "$base/workflows/$w" }
    }
  }
  foreach ($h in @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($root, 'hooks')) -Filter '*.py')) {
    foreach ($base in @('.agents', '.claude')) {
      if (-not (Test-Path -LiteralPath ([IO.Path]::Combine($Proj, $base, 'hooks', $h.Name)) -PathType Leaf)) { $missing += "$base/hooks/$($h.Name)" }
    }
  }
  if (-not (Test-Path -LiteralPath ([IO.Path]::Combine($Proj, '.claude', 'settings.json')) -PathType Leaf)) { $missing += '.claude/settings.json' }
  Check "$Label : same files as test-install.sh's basic install" ($missing.Count -eq 0) ($missing -join "`n")
}

function Test-Untouched {
  param([string]$Label, [string]$Proj)
  $left = @(Get-ChildItem -LiteralPath $Proj -Force | Where-Object { $_.Name -ne '.git' })
  Check "$Label : nothing was written to the project" ($left.Count -eq 0) (($left | ForEach-Object { $_.Name }) -join ', ')
}

Write-Host "PowerShell $($PSVersionTable.PSVersion) ($psExe)"
Write-Host "work folder: $work"
Write-Host ''

# Git Bash, found the way the installers find it.
$found = Invoke-Script $installPs1 @('-PrintGitBash')
$bashPath = (($found.Out -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -Last 1)
if ($bashPath) { $bashPath = $bashPath.Trim() }
Check '-PrintGitBash finds Git Bash' (($found.Code -eq 0) -and $bashPath -and (Test-Path -LiteralPath $bashPath -PathType Leaf)) $found.Out
if ($found.Code -ne 0) {
  Write-Host 'Cannot continue without Git Bash.'
  exit 1
}

# (a) install.ps1 basic install, one path with a space, one without.
$p1 = New-Project 'proj one'
$r = Invoke-Script $installPs1 @($p1)
Check 'a: install.ps1 into a path with a space exits 0' ($r.Code -eq 0) $r.Out
Check 'a: the run printed the prerequisite list' (($r.Out -match '\[OK\]\s+Git for Windows') -and ($r.Out -match '\[OK\]\s+Python')) $r.Out
Test-Basic 'a: space path' $p1
Write-Host '--- one real prerequisite check output ---'
Write-Host $r.Out
Write-Host '------------------------------------------'

$p2 = New-Project 'proj2'
$r = Invoke-Script $installPs1 @($p2)
Check 'a: install.ps1 into a plain path exits 0' ($r.Code -eq 0) $r.Out
Test-Basic 'a: plain path' $p2

# (b) flag mapping.
$p3 = New-Project 'proj nohooks'
$r = Invoke-Script $installPs1 @('-NoHooks', '-SkipChecks', $p3)
Check 'b: -NoHooks exits 0' ($r.Code -eq 0) $r.Out
Check 'b: -NoHooks leaves settings.json unwritten' (-not (Test-Path -LiteralPath ([IO.Path]::Combine($p3, '.claude', 'settings.json')))) $r.Out
Check 'b: -NoHooks leaves hooks uninstalled' (-not (Test-Path -LiteralPath ([IO.Path]::Combine($p3, '.agents', 'hooks')))) $r.Out
Check 'b: -NoHooks still installs the skills' (Test-Path -LiteralPath ([IO.Path]::Combine($p3, '.claude', 'skills', 'super-board', 'SKILL.md'))) $r.Out

$p4 = New-Project 'proj hosts'
$r = Invoke-Script $installPs1 @('-Hosts', 'codex,opencode', '-ProtectMain', $p4)
Check 'b: -Hosts codex,opencode exits 0' ($r.Code -eq 0) $r.Out
Check 'b: -Hosts links .codex' (Test-Path -LiteralPath ([IO.Path]::Combine($p4, '.codex', 'skills', 'super-board', 'SKILL.md'))) $r.Out
Check 'b: -Hosts links .opencode' (Test-Path -LiteralPath ([IO.Path]::Combine($p4, '.opencode', 'skills', 'super-board', 'SKILL.md'))) $r.Out
$settings = ''
$sp = [IO.Path]::Combine($p4, '.claude', 'settings.json')
if (Test-Path -LiteralPath $sp) { $settings = Get-Content -LiteralPath $sp -Raw }
Check 'b: -ProtectMain wires the push guard' ($settings -match 'guard-protected-push') $settings

$p5 = New-Project 'proj badhost'
$r = Invoke-Script $installPs1 @('-Hosts', 'nonsense', '-SkipChecks', $p5)
Check 'b: an unknown host is refused' ($r.Code -ne 0) $r.Out
Test-Untouched 'b: unknown host' $p5

# (c) the prerequisite check fails cleanly.
$p6 = New-Project 'proj nogit'
$r = Invoke-Script $installPs1 @('-GitBash', ([IO.Path]::Combine($work, 'nowhere', 'bash.exe')), $p6)
Check 'c: a missing -GitBash exits non-zero' ($r.Code -ne 0) $r.Out
Check 'c: the Git fix command is printed' ($r.Out -match '\[MISSING\]\s+Git for Windows') $r.Out
Test-Untouched 'c: missing Git Bash' $p6

$p7 = New-Project 'proj nopython'
$savedPath = $env:PATH
$env:PATH = $env:SystemRoot + '\System32;' + $env:SystemRoot
$r = Invoke-Script $installPs1 @('-GitBash', $bashPath, $p7)
$env:PATH = $savedPath
Check 'c: no python3 on PATH exits non-zero' ($r.Code -ne 0) $r.Out
Check 'c: python3 is reported MISSING with the winget command' (($r.Out -match '\[MISSING\]\s+Python') -and ($r.Out -match 'winget install --id Python\.Python\.3\.12 -e')) $r.Out
Check 'c: the other fixes are printed too' (($r.Out -match 'winget install --id jqlang\.jq -e') -and ($r.Out -match 'winget install --id OpenJS\.NodeJS\.LTS -e')) $r.Out
Test-Untouched 'c: no python3' $p7

# (d) the WSL launcher is never chosen.
$wsl = [IO.Path]::Combine($env:SystemRoot, 'System32', 'bash.exe')
Write-Host "info: System32\bash.exe exists here: $(Test-Path -LiteralPath $wsl)"
$env:PATH = ($env:SystemRoot + '\System32;' + $savedPath)
$r = Invoke-Script $installPs1 @('-PrintGitBash')
$env:PATH = $savedPath
$chosen = (($r.Out -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -Last 1)
Check 'd: with System32 first on PATH, Git Bash is still chosen' (($r.Code -eq 0) -and ($chosen -match 'bash\.exe$') -and ($chosen -notmatch '(?i)\\(system32|syswow64|sysnative|windowsapps)\\')) $r.Out
$env:CLAUDE_CODE_GIT_BASH_PATH = $wsl
$r = Invoke-Script $installPs1 @('-PrintGitBash')
Remove-Item Env:\CLAUDE_CODE_GIT_BASH_PATH -ErrorAction SilentlyContinue
$chosen = (($r.Out -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -Last 1)
Check 'd: CLAUDE_CODE_GIT_BASH_PATH pointing at System32 bash.exe is rejected' (($r.Code -eq 0) -and ($chosen -notmatch '(?i)\\system32\\')) $r.Out
$r = Invoke-Script $installPs1 @('-PrintGitBash', '-GitBash', $wsl)
Check 'd: -GitBash System32\bash.exe is refused' ($r.Code -ne 0) $r.Out

# (e) get.ps1 fully offline: tarball of this checkout, local get.sh, no helper skills.
# Kept in a folder without spaces: curl takes the file:// URL literally.
$packDir = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'sbpack' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Path $packDir -Force
$tgz = [IO.Path]::Combine($packDir, 'pack.tgz')
$null = & git -C $root archive --format=tar.gz --prefix=super-board-test/ -o $tgz HEAD 2>&1
Check 'e: built a tarball of the checkout' (Test-Path -LiteralPath $tgz -PathType Leaf) ''
$fileUrl = 'file:///' + ($tgz -replace '\\', '/')
$getSh = [IO.Path]::Combine($root, 'get.sh')
$p8 = New-Project 'proj get'
$env:SUPER_BOARD_TARBALL = $fileUrl
$r = Invoke-Script $getPs1 @('-Target', $p8, '-GetSh', $getSh, '-NoHelperSkills')
Remove-Item Env:\SUPER_BOARD_TARBALL -ErrorAction SilentlyContinue
Check 'e: get.ps1 offline exits 0' ($r.Code -eq 0) $r.Out
Check 'e: get.ps1 reports the install' ($r.Out -match 'is installed') $r.Out
Test-Basic 'e: get.ps1 offline' $p8

$p9 = New-Project 'proj get flags'
$env:SUPER_BOARD_TARBALL = $fileUrl
$r = Invoke-Script $getPs1 @('-Target', $p9, '-GetSh', $getSh, '-NoHelperSkills', '-NoHooks', '-Hosts', 'codex')
Remove-Item Env:\SUPER_BOARD_TARBALL -ErrorAction SilentlyContinue
Check 'e: get.ps1 -NoHooks -Hosts exits 0' ($r.Code -eq 0) $r.Out
Check 'e: get.ps1 -NoHooks leaves settings.json unwritten' (-not (Test-Path -LiteralPath ([IO.Path]::Combine($p9, '.claude', 'settings.json')))) $r.Out
Check 'e: get.ps1 -Hosts links .codex' (Test-Path -LiteralPath ([IO.Path]::Combine($p9, '.codex', 'skills', 'super-board', 'SKILL.md'))) $r.Out

$p10 = New-Project 'proj get missing prereq'
$env:SUPER_BOARD_TARBALL = $fileUrl
$r = Invoke-Script $getPs1 @('-Target', $p10, '-GetSh', $getSh, '-NoHelperSkills', '-GitBash', ([IO.Path]::Combine($work, 'nowhere', 'bash.exe')))
Remove-Item Env:\SUPER_BOARD_TARBALL -ErrorAction SilentlyContinue
Check 'e: get.ps1 with no Git Bash exits non-zero and changes nothing' ($r.Code -ne 0) $r.Out
Test-Untouched 'e: get.ps1 no Git Bash' $p10

# (f) the irm | iex form: options from the environment, the session survives, the code is right.
$p11 = New-Project 'proj iex'
$code = @"
`$env:SUPER_BOARD_TARBALL = '$fileUrl'
`$env:SUPER_BOARD_GET_SH = '$getSh'
`$env:SUPER_BOARD_TARGET = '$p11'
`$env:SUPER_BOARD_NO_HELPER_SKILLS = '1'
`$env:SUPER_BOARD_PROTECT_MAIN = 'true'
`$global:LASTEXITCODE = 99
Get-Content -Raw -LiteralPath '$getPs1' | Invoke-Expression
Write-Output ('SESSION-ALIVE rc=' + `$LASTEXITCODE)
"@
$r = Invoke-Session $code
Check 'f: iex form keeps the calling session alive' ($r.Out -match 'SESSION-ALIVE') $r.Out
Check 'f: iex form leaves LASTEXITCODE at 0' ($r.Out -match 'SESSION-ALIVE rc=0') $r.Out
$sp = [IO.Path]::Combine($p11, '.claude', 'settings.json')
$settings = ''
if (Test-Path -LiteralPath $sp) { $settings = Get-Content -LiteralPath $sp -Raw }
Check 'f: iex form installed, with SUPER_BOARD_PROTECT_MAIN honoured' (($settings -match 'guard-protected-push') -and (Test-Path -LiteralPath ([IO.Path]::Combine($p11, '.claude', 'skills', 'super-board', 'SKILL.md')))) $r.Out

$missingTarget = [IO.Path]::Combine($work, 'no such folder')
$code = @"
`$env:SUPER_BOARD_GET_SH = '$getSh'
`$env:SUPER_BOARD_TARGET = '$missingTarget'
`$env:SUPER_BOARD_NO_HELPER_SKILLS = '1'
Get-Content -Raw -LiteralPath '$getPs1' | Invoke-Expression
Write-Output ('SESSION-ALIVE rc=' + `$LASTEXITCODE)
"@
$r = Invoke-Session $code
Check 'f: iex form with a bad target survives and reports a non-zero code' (($r.Out -match 'SESSION-ALIVE rc=(\d+)') -and ($Matches[1] -ne '0')) $r.Out
Check 'f: a refused target is not created' (-not (Test-Path -LiteralPath $missingTarget)) ''

$p12 = New-Project 'proj scriptblock'
$code = @"
`$env:SUPER_BOARD_TARBALL = '$fileUrl'
`$sb = [scriptblock]::Create((Get-Content -Raw -LiteralPath '$getPs1'))
& `$sb -Target '$p12' -GetSh '$getSh' -NoHelperSkills -ProtectMain
Write-Output ('SESSION-ALIVE rc=' + `$LASTEXITCODE)
"@
$r = Invoke-Session $code
Check 'f: scriptblock form with parameters works and survives' (($r.Out -match 'SESSION-ALIVE rc=0') -and (Test-Path -LiteralPath ([IO.Path]::Combine($p12, '.claude', 'skills', 'super-board', 'SKILL.md')))) $r.Out

# (g) both files are pure ASCII (Windows PowerShell 5.1 reads BOM-less UTF-8 as ANSI).
foreach ($f in @($installPs1, $getPs1)) {
  $bytes = [IO.File]::ReadAllBytes($f)
  $bad = @($bytes | Where-Object { $_ -gt 127 }).Count
  Check ('g: ' + (Split-Path -Leaf $f) + ' is pure ASCII') ($bad -eq 0) "$bad non-ASCII bytes"
}

Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $packDir -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ''
if ($script:failures -gt 0) {
  Write-Host "FAIL: $($script:failures) of $($script:count) checks failed"
  exit 1
}
Write-Host "PASS: all $($script:count) installer checks"
exit 0
