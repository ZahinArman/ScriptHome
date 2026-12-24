# Puts a "ScriptHome" shortcut in your Start Menu, so Flow Launcher and Windows
# search can find it. Safe to run again: it just rewrites the shortcut.

$ps   = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$main = Join-Path $PSScriptRoot 'scripthome.ps1'
$lnk  = Join-Path ([Environment]::GetFolderPath('Programs')) 'ScriptHome.lnk'

$s = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
$s.TargetPath       = $ps
$s.Arguments        = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$main`""
$s.WorkingDirectory = $PSScriptRoot
$s.Description      = 'See all my Scripts'
$s.WindowStyle      = 7
$s.Save()

"Shortcut saved: $lnk"
