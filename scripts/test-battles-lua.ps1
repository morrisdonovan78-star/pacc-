# Runs the REAL vimp-battles/server.lua inside a local vimp-server (127.0.0.1:7799, nothing public) with the
# fake-player harness in vimp-battles/test/harness.lua loaded first, and prints the verdicts.
# Usage: powershell -File scripts/test-battles-lua.ps1 [-ServerExe <path to vimp-server.exe>]
param([string]$ServerExe = "$env:USERPROFILE\Downloads\GTA VI Multiplayer\VI-MP\vimp-server.exe")
$ErrorActionPreference = 'Stop'
$src = Join-Path $PSScriptRoot '..\vimp-battles'
$run = Join-Path ([IO.Path]::GetTempPath()) ('battles-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$res = Join-Path $run 'resources\vimp-battles'
New-Item -ItemType Directory $res -Force | Out-Null
Copy-Item (Join-Path $src '*') $res -Recurse -Force
New-Item -ItemType Directory (Join-Path $res 'data') -Force | Out-Null
@"
fx_version 'cerulean'
game 'common'
lua54 'yes'
shared_script 'config.lua'
server_scripts { 'test/harness.lua', 'server.lua' }
"@ | Set-Content (Join-Path $res 'fxmanifest.lua') -Encoding ascii
@"
endpoint_add_udp "127.0.0.1:7799"
endpoint_add_tcp "127.0.0.1:7799"
set sv_hostname "battles-test"
set sv_master 0
ensure vimp-battles
"@ | Set-Content (Join-Path $run 'server.cfg') -Encoding ascii
$out = Join-Path $run 'out.txt'
$p = Start-Process $ServerExe -ArgumentList '--cfg', 'server.cfg', '--resources', 'resources' -WorkingDirectory $run `
    -RedirectStandardOutput $out -RedirectStandardError (Join-Path $run 'err.txt') -PassThru -WindowStyle Hidden
$deadline = (Get-Date).AddSeconds(120)
while ((Get-Date) -lt $deadline) {
    Start-Sleep 2
    if (Select-String -Path $out -Pattern '\[test\] DONE' -Quiet) { break }
}
Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
Get-Content $out, (Join-Path $run 'err.txt') | Select-String '\[test\]|error|Error|SCRIPT' | ForEach-Object { $_.Line }
"(run folder: $run)"
