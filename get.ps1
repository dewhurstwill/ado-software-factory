<#
.SYNOPSIS
  super-board one-line installer for Windows PowerShell: a front door to get.sh.

.DESCRIPTION
  get.sh fetches a release tarball, runs install.sh and adds the helper skills. This
  script does not reimplement any of that. It checks the prerequisites, finds Git Bash
  (the shell Claude Code uses on Windows), downloads get.sh for the same repo and ref,
  and runs it through Git Bash with your options. Works in Windows PowerShell 5.1 and
  PowerShell 7+. Needs no admin rights, installs nothing itself, writes only inside
  the target project and your temp folder, and removes its temp files.

  Two ways to run it. Both install into the current folder unless you say otherwise.

  1. One line, no arguments possible, so options come from environment variables:

       irm https://raw.githubusercontent.com/dewhurstwill/ado-software-factory/main/get.ps1 | iex

     For example, set $env:SUPER_BOARD_PROTECT_MAIN = '1' before it. Environment:

       SUPER_BOARD_TARGET            project folder (default: current folder)
       SUPER_BOARD_REF               tag or branch to fetch (default: latest release)
       SUPER_BOARD_REPO              GitHub owner/repo (default dewhurstwill/ado-software-factory)
       SUPER_BOARD_TARBALL           exact tarball URL instead (file:// works; for tests)
       SUPER_BOARD_GET_SH            local get.sh to run instead of downloading it
       SUPER_BOARD_PROTECT_MAIN      1 = install.sh --protect-main
       SUPER_BOARD_NO_HOOKS          1 = install.sh --no-hooks
       SUPER_BOARD_HOSTS             install.sh --hosts list, e.g. claude,codex
       SUPER_BOARD_NO_HELPER_SKILLS  1 = get.sh --no-helper-skills

     (A flag is on for 1, true, yes or on.) In this form the script never calls exit,
     so your PowerShell window stays open; the result is in $LASTEXITCODE.

  2. With parameters, still without saving a file:

       & ([scriptblock]::Create((irm https://raw.githubusercontent.com/dewhurstwill/ado-software-factory/main/get.ps1))) -Target C:\proj -ProtectMain -Ref v3.3.0

     Or save get.ps1 and run it. A downloaded .ps1 is blocked by the default execution
     policy; do not change the policy, bypass it for this one process:

       powershell -ExecutionPolicy Bypass -File .\get.ps1 -Target C:\proj -ProtectMain

  The default repo here is dewhurstwill/ado-software-factory. get.sh's own default is
  still the upstream EricTechPro/super-board; this script always passes the repo on to
  get.sh (SUPER_BOARD_REPO), so get.sh and the pack come from the same place.

.PARAMETER Target
  Project folder to install into (default: the current folder). Must exist.
.PARAMETER Ref
  get.sh --ref: tag or branch to fetch (default: the latest release).
.PARAMETER Repo
  GitHub owner/repo to fetch from.
.PARAMETER Tarball
  Exact tarball URL to use instead (file:// works; used by tests).
.PARAMETER GetSh
  Path to a local get.sh to run instead of downloading one. Use with -Tarball for a
  fully offline run.
.PARAMETER NoHelperSkills
  get.sh --no-helper-skills: skip the npx helper skills.
.PARAMETER NoHooks
  install.sh --no-hooks.
.PARAMETER ProtectMain
  install.sh --protect-main.
.PARAMETER Hosts
  install.sh --hosts, for example claude,codex,opencode.
.PARAMETER GitBash
  Full path to Git Bash's bash.exe. Overrides the search. Otherwise it is looked for in
  this order: CLAUDE_CODE_GIT_BASH_PATH, git.exe on PATH, the GitForWindows registry key
  (HKLM, then HKCU), Program Files, Program Files (x86), %LOCALAPPDATA%\Programs. Each
  must exist and run `bash -c "echo ok"`. C:\Windows\System32\bash.exe (WSL) is never used.
.PARAMETER SkipChecks
  Skip the prerequisite check and the notes. Git Bash is still needed.
.PARAMETER PrintGitBash
  Print which bash.exe would be used and stop.

  Exit codes: get.sh's own; 64 for a bad argument; 69 for a missing prerequisite
  (nothing was changed).
#>
param(
  [string]$Target,
  [string]$Ref,
  [string]$Repo,
  [string]$Tarball,
  [string]$GetSh,
  [switch]$NoHelperSkills,
  [switch]$NoHooks,
  [switch]$ProtectMain,
  [string[]]$Hosts,
  [string]$GitBash,
  [switch]$SkipChecks,
  [switch]$PrintGitBash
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

function Invoke-SuperBoardGet {
  param(
    [string]$Target,
    [string]$Ref,
    [string]$Repo,
    [string]$Tarball,
    [string]$GetSh,
    [bool]$NoHelperSkills,
    [bool]$NoHooks,
    [bool]$ProtectMain,
    [string[]]$Hosts,
    [string]$GitBash,
    [bool]$SkipChecks,
    [bool]$PrintGitBash
  )
  $ErrorActionPreference = 'Stop'

  # Parameters win; the environment fills in what was not given.
  if (-not $Target) { $Target = SbEnv 'SUPER_BOARD_TARGET' }
  if (-not $Ref) { $Ref = SbEnv 'SUPER_BOARD_REF' }
  if (-not $Repo) { $Repo = SbEnv 'SUPER_BOARD_REPO' }
  if (-not $Repo) { $Repo = 'dewhurstwill/ado-software-factory' }
  if (-not $Tarball) { $Tarball = SbEnv 'SUPER_BOARD_TARBALL' }
  if (-not $GetSh) { $GetSh = SbEnv 'SUPER_BOARD_GET_SH' }
  if (-not $NoHelperSkills) { $NoHelperSkills = SbEnvFlag 'SUPER_BOARD_NO_HELPER_SKILLS' }
  if (-not $NoHooks) { $NoHooks = SbEnvFlag 'SUPER_BOARD_NO_HOOKS' }
  if (-not $ProtectMain) { $ProtectMain = SbEnvFlag 'SUPER_BOARD_PROTECT_MAIN' }
  $hostList = @(SbHostList $Hosts)
  if ($hostList.Count -eq 0) { $hostList = @(SbHostList (SbEnv 'SUPER_BOARD_HOSTS')) }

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

  # Validate everything before downloading or writing anything.
  if ($Repo -notmatch '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$') {
    SbWrite "The repo '$Repo' should look like owner/name." 'Red'
    return 64
  }
  if ($Ref -and $Ref -notmatch '^[A-Za-z0-9._/-]+$') {
    SbWrite "The ref '$Ref' should be a tag or branch name." 'Red'
    return 64
  }
  $joined = $hostList -join ','
  if ($joined -and $joined -notmatch '^[A-Za-z0-9,]+$') {
    SbWrite "Hosts take names like claude,codex,opencode, not '$joined'." 'Red'
    return 64
  }
  if (-not $Target) { $Target = (Get-Location).ProviderPath }
  if (-not (Test-Path -LiteralPath $Target -PathType Container)) {
    SbWrite "The target '$Target' is not a folder. Create it first. Nothing was changed." 'Red'
    return 64
  }
  if ($GetSh -and -not (Test-Path -LiteralPath $GetSh -PathType Leaf)) {
    SbWrite "The get.sh '$GetSh' was not found." 'Red'
    return 64
  }

  $tmp = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'super-board-' + [guid]::NewGuid().ToString('N'))
  $savedRepo = [Environment]::GetEnvironmentVariable('SUPER_BOARD_REPO')
  $savedTarball = [Environment]::GetEnvironmentVariable('SUPER_BOARD_TARBALL')
  try {
    if ($GetSh) {
      $getShPath = $GetSh
    } else {
      # Windows PowerShell 5.1 defaults to old TLS; GitHub needs 1.2.
      try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
      } catch {
        SbWrite 'Could not enable TLS 1.2; trying the download anyway.' 'Yellow'
      }
      $null = New-Item -ItemType Directory -Path $tmp -Force
      $getShPath = [IO.Path]::Combine($tmp, 'get.sh')
      $rawRef = $Ref
      if (-not $rawRef) { $rawRef = 'main' }
      $url = "https://raw.githubusercontent.com/$Repo/$rawRef/get.sh"
      SbWrite "Downloading get.sh from $Repo@$rawRef"
      $ProgressPreference = 'SilentlyContinue'
      try {
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $getShPath
      } catch {
        SbWrite "Could not download $url" 'Red'
        SbWrite ('  ' + $_.Exception.Message)
        SbWrite 'Check the repo, the version name and your connection. Nothing was changed.'
        return 1
      }
      $first = Get-Content -LiteralPath $getShPath -TotalCount 1
      if (-not $first -or -not ([string]$first).StartsWith('#!')) {
        SbWrite "What came back from $url is not a shell script. Nothing was changed." 'Red'
        return 1
      }
    }

    $bashArgs = @(SbToBashPath $getShPath)
    $bashArgs += '--target'
    $bashArgs += (SbToBashPath $Target)
    if ($Ref) { $bashArgs += '--ref'; $bashArgs += $Ref }
    if ($NoHelperSkills) { $bashArgs += '--no-helper-skills' }
    if ($NoHooks) { $bashArgs += '--no-hooks' }
    if ($ProtectMain) { $bashArgs += '--protect-main' }
    if ($joined) { $bashArgs += ('--hosts=' + $joined) }

    # get.sh reads these from its environment; put them back afterwards.
    [Environment]::SetEnvironmentVariable('SUPER_BOARD_REPO', $Repo)
    if ($Tarball) { [Environment]::SetEnvironmentVariable('SUPER_BOARD_TARBALL', $Tarball) }
    SbWrite ''
    return (SbRunBash $bash $bashArgs)
  } finally {
    [Environment]::SetEnvironmentVariable('SUPER_BOARD_REPO', $savedRepo)
    [Environment]::SetEnvironmentVariable('SUPER_BOARD_TARBALL', $savedTarball)
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
  }
}

# Never `exit` from here when run through iex or a scriptblock: that would close the
# caller's PowerShell. Only a real .ps1 file ends with exit.
function Complete-SuperBoardGet {
  param([object[]]$Result, [bool]$IsFile)
  $code = 1
  if ($Result.Count -gt 0) { $code = [int]$Result[$Result.Count - 1] }
  if ($code -ne 0) { SbWrite ('get.ps1 stopped with exit code ' + $code) 'Red' }
  $global:LASTEXITCODE = $code
  if ($IsFile) { exit $code }
}

Complete-SuperBoardGet -Result @(Invoke-SuperBoardGet -Target $Target -Ref $Ref -Repo $Repo -Tarball $Tarball -GetSh $GetSh -NoHelperSkills $NoHelperSkills.IsPresent -NoHooks $NoHooks.IsPresent -ProtectMain $ProtectMain.IsPresent -Hosts $Hosts -GitBash $GitBash -SkipChecks $SkipChecks.IsPresent -PrintGitBash $PrintGitBash.IsPresent) -IsFile ($MyInvocation.MyCommand.CommandType -eq 'ExternalScript')
