# ScriptHome: finds the homemade Scripts on this computer, merges them with your
# notes in scripts.json, writes out\scripthome.html and opens it in your browser.
# It only looks. It never starts, stops or changes a Script.
#
#   -NoOpen   build the page but don't open it (for testing)

param([switch]$NoOpen)

$ErrorActionPreference = 'Stop'

# The shortcut runs this with no console window, so show any error in a message box.
trap {
    if ($NoOpen) { throw }
    Add-Type -AssemblyName PresentationFramework
    [void][System.Windows.MessageBox]::Show("ScriptHome couldn't build the page.`n`n$_", 'ScriptHome')
    exit 1
}
$Root      = $PSScriptRoot
$NotesFile = Join-Path $Root 'scripts.json'
$Template  = Join-Path $Root 'page.html'
$OutDir    = Join-Path $Root 'out'
$OutFile   = Join-Path $OutDir 'scripthome.html'
$Today     = (Get-Date).ToString('yyyy-MM-dd')

$ScriptExtensions = '.ps1', '.py', '.pyw', '.ahk', '.bat', '.cmd', '.vbs', '.js', '.sh'
$Languages = @{
    '.ps1' = 'PowerShell'; '.py' = 'Python'; '.pyw' = 'Python'; '.ahk' = 'AutoHotkey'
    '.bat' = 'Batch'; '.cmd' = 'Batch'; '.vbs' = 'VBScript'; '.js' = 'JavaScript'; '.sh' = 'Shell'
}

# Task Scheduler result codes that mean something other than "failed".
$ResultOk          = 0
$ResultRunning     = 0x41301      # 267009
$ResultNeverRun    = 0x41303      # 267011
# 0xC000013A, written in decimal: Windows PowerShell reads big hex literals as negative numbers.
$ResultStoppedEarly = 3221225786  # closed by Ctrl+C, logoff or shutdown

# ---------- finding script paths ----------

# The first token in a command line that is a script file, e.g. the -File argument.
function Find-ScriptPath([string]$CommandLine) {
    if (-not $CommandLine) { return $null }
    foreach ($m in [regex]::Matches($CommandLine, '"([^"]+)"|(\S+)')) {
        $token = if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value }
        $token = [Environment]::ExpandEnvironmentVariables($token)
        try { $ext = [IO.Path]::GetExtension($token).ToLowerInvariant() } catch { continue }
        if ($ScriptExtensions -contains $ext) { return $token }
    }
    $null
}

function Describe-Triggers($Triggers) {
    $parts = foreach ($t in $Triggers) {
        switch ($t.CimClass.CimClassName) {
            'MSFT_TaskLogonTrigger' { 'at logon' }
            'MSFT_TaskBootTrigger'  { 'at startup' }
            'MSFT_TaskIdleTrigger'  { 'when the computer is idle' }
            'MSFT_TaskEventTrigger' { 'on a system event' }
            'MSFT_TaskDailyTrigger' { 'daily at ' + ([datetime]$t.StartBoundary).ToString('h:mm tt') }
            'MSFT_TaskWeeklyTrigger' { 'weekly at ' + ([datetime]$t.StartBoundary).ToString('h:mm tt') }
            'MSFT_TaskTimeTrigger'  { if ($t.Repetition.Interval) { 'on a repeating schedule' } else { 'once at ' + ([datetime]$t.StartBoundary).ToString('MMM d, h:mm tt') } }
            'MSFT_TaskSessionStateChangeTrigger' {
                switch ([int]$t.StateChange) { 7 { 'on lock' } 8 { 'on unlock' } 1 { 'on connect' } 3 { 'on remote connect' } default { 'on a session change' } }
            }
            default { 'on a schedule' }
        }
    }
    $parts = @($parts | Select-Object -Unique)
    if (-not $parts) { return 'Never (no triggers)' }
    $text = if ($parts.Count -le 2) { $parts -join ' and ' } else { ($parts[0..($parts.Count - 2)] -join ', ') + ', and ' + $parts[-1] }
    $text.Substring(0, 1).ToUpper() + $text.Substring(1)
}

function Find-Scripts {
    $found = @()

    # 1. Task Scheduler, skipping Windows' own tasks.
    foreach ($task in Get-ScheduledTask | Where-Object { $_.TaskPath -notlike '\Microsoft\*' }) {
        foreach ($action in $task.Actions) {
            $path = Find-ScriptPath "$($action.Execute) $($action.Arguments)"
            if (-not $path) { continue }
            $info = try { $task | Get-ScheduledTaskInfo } catch { $null }
            $found += [pscustomobject]@{
                Path = $path; Name = $task.TaskName; Source = 'Task Scheduler'
                Runs = Describe-Triggers $task.Triggers
                Enabled = $task.State -ne 'Disabled'
                LastRun = if ($info -and $info.LastRunTime -and $info.LastRunTime.Year -gt 2000) { $info.LastRunTime } else { $null }
                Result = if ($info) { [int64][uint32]$info.LastTaskResult } else { $null }
            }
        }
    }

    # 2. The registry Run keys.
    foreach ($key in 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run') {
        if (-not (Test-Path $key)) { continue }
        $props = Get-ItemProperty $key
        foreach ($p in $props.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' }) {
            $path = Find-ScriptPath ([string]$p.Value)
            if ($path) {
                $found += [pscustomobject]@{ Path = $path; Name = $p.Name; Source = 'Startup registry'; Runs = 'At logon'; Enabled = $true; LastRun = $null; Result = $null }
            }
        }
    }

    # 3. The Startup folders: script files, or shortcuts that point at one.
    $shell = New-Object -ComObject WScript.Shell
    foreach ($dir in [Environment]::GetFolderPath('Startup'), [Environment]::GetFolderPath('CommonStartup')) {
        if (-not $dir -or -not (Test-Path $dir)) { continue }
        foreach ($f in Get-ChildItem $dir -File) {
            $path = if ($f.Extension -eq '.lnk') {
                $lnk = $shell.CreateShortcut($f.FullName)
                if ($ScriptExtensions -contains [IO.Path]::GetExtension($lnk.TargetPath).ToLowerInvariant()) { $lnk.TargetPath }
                else { Find-ScriptPath $lnk.Arguments }
            } elseif ($ScriptExtensions -contains $f.Extension.ToLowerInvariant()) { $f.FullName }
            if ($path) {
                $found += [pscustomobject]@{ Path = $path; Name = $f.BaseName; Source = 'Startup folder'; Runs = 'At logon'; Enabled = $true; LastRun = $null; Result = $null }
            }
        }
    }
    $found
}

# ---------- the notes file ----------

function ConvertTo-JsonString([string]$s) {
    if ($null -eq $s) { return '""' }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    foreach ($c in $s.ToCharArray()) {
        switch ($c) {
            '"'  { [void]$sb.Append('\"') }
            '\'  { [void]$sb.Append('\\') }
            "`n" { [void]$sb.Append('\n') }
            "`r" { [void]$sb.Append('\r') }
            "`t" { [void]$sb.Append('\t') }
            default { if ([int]$c -lt 32) { [void]$sb.AppendFormat('\u{0:x4}', [int]$c) } else { [void]$sb.Append($c) } }
        }
    }
    [void]$sb.Append('"')
    $sb.ToString()
}

# Written by hand so the file stays tidy and easy to edit (PowerShell 5's
# ConvertTo-Json turns apostrophes into ').
function Save-Notes($Entries) {
    $fields = 'name', 'does', 'why', 'path', 'runs', 'manual', 'hidden', 'firstSeen', 'lastSeen'
    $blocks = foreach ($e in $Entries) {
        $lines = foreach ($f in $fields) {
            $v = $e.$f
            if ($f -in 'manual', 'hidden') { if ($v) { "    `"$f`": true" } }
            elseif ($null -ne $v -or $f -in 'name', 'does', 'why', 'path') { "    `"$f`": $(ConvertTo-JsonString ([string]$v))" }
        }
        "  {`r`n" + (@($lines) -join ",`r`n") + "`r`n  }"
    }
    $json = "[`r`n" + (@($blocks) -join ",`r`n") + "`r`n]`r`n"
    [IO.File]::WriteAllText($NotesFile, $json, (New-Object System.Text.UTF8Encoding $false))
}

function Read-Notes {
    if (-not (Test-Path $NotesFile)) { return @() }
    $raw = [IO.File]::ReadAllText($NotesFile)
    if (-not $raw.Trim()) { return @() }
    # Windows PowerShell hands back a JSON array as one object; ForEach-Object unrolls it.
    try { @(ConvertFrom-Json $raw | ForEach-Object { $_ }) }
    catch { throw "scripts.json isn't valid JSON, so ScriptHome stopped without changing it. Fix the file and try again. ($($_.Exception.Message))" }
}

# ---------- main ----------

$discovered = @(Find-Scripts)
$notes = [System.Collections.ArrayList]@(Read-Notes)
$byPath = @{}
foreach ($n in $notes) { if ($n.path) { $byPath[$n.path.ToLowerInvariant()] = $n } }

# Add new Scripts to the notes file, and refresh what ScriptHome remembers about known ones.
foreach ($d in $discovered) {
    $key = $d.Path.ToLowerInvariant()
    $n = $byPath[$key]
    if (-not $n) {
        $n = [pscustomobject]@{ name = $d.Name; does = ''; why = ''; path = $d.Path; runs = $d.Runs; manual = $false; hidden = $false; firstSeen = $Today; lastSeen = $Today }
        [void]$notes.Add($n)
        $byPath[$key] = $n
    }
    foreach ($f in 'runs', 'lastSeen') { if (-not ($n.PSObject.Properties.Name -contains $f)) { $n | Add-Member -NotePropertyName $f -NotePropertyValue $null } }
    $n.runs = $d.Runs
    if ($d.Enabled -and (Test-Path -LiteralPath $d.Path)) { $n.lastSeen = $Today }
}
Save-Notes $notes

# Which scripts are running right now, by command line.
$commandLines = @(Get-CimInstance Win32_Process -Property CommandLine | ForEach-Object { $_.CommandLine } | Where-Object { $_ })
function Test-Running([string]$Path) {
    foreach ($cl in $commandLines) { if ($cl.IndexOf($Path, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true } }
    $false
}

$pageScripts = @()
$i = 0
foreach ($n in $notes) {
    if ($n.hidden -or -not $n.path) { continue }
    $i++
    $d = $discovered | Where-Object { $_.Path -ieq $n.path } | Select-Object -First 1
    $exists = Test-Path -LiteralPath $n.path

    $active = $exists -and ($n.manual -or ($d -and $d.Enabled))
    $reason = if (-not $exists) { 'file no longer found' }
              elseif ($d -and -not $d.Enabled) { 'turned off in Task Scheduler' }
              else { 'no longer set to run' }

    $health = 'unknown'; $code = $null
    if ($n.manual -and -not $d) { $health = 'manual' }
    if (Test-Running $n.path) { $health = 'running' }
    elseif ($d -and $null -ne $d.Result) {
        switch ($d.Result) {
            $ResultOk           { $health = 'ok' }
            $ResultRunning      { $health = 'running' }
            $ResultNeverRun     { $health = 'never' }
            $ResultStoppedEarly { $health = 'warn' }
            default             { $health = 'failed'; $code = '0x{0:X}' -f $d.Result }
        }
    }

    $ext = [IO.Path]::GetExtension($n.path).ToLowerInvariant()
    $pageScripts += [ordered]@{
        id = 's' + $i
        name = if ($n.name) { $n.name } else { [IO.Path]::GetFileNameWithoutExtension($n.path) }
        does = [string]$n.does
        why = [string]$n.why
        path = $n.path
        runs = if ($n.manual -and -not $d) { 'By hand' } else { [string]$n.runs }
        language = if ($Languages[$ext]) { $Languages[$ext] } else { $ext.TrimStart('.').ToUpper() }
        active = [bool]$active
        inactiveReason = if ($active) { $null } else { $reason }
        lastSeen = $n.lastSeen
        lastRun = if ($d -and $d.LastRun) { $d.LastRun.ToString('o') } else { $null }
        health = $health
        resultCode = $code
    }
}

$data = [ordered]@{ checkedAt = (Get-Date).ToString('o'); scripts = $pageScripts }
# ConvertTo-Json escapes < and >, so the data can't close the <script> tag it sits in.
$json = ConvertTo-Json -InputObject $data -Depth 5 -Compress
$html = [IO.File]::ReadAllText($Template).Replace('__SCRIPTHOME_DATA__', $json)

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
[IO.File]::WriteAllText($OutFile, $html, (New-Object System.Text.UTF8Encoding $false))

if (-not $NoOpen) { Start-Process $OutFile }
