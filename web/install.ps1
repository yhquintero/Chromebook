#Requires -Version 5.1
<#
.SYNOPSIS
    Instalador del entorno .vent.
.DESCRIPTION
    - Verifica Python 3.11 y OpenSSL (únicas dependencias).
    - Crea el virtualenv en la carpeta .vent.
    - Asegura requirements.txt (vacío: sin paquetes pip).
    - Genera certificado ECDSA P-256 autofirmado si no existe.
    - NO usa pip install, npm ni CDN.
.EXAMPLE
    pwsh -ExecutionPolicy Bypass -File .\install.ps1
#>
[CmdletBinding()]
param(
    [string]$VenvDir    = ".vent",
    [string]$CertDir    = "certs",
    [string]$CertName   = "server",
    [int]   $CertDays   = 3650,
    [string]$CommonName = "localhost"
)

$ErrorActionPreference = "Stop"

function Step($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "[+] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "[!] $m" -ForegroundColor Yellow }
function Fail($m) { Write-Host "[x] $m" -ForegroundColor Red }

# Ruta raíz del script
$root = if ($PSScriptRoot) { $PSScriptRoot }
        elseif ($MyInvocation.MyCommand.Path) { Split-Path -Parent $MyInvocation.MyCommand.Path }
        else { (Get-Location).Path }

Push-Location $root
try {

    # ─────────────────────────────────────────────
    # 1) Python 3.11
    # ─────────────────────────────────────────────
    Step "Localizando Python 3.11..."
    $pyExe    = $null
    $pyPrefix = @()

    $candidates = @(
        @{ Exe = "py";         Prefix = @("-3.11") },
        @{ Exe = "python3.11"; Prefix = @() },
        @{ Exe = "python3";    Prefix = @() },
        @{ Exe = "python";     Prefix = @() }
    )

    foreach ($c in $candidates) {
        try {
            $p   = $c.Prefix
            $ver = & $c.Exe @p --version 2>&1
            if ($LASTEXITCODE -eq 0 -and "$ver" -match "Python 3\.11\.") {
                $pyExe    = $c.Exe
                $pyPrefix = $c.Prefix
                Ok ("{0} {1} -> {2}" -f $c.Exe, ($c.Prefix -join ' '), $ver)
                break
            }
        } catch { }
    }
    if (-not $pyExe) {
        Fail "Python 3.11 no encontrado. Instálalo (https://www.python.org/downloads/release/python-3119/) y reintenta."
        exit 1
    }

    # ─────────────────────────────────────────────
    # 2) OpenSSL
    # ─────────────────────────────────────────────
    Step "Localizando OpenSSL..."
    $opensslCmd = Get-Command openssl -ErrorAction SilentlyContinue
    if (-not $opensslCmd) {
        Fail "OpenSSL no está en PATH. Instálalo (ej.: 'winget install ShiningLight.OpenSSL.Light') y reintenta."
        exit 1
    }
    $openssl = $opensslCmd.Source
    Ok "OpenSSL: $openssl"

    # ─────────────────────────────────────────────
    # 3) Virtualenv .vent
    # ─────────────────────────────────────────────
    Step "Preparando entorno virtual '$VenvDir'..."
    if (Test-Path -LiteralPath $VenvDir) {
        Warn "'$VenvDir' ya existe; no se recrea."
    } else {
        $venvArgs = $pyPrefix + @("-m", "venv", $VenvDir)
        & $pyExe @venvArgs
        if ($LASTEXITCODE -ne 0) { Fail "Falló la creación del venv."; exit 1 }
        Ok "Venv creado en '$VenvDir'."
    }

    # ─────────────────────────────────────────────
    # 4) requirements.txt (vacío: solo stdlib)
    # ─────────────────────────────────────────────
    Step "Asegurando requirements.txt..."
    $reqPath = Join-Path $root "requirements.txt"
    if (-not (Test-Path -LiteralPath $reqPath)) {
        @"
# Proyecto sin dependencias externas de Python.
# Solo requiere:
#   - Python 3.11 (stdlib, sin pip install)
#   - OpenSSL (para generar el certificado ECDSA P-256)
# No hay paquetes pip, npm ni CDN involucrados.
"@ | Set-Content -LiteralPath $reqPath -Encoding UTF8
        Ok "requirements.txt creado."
    } else {
        Warn "requirements.txt ya existe."
    }

    # ─────────────────────────────────────────────
    # 5) Certificado ECDSA P-256
    # ─────────────────────────────────────────────
    Step "Verificando certificado ECDSA P-256..."
    $certDirAbs = Join-Path $root $CertDir
    New-Item -ItemType Directory -Path $certDirAbs -Force | Out-Null
    $keyPath  = Join-Path $certDirAbs "$CertName-key.pem"
    $certPath = Join-Path $certDirAbs "$CertName-cert.pem"

    if ((Test-Path -LiteralPath $keyPath) -and (Test-Path -LiteralPath $certPath)) {
        Warn "Certificado ya presente en '$CertDir'; no se regenera."
    } else {
        Step "Generando clave privada P-256 (prime256v1)..."
        & $openssl ecparam -name prime256v1 -genkey -noout -out $keyPath
        if ($LASTEXITCODE -ne 0) { Fail "Error generando clave."; exit 1 }

        Step "Generando certificado X.509 autofirmado..."
        & $openssl req -new -x509 -key $keyPath -out $certPath `
                       -days $CertDays `
                       -subj "/CN=$CommonName" `
                       -addext "subjectAltName=DNS:$CommonName,IP:127.0.0.1" 2>$null
        if ($LASTEXITCODE -ne 0) {
            # Fallback para OpenSSL < 1.1.1 (sin -addext)
            & $openssl req -new -x509 -key $keyPath -out $certPath `
                           -days $CertDays -subj "/CN=$CommonName"
            if ($LASTEXITCODE -ne 0) { Fail "Error generando certificado."; exit 1 }
            Warn "Certificado generado SIN SANs (OpenSSL antiguo)."
        }
        Ok "Certificado: $certPath"
        Ok "Clave      : $keyPath"
    }

    # ─────────────────────────────────────────────
    # Resumen
    # ─────────────────────────────────────────────
    Write-Host ""
    Ok "Instalación completada."
    Write-Host ("  Python : {0} {1}" -f $pyExe, ($pyPrefix -join ' '))
    Write-Host ("  Venv   : {0}" -f $VenvDir)
    Write-Host ("  Cert   : {0}" -f $certPath)
    Write-Host ("  Key    : {0}" -f $keyPath)
    Write-Host ""
    Write-Host ("Activar entorno ->  .\{0}\Scripts\Activate.ps1" -f $VenvDir) -ForegroundColor Yellow

}
finally {
    Pop-Location
}