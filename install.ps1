<#
.SYNOPSIS
  super-board installer for Windows PowerShell: a front door to install.sh.

.DESCRIPTION
  The pack's scripts are bash and Python, and Claude Code runs them in Git Bash on
  Windows. This script does not reimplement install.sh. It checks the prerequisites,
  finds Git Bash, and runs install.sh through it with your options and your folder,
  then passes install.sh's exit code straight back.

  Run it from the pack's own folder (it finds install.sh beside itself). Works in
  Windows PowerShell 5.1 and PowerShell 7+. Needs no admin rights, installs nothing,
  and writes only inside the target project.

  A downloaded .ps1 is blocked by the default execution policy. Do not change the
  policy; run this one file with a bypass for that one process instead:

    powershell -ExecutionPolicy Bypass -File .\install.ps1 C:\path\to\project
    pwsh -ExecutionPolicy Bypass -File .\install.ps1 -ProtectMain C:\path\to\project

  To install without cloning, see get.ps1.

.PARAMETER Target
  Project folder to install into (default: the current folder). Must exist.
.PARAMETER NoHooks
  install.sh --no-hooks: skip the guard hooks and leave settings.json untouched.
.PARAMETER ProtectMain
  install.sh --protect-main: also wire the guard that blocks pushes to main.
.PARAMETER Hosts
  install.sh --hosts: extra host folders to link, for example claude,codex,opencode.
.PARAMETER GitBash
  Full path to Git Bash's bash.exe. Overrides the search; never second-guessed.
.PARAMETER SkipChecks
  Skip the prerequisite check and the notes (CI images, advanced users). Git Bash is
  still needed.
.PARAMETER PrintGitBash
  Print which bash.exe would be used and stop.

  Git Bash is looked for in this order: -GitBash, CLAUDE_CODE_GIT_BASH_PATH, git.exe
  on PATH, the GitForWindows registry key (HKLM, then HKCU), then Program Files, Program
  Files (x86) and %LOCALAPPDATA%\Programs. Each must exist and run `bash -c "echo ok"`.
  C:\Windows\System32\bash.exe (WSL) is never used.

  Exit codes: install.sh's own; 64 for a bad argument; 69 for a missing prerequisite
  (nothing was changed).
#>
param(
  [switch]$NoHooks,
  [switch]$ProtectMain,
  [string[]]$Hosts,
  [string]$GitBash,
  [switch]$SkipChecks,
  [switch]$PrintGitBash,
  [Parameter(Position = 0)][string]$Target
)

# BEGIN shared block (identical in get.ps1 and install.ps1; tests/test-ps1-installers.sh checks)
function SbWrite {
  param([string]$Text, [string]$Color)
  if ($Color) { Write-Host $Text -ForegroundColor $Color } else { Write-Host $Text }
}

# Env var as a trimmed string, or '' when unset.
function SbEnv {
  param([string]$Name)
  $v = [Environment]::GetEnvironmentVariable($Name)
  if ($v) { return $v.Trim() }
  return ''
}

# Env var as a yes/no flag: 1, true, yes or on (any case).
function SbEnvFlag {
  param([string]$Name)
  return ((SbEnv $Name) -match '^(1|true|yes|on)$')
}

# Absolute path with forward slashes, which Git Bash accepts (C:/x/y). Relative
# paths resolve against the PowerShell location, not the process folder.
function SbToBashPath {
  param([string]$Path)
  $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
  $s = $full.Replace('\', '/')
  if ($s.Length -gt 3 -and $s.EndsWith('/')) { $s = $s.TrimEnd('/') }
  return $s
}

# A candidate counts only when the file exists, is not a WSL launcher, and runs.
function SbTestGitBash {
  param([string]$Path)
  if (-not $Path) { return $false }
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
  $ErrorActionPreference = 'Continue'
  try {
    $full = [IO.Path]::GetFullPath($Path)
    $dir = (Split-Path -Parent $full).TrimEnd('\').ToLowerInvariant()
    # C:\Windows\System32\bash.exe (and WindowsApps stubs) start WSL, never Git Bash.
    if ($dir.Contains('\windowsapps')) { return $false }
    if ($env:SystemRoot) {
      $win = $env:SystemRoot.TrimEnd('\').ToLowerInvariant()
      foreach ($bad in @('system32', 'syswow64', 'sysnative')) {
        if ($dir -eq ($win + '\' + $bad)) { return $false }
      }
    }
    $out = & $full -c 'echo ok' 2>$null
    if ($LASTEXITCODE -ne 0) { return $false }
    $lines = @($out | ForEach-Object { ([string]$_).Trim() })
    return ($lines -contains 'ok')
  } catch {
    return $false
  }
}

# Where Git Bash may live, in the order they are tried.
function SbGitBashCandidates {
  $list = @()
  if ($env:CLAUDE_CODE_GIT_BASH_PATH) {
    $list += [pscustomobject]@{ Source = 'CLAUDE_CODE_GIT_BASH_PATH'; Path = $env:CLAUDE_CODE_GIT_BASH_PATH }
  }
  $git = Get-Command git.exe -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($git -and $git.Source) {
    $dir = Split-Path -Parent $git.Source
    for ($i = 0; $i -lt 3; $i++) {
      if (-not $dir) { break }
      $dir = Split-Path -Parent $dir
      if (-not $dir) { break }
      $list += [pscustomobject]@{ Source = 'git.exe on PATH'; Path = [IO.Path]::Combine($dir, 'bin', 'bash.exe') }
    }
  }
  foreach ($key in @('HKLM:\SOFTWARE\GitForWindows', 'HKCU:\SOFTWARE\GitForWindows')) {
    $ip = $null
    try { $ip = (Get-ItemProperty -Path $key -ErrorAction Stop).InstallPath } catch { $ip = $null }
    if ($ip) {
      $list += [pscustomobject]@{ Source = "registry $key"; Path = [IO.Path]::Combine($ip, 'bin', 'bash.exe') }
    }
  }
  $local = ''
  if ($env:LOCALAPPDATA) { $local = [IO.Path]::Combine($env:LOCALAPPDATA, 'Programs') }
  $roots = @(
    @('ProgramFiles', $env:ProgramFiles),
    @('ProgramFiles(x86)', ${env:ProgramFiles(x86)}),
    @('LOCALAPPDATA\Programs', $local)
  )
  foreach ($r in $roots) {
    if ($r[1]) {
      $list += [pscustomobject]@{ Source = $r[0]; Path = [IO.Path]::Combine($r[1], 'Git', 'bin', 'bash.exe') }
    }
  }
  return $list
}

# First candidate that runs, or $null. An explicit -GitBash is never second-guessed.
function SbFindGitBash {
  param([string]$Override)
  if ($Override) {
    if (SbTestGitBash $Override) { return [IO.Path]::GetFullPath($Override) }
    return $null
  }
  foreach ($c in @(SbGitBashCandidates)) {
    if (SbTestGitBash $c.Path) { return [IO.Path]::GetFullPath($c.Path) }
  }
  return $null
}

function SbItem {
  param([string]$Status, [string]$Name, [string]$Detail)
  $color = 'Gray'
  if ($Status -eq 'OK') { $color = 'Green' }
  if ($Status -eq 'MISSING') { $color = 'Red' }
  if ($Status -eq 'NOTE') { $color = 'Yellow' }
  $line = '  {0,-10}{1}' -f ('[' + $Status + ']'), $Name
  if ($Detail) { $line = $line + '  ' + $Detail }
  SbWrite $line $color
}

function SbFix {
  param([string]$Text)
  SbWrite ('            ' + $Text)
}

function SbPrintNoBash {
  param([string]$Override)
  SbItem 'MISSING' 'Git for Windows (Git Bash)'
  if ($Override) {
    SbFix "-GitBash $Override does not exist or does not run."
  } else {
    SbFix 'fix: winget install --id Git.Git -e'
    SbFix 'then open a NEW PowerShell window so PATH refreshes.'
    SbFix 'Already installed somewhere unusual? Pass -GitBash <path to bin\bash.exe>'
    SbFix 'or set CLAUDE_CODE_GIT_BASH_PATH. Looked in:'
    foreach ($c in @(SbGitBashCandidates)) { SbFix ('  ' + $c.Path + '  (' + $c.Source + ')') }
    SbFix '(C:\Windows\System32\bash.exe is WSL, not Git Bash, and is never used.)'
  }
}

# Runs a shell snippet inside Git Bash; true when it exits 0.
function SbBashTry {
  param([string]$Bash, [string]$Cmd)
  $ErrorActionPreference = 'Continue'
  try {
    $null = & $Bash -c $Cmd 2>$null
    return ($LASTEXITCODE -eq 0)
  } catch {
    return $false
  }
}

# Prints OK / MISSING per item with the fix command. Returns $true when every
# hard prerequisite is there (the provider CLI is only a note).
function SbCheckPrereqs {
  param([string]$Bash, [string]$Override)
  $ok = $true
  SbWrite 'Checking prerequisites'
  if ($Bash) {
    SbItem 'OK' 'Git for Windows' $Bash
  } else {
    SbPrintNoBash $Override
    SbItem 'SKIPPED' 'Python, jq, Node.js, gh' '(they are checked inside Git Bash, which was not found)'
    return $false
  }

  $pyFound = SbBashTry $Bash 'command -v python3 >/dev/null 2>&1'
  $pyOk = $false
  if ($pyFound) { $pyOk = SbBashTry $Bash "python3 -c 'import sys; assert sys.version_info >= (3,9)'" }
  if ($pyOk) {
    SbItem 'OK' 'Python 3.9+ as python3 inside Git Bash'
  } else {
    $ok = $false
    if ($pyFound) {
      SbItem 'MISSING' 'Python 3.9+ as python3 inside Git Bash' '(python3 is there but fails or is older than 3.9; the Microsoft Store stub does this)'
    } else {
      SbItem 'MISSING' 'Python 3.9+ as python3 inside Git Bash'
    }
    SbFix 'fix: winget install --id Python.Python.3.12 -e'
    SbFix 'then make the bare name python3 work: turn off the python3 App execution alias'
    SbFix '(Settings > Apps > Advanced app settings > App execution aliases) and copy python.exe to'
    SbFix 'python3.exe in the same folder, or install with the Python install manager (adds python3).'
  }

  if (SbBashTry $Bash 'command -v jq >/dev/null 2>&1') {
    SbItem 'OK' 'jq'
  } else {
    $ok = $false
    SbItem 'MISSING' 'jq'
    SbFix 'fix: winget install --id jqlang.jq -e'
  }

  if ((SbBashTry $Bash 'command -v node >/dev/null 2>&1') -and (SbBashTry $Bash 'command -v npx >/dev/null 2>&1')) {
    SbItem 'OK' 'Node.js (node and npx)'
  } else {
    $ok = $false
    SbItem 'MISSING' 'Node.js (node and npx)'
    SbFix 'fix: winget install --id OpenJS.NodeJS.LTS -e'
  }

  if (SbBashTry $Bash 'command -v gh >/dev/null 2>&1') {
    SbItem 'OK' 'gh (GitHub CLI)'
  } else {
    SbItem 'NOTE' 'gh (GitHub CLI) not found' '(not required; only for GitHub boards)'
    SbFix 'GitHub boards: winget install --id GitHub.cli -e, then gh auth login'
    SbFix 'Azure DevOps needs only a PAT in AZURE_DEVOPS_EXT_PAT; az is optional.'
  }
  return $ok
}

# Three Windows notes the README gives. Printed, never blocking.
function SbAdvisories {
  $linkOk = $false
  $d = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'sb-symlink-' + [guid]::NewGuid().ToString('N'))
  try {
    $null = New-Item -ItemType Directory -Path $d -Force
    $f = [IO.Path]::Combine($d, 'f.txt')
    Set-Content -LiteralPath $f -Value 'x'
    $null = New-Item -ItemType SymbolicLink -Path ([IO.Path]::Combine($d, 'l.txt')) -Target $f -ErrorAction Stop
    $linkOk = $true
  } catch {
    $linkOk = $false
  } finally {
    Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue
  }
  $longOk = $false
  try {
    $longOk = ((Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' -ErrorAction Stop).LongPathsEnabled -eq 1)
  } catch {
    $longOk = $false
  }
  SbWrite 'Notes (nothing here blocks the install)'
  if ($linkOk) {
    SbItem 'OK' 'Symlinks can be created'
  } else {
    SbItem 'NOTE' 'Symlinks could not be created from PowerShell' '(Developer Mode off?)'
    SbFix 'install.sh then copies the files instead of linking them. To get links: turn on'
    SbFix 'Developer Mode (Settings > System > For developers).'
  }
  if ($longOk) {
    SbItem 'OK' 'Windows long paths are enabled'
  } else {
    SbItem 'NOTE' 'Windows long paths are off' '(worktrees nest under .claude\worktrees)'
    SbFix 'Keep the project path short, or enable long paths and run: git config --global core.longpaths true'
  }
  SbItem 'NOTE' 'PowerShell tool' '(guard hooks do not check commands Claude runs through it)'
  SbFix 'To keep every shell command behind the guards, set CLAUDE_CODE_USE_POWERSHELL_TOOL to 0 in the'
  SbFix 'env block of the project .claude\settings.json.'
}

# Runs Git Bash with the given arguments, output straight to the console.
# Returns bash's exit code.
function SbRunBash {
  param([string]$Bash, [string[]]$BashArgs)
  $ErrorActionPreference = 'Continue'
  $old = $null
  $changed = $false
  try {
    $old = [Console]::OutputEncoding
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
    $changed = $true
  } catch {
    $changed = $false
  }
  try {
    & $Bash @BashArgs | Out-Host
    return [int]$LASTEXITCODE
  } finally {
    if ($changed) { try { [Console]::OutputEncoding = $old } catch { $changed = $false } }
  }
}

# Splits -Hosts claude,codex (array or one comma string) into a clean list.
function SbHostList {
  param([string[]]$Hosts)
  $out = @()
  foreach ($h in @($Hosts)) {
    foreach ($p in ([string]$h).Split(',')) {
      $t = $p.Trim()
      if ($t) { $out += $t }
    }
  }
  return $out
}
# END shared block

function Invoke-SuperBoardInstall {
  param(
    [bool]$NoHooks,
    [bool]$ProtectMain,
    [string[]]$Hosts,
    [string]$GitBash,
    [bool]$SkipChecks,
    [bool]$PrintGitBash,
    [string]$Target
  )
  $ErrorActionPreference = 'Stop'

  $bash = SbFindGitBash $GitBash
  if ($PrintGitBash) {
    if ($bash) { SbWrite $bash; return 0 }
    SbPrintNoBash $GitBash
    return 69
  }

  SbWrite 'super-board installer (PowerShell front door)'
  if (-not $SkipChecks) {
    $good = SbCheckPrereqs $bash $GitBash
    SbAdvisories
    if (-not $good) {
      SbWrite ''
      SbWrite 'Stopped: a required item is missing. Nothing was changed.' 'Red'
      SbWrite 'Fix it, open a NEW PowerShell window (so PATH refreshes), and run this again.'
      SbWrite 'Use -SkipChecks to bypass this check.'
      return 69
    }
  } elseif (-not $bash) {
    SbPrintNoBash $GitBash
    SbWrite 'Stopped: Git Bash is needed even with -SkipChecks. Nothing was changed.' 'Red'
    return 69
  }

  $script = ''
  if ($PSScriptRoot) { $script = [IO.Path]::Combine($PSScriptRoot, 'install.sh') }
  if (-not $script -or -not (Test-Path -LiteralPath $script -PathType Leaf)) {
    SbWrite 'install.sh was not found beside install.ps1. Run this from the pack folder, or use get.ps1.' 'Red'
    return 64
  }

  if (-not $Target) { $Target = (Get-Location).ProviderPath }
  $targetBash = SbToBashPath $Target
  if (-not (Test-Path -LiteralPath $Target -PathType Container)) {
    SbWrite "The target '$Target' is not a folder. Create it first. Nothing was changed." 'Red'
    return 64
  }

  $bashArgs = @(SbToBashPath $script)
  if ($NoHooks) { $bashArgs += '--no-hooks' }
  if ($ProtectMain) { $bashArgs += '--protect-main' }
  $hostList = @(SbHostList $Hosts)
  if ($hostList.Count -gt 0) {
    $joined = $hostList -join ','
    if ($joined -notmatch '^[A-Za-z0-9,]+$') {
      SbWrite "-Hosts takes names like claude,codex,opencode, not '$joined'." 'Red'
      return 64
    }
    $bashArgs += ('--hosts=' + $joined)
  }
  $bashArgs += $targetBash

  SbWrite ''
  SbWrite ('Running install.sh through ' + $bash)
  return (SbRunBash $bash $bashArgs)
}

$sbResult = @(Invoke-SuperBoardInstall -NoHooks $NoHooks.IsPresent -ProtectMain $ProtectMain.IsPresent -Hosts $Hosts -GitBash $GitBash -SkipChecks $SkipChecks.IsPresent -PrintGitBash $PrintGitBash.IsPresent -Target $Target)
$sbCode = [int]$sbResult[$sbResult.Count - 1]
if ($sbCode -ne 0) { SbWrite ('install.ps1 stopped with exit code ' + $sbCode) 'Red' }
exit $sbCode
