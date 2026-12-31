$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath (Split-Path -Parent $MyInvocation.MyCommand.Path)
$env:PORT = '8443'
$exe = 'D:\Proyectos\Github\Chromebook\web\.vent\Scripts\python.exe'
if (-not (Test-Path -LiteralPath $exe)) { $exe = $null }
if ($exe) { & $exe server.py } else { & py -3.12 server.py }
