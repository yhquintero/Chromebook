<#
.SYNOPSIS
    Instalador / preparador de YUNA CONSOLE para Windows (PowerShell 5.1+ y 7+).

.DESCRIPTION
    1. Refresca PATH desde el Registro (soluciona instalaciones recientes de winget/OpenSSL).
    2. Localiza Python 3.12 (o el que indiques) y crea el entorno virtual .vent.
    3. Localiza OpenSSL por PATH O por rutas conocidas de ShiningLight, WinGet,
       Chocolatey, Scoop, Git for Windows y MSYS2.
    4. Si no hay openssl.exe, usa la libreria Python 'cryptography' (instalandola
       si hace falta) para generar el mismo certificado ECDSA P-256 sin OpenSSL externo.
    5. Genera certs/ec-p256.key y certs/ec-p256.crt (ECDSA prime256v1, SHA-384,
       SAN localhost / *.e2b.app / 127.0.0.1) y restringe los permisos de la clave.
    6. Crea start.bat y start.ps1 para arrancar el servidor HTTPS.

.EXAMPLE
    pwsh -ExecutionPolicy Bypass -File .\install.ps1
    pwsh -ExecutionPolicy Bypass -File .\install.ps1 -Python 3.12 -Port 8443 -Force
    pwsh -ExecutionPolicy Bypass -File .\install.ps1 -NoVenv -Launch
#>
[CmdletBinding()]
param(
    [string]$Python  = '3.12',
    [int]   $Port    = 8443,
    [string]$Venv    = '.vent',
    [switch]$Force,
    [switch]$NoVenv,
    [switch]$Launch,
    [switch]$NoWinget
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location -LiteralPath $root

function W-Step([string]$m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function W-Ok  ([string]$m) { Write-Host "[+] $m" -ForegroundColor Green }
function W-Warn([string]$m) { Write-Host "[!] $m" -ForegroundColor Yellow }
function W-Err ([string]$m) { Write-Host "[x] $m" -ForegroundColor Red }

Write-Host ''
Write-Host '  ==========================================================' -ForegroundColor Magenta
Write-Host '   YUNA CONSOLE · Instalador Windows · HTTPS ECDSA P-256    ' -ForegroundColor Magenta
Write-Host '  ==========================================================' -ForegroundColor Magenta
Write-Host ''

# ------------------------------------------------------------------
# 1. Refrescar PATH desde el Registro (winget / MSI recien instalados)
# ------------------------------------------------------------------
function Refresh-PathFromRegistry {
    $sep = [IO.Path]::PathSeparator
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $userEnv = [Environment]::GetEnvironmentVariable('Path', 'User')
    $combined = @($machine, $userEnv, $env:PATH) -join ';'
    $clean = $combined -split ';' |
        Where-Object { $_ -and ($_.Trim() -ne '') } |
        ForEach-Object { $_.Trim().TrimEnd('\') } |
        Select-Object -Unique
    $env:PATH = $clean -join $sep
}

W-Step 'Refrescando PATH desde el Registro (Machine + User)...'
Refresh-PathFromRegistry

# ------------------------------------------------------------------
# 2. Localizar Python
# ------------------------------------------------------------------
function Find-Python([string]$ver) {
    # Python Launcher (py -3.12)
    if (Get-Command py -ErrorAction SilentlyContinue) {
        $out = & py "-$ver" -c 'import sys; print(sys.executable + "|" + ".".join(map(str, sys.version_info[:3])))' 2>$null
        if ($LASTEXITCODE -eq 0 -and $out) {
            $p = "$out".Trim().Split('|')
            if ($p.Count -ge 2 -and (Test-Path -LiteralPath $p[0])) {
                return @{ Exe = $p[0]; Version = $p[1]; Via = "py -$ver" }
            }
        }
        # Fallback al Python por defecto del launcher
        $out = & py -3 -c 'import sys; print(sys.executable + "|" + ".".join(map(str, sys.version_info[:3])))' 2>$null
        if ($LASTEXITCODE -eq 0 -and $out) {
            $p = "$out".Trim().Split('|')
            if ($p.Count -ge 2 -and (Test-Path -LiteralPath $p[0])) {
                return @{ Exe = $p[0]; Version = $p[1]; Via = 'py -3' }
            }
        }
    }
    foreach ($name in @('python', 'python3')) {
        $c = Get-Command $name -ErrorAction SilentlyContinue
        if ($c) {
            $out = & $c.Source -c 'import sys; print(".".join(map(str, sys.version_info[:3])))' 2>$null
            if ($LASTEXITCODE -eq 0 -and $out) {
                return @{ Exe = $c.Source; Version = "$out".Trim(); Via = $name }
            }
        }
    }
    return $null
}

W-Step "Localizando Python $Python..."
$py = Find-Python $Python
if (-not $py) {
    W-Err "No se encontro Python $Python. Instalalo desde https://www.python.org/downloads/ (marca 'Add python.exe to PATH')."
    exit 1
}
W-Ok "$($py.Via) -> Python $($py.Version)  [$($py.Exe)]"
$pyExe = $py.Exe

# ------------------------------------------------------------------
# 3. Crear entorno virtual .vent
# ------------------------------------------------------------------
$venvPath = Join-Path $root $Venv
$venvPy   = Join-Path $venvPath 'Scripts\python.exe'
if (-not $NoVenv) {
    if (Test-Path -LiteralPath $venvPy) {
        W-Ok "Entorno virtual '$Venv' ya existe."
    } else {
        W-Step "Creando entorno virtual '$Venv'..."
        & $pyExe -m venv $venvPath
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $venvPy)) {
            W-Warn "No se pudo crear '$Venv'; se usara Python del sistema."
        } else {
            W-Ok "Entorno virtual listo: $venvPy"
            $pyExe = $venvPy
        }
    }
} else {
    W-Warn 'Entorno virtual omitido (-NoVenv).'
}

# ------------------------------------------------------------------
# 4. Localizar OpenSSL (PATH + rutas de instaladores habituales)
# ------------------------------------------------------------------
function Find-OpenSSL {
    # 4a. PATH (ya refrescado)
    $c = Get-Command openssl -ErrorAction SilentlyContinue
    if ($c) {
        $v = & $c.Source version 2>$null
        if ($LASTEXITCODE -eq 0 -and $v) { return @{ Exe = $c.Source; Version = "$v".Trim().Split(' ')[0] } }
    }

    # 4b. Rutas tipicas de ShiningLight OpenSSL Light/Full, winget, Chocolatey, Scoop, Git, MSYS2
    $pf    = $env:ProgramFiles
    $pf86  = ${env:ProgramFiles(x86)}
    $local = $env:LOCALAPPDATA
    $cands = @(
        (Join-Path $pf    'OpenSSL-Win64\bin\openssl.exe'),
        (Join-Path $pf86  'OpenSSL-Win32\bin\openssl.exe'),
        (Join-Path $pf    'OpenSSL-Win32\bin\openssl.exe'),
        (Join-Path $pf    'OpenSSL\bin\openssl.exe'),
        (Join-Path $local 'Programs\OpenSSL-Win64\bin\openssl.exe'),
        (Join-Path $local 'Microsoft\WinGet\Links\openssl.exe'),
        (Join-Path $env:ProgramData 'chocolatey\bin\openssl.exe'),
        (Join-Path $local 'scoop\apps\openssl\current\bin\openssl.exe'),
        (Join-Path $pf    'Git\usr\bin\openssl.exe'),
        (Join-Path $pf    'Git\mingw64\bin\openssl.exe'),
        (Join-Path $pf86  'Git\usr\bin\openssl.exe'),
        'C:\msys64\usr\bin\openssl.exe',
        'C:\msys64\mingw64\bin\openssl.exe',
        'C:\openssl\bin\openssl.exe'
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) }

    # 4c. Busqueda acotada bajo C:\Program Files\OpenSSL* (por si la version cambia la carpeta)
    foreach ($base in @($pf, $pf86)) {
        if ($base -and (Test-Path -LiteralPath $base)) {
            Get-ChildItem -LiteralPath $base -Directory -Filter 'OpenSSL*' -ErrorAction SilentlyContinue | ForEach-Object {
                $hit = Join-Path $_.FullName 'bin\openssl.exe'
                if (Test-Path -LiteralPath $hit) { $cands += $hit }
            }
        }
    }

    foreach ($exe in ($cands | Select-Object -Unique)) {
        $v = & $exe version 2>$null
        if ($LASTEXITCODE -eq 0 -and $v) { return @{ Exe = $exe; Version = "$v".Trim().Split(' ')[0] } }
    }
    return $null
}

W-Step 'Localizando OpenSSL...'
$ssl = Find-OpenSSL
if ($ssl) {
    W-Ok "OpenSSL $($ssl.Version) -> $($ssl.Exe)"
} else {
    W-Warn 'OpenSSL no esta en PATH ni en las rutas habituales (ShiningLight no lo anade al PATH).'

    # Intentar instalarlo con winget (una sola vez) y refescar PATH en la sesion actual
    if (-not $NoWinget -and (Get-Command winget -ErrorAction SilentlyContinue)) {
        W-Step 'Instalando ShiningLight.OpenSSL.Light con winget...'
        try {
            & winget install --id ShiningLight.OpenSSL.Light --exact `
                --accept-source-agreements --accept-package-agreements 2>&1 | Out-Host
            Refresh-PathFromRegistry
            $ssl = Find-OpenSSL
            if ($ssl) { W-Ok "OpenSSL $($ssl.Version) disponible tras la instalacion -> $($ssl.Exe)" }
        } catch {
            W-Warn "winget no pudo instalar OpenSSL: $($_.Exception.Message)"
        }
    }

    if (-not $ssl) {
        W-Step 'Comprobando alternativa sin OpenSSL externo: modulo Python cryptography...'
        $hasCrypto = $false
        & $pyExe -c 'import cryptography' 2>$null
        if ($LASTEXITCODE -eq 0) { $hasCrypto = $true }
        if (-not $hasCrypto) {
            W-Step 'Instalando cryptography en el entorno Python...'
            & $pyExe -m pip install --quiet --disable-pip-version-check cryptography 2>&1 | Out-Host
            & $pyExe -c 'import cryptography' 2>$null
            $hasCrypto = ($LASTEXITCODE -eq 0)
        }
        if (-not $hasCrypto) {
            W-Err 'No se pudo localizar OpenSSL ni instalar cryptography.'
            W-Err 'Soluciones: reinicia PowerShell y vuelve a ejecutar este script, o ejecuta:'
            W-Err "  $pyExe -m pip install cryptography"
            W-Err '  o anade C:\Program Files\OpenSSL-Win64\bin al PATH del sistema.'
            exit 1
        }
        W-Ok 'cryptography disponible -> se generara el certificado ECDSA P-256 sin openssl.exe'
    }
}

# ------------------------------------------------------------------
# 5. Generar certificado ECDSA P-256 (si no existe o -Force)
# ------------------------------------------------------------------
$certsDir = Join-Path $root 'certs'
$keyFile  = Join-Path $certsDir 'ec-p256.key'
$crtFile  = Join-Path $certsDir 'ec-p256.crt'
if (-not (Test-Path -LiteralPath $certsDir)) { New-Item -ItemType Directory -Path $certsDir | Out-Null }

$needCert = $Force -or -not (Test-Path -LiteralPath $keyFile) -or -not (Test-Path -LiteralPath $crtFile)
if (-not $needCert) {
    W-Ok 'Certificado ECDSA P-256 existente (usa -Force para regenerarlo).'
} else {
    W-Step 'Generando clave privada ECDSA NIST P-256 (prime256v1) + certificado SHA-384...'
    $subject = '/CN=CB5-571 Recovery Console/O=Arena Local Security/C=US'
    $san     = 'subjectAltName=DNS:localhost,DNS:*.e2b.app,IP:127.0.0.1'
    $ku      = 'keyUsage=digitalSignature,keyEncipherment,keyAgreement'
    $eku     = 'extendedKeyUsage=serverAuth'

    if ($ssl) {
        $sslArgs = @(
            'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:prime256v1',
            '-nodes', '-sha384', '-days', '3650',
            '-subj', $subject,
            '-addext', $san, '-addext', $ku, '-addext', $eku,
            '-keyout', $keyFile, '-out', $crtFile
        )
        $out = & $ssl.Exe @sslArgs 2>&1
        if ($LASTEXITCODE -ne 0) {
            W-Err "openssl req fallo: $($out -join [Environment]::NewLine)"
            exit 1
        }
    } else {
        $pyScript = @'
import sys, datetime, ipaddress
from cryptography import x509
from cryptography.x509.oid import NameOID, ExtendedKeyUsageOID
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

key_path, crt_path = sys.argv[1], sys.argv[2]
key = ec.generate_private_key(ec.SECP256R1())
with open(key_path, "wb") as f:
    f.write(key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption()))

name = x509.Name([
    x509.NameAttribute(NameOID.COMMON_NAME, "CB5-571 Recovery Console"),
    x509.NameAttribute(NameOID.ORGANIZATION_NAME, "Arena Local Security"),
    x509.NameAttribute(NameOID.COUNTRY_NAME, "US"),
])
now = datetime.datetime.now(datetime.timezone.utc)
cert = (x509.CertificateBuilder()
    .subject_name(name).issuer_name(name)
    .public_key(key.public_key())
    .serial_number(x509.random_serial_number())
    .not_valid_before(now - datetime.timedelta(minutes=5))
    .not_valid_after(now + datetime.timedelta(days=3650))
    .add_extension(x509.SubjectAlternativeName([
        x509.DNSName("localhost"),
        x509.DNSName("*.e2b.app"),
        x509.IPAddress(ipaddress.ip_address("127.0.0.1")),
    ]), critical=False)
    .add_extension(x509.KeyUsage(
        digital_signature=True, content_commitment=False,
        key_encipherment=True, data_encipherment=False,
        key_agreement=True, key_cert_sign=False, crl_sign=False,
        encipher_only=False, decipher_only=False), critical=True)
    .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), critical=False)
    .sign(key, hashes.SHA384()))
with open(crt_path, "wb") as f:
    f.write(cert.public_bytes(serialization.Encoding.PEM))
print("certificado ECDSA P-256 generado")
'@
        $tmpPy = Join-Path $env:TEMP 'yuna_gen_cert.py'
        Set-Content -LiteralPath $tmpPy -Value $pyScript -Encoding UTF8
        try {
            $out = & $pyExe $tmpPy $keyFile $crtFile 2>&1
            if ($LASTEXITCODE -ne 0) { throw ($out -join [Environment]::NewLine) }
        } finally {
            Remove-Item -LiteralPath $tmpPy -ErrorAction SilentlyContinue
        }
    }
    if (-not ((Test-Path -LiteralPath $keyFile) -and (Test-Path -LiteralPath $crtFile))) {
        W-Err 'No se generaron los ficheros de certificado.'
        exit 1
    }
    W-Ok 'certs/ec-p256.key y certs/ec-p256.crt generados (ECDSA P-256 / ecdsa-with-SHA384).'
}

# Restringir permisos de la clave privada a solo el usuario actual
try {
    if (Get-Command icacls -ErrorAction SilentlyContinue) {
        $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
        & icacls $keyFile /inheritance:r /grant "${me}:F" 2>$null | Out-Null
        W-Ok "Permisos de la clave privada restringidos a $me"
    }
} catch {
    W-Warn 'No se pudieron ajustar los permisos ACL de la clave privada.'
}

# ------------------------------------------------------------------
# 6. Crear lanzadores start.bat / start.ps1
# ------------------------------------------------------------------
$bat = @"
@echo off
cd /d "%~dp0"
set PORT=$Port
if exist ".vent\Scripts\python.exe" (
    ".vent\Scripts\python.exe" server.py
) else (
    py -$Python server.py
)
pause
"@
$ps1 = @"
`$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath (Split-Path -Parent `$MyInvocation.MyCommand.Path)
`$env:PORT = '$Port'
if (Test-Path -LiteralPath '.\$Venv\Scripts\python.exe') {
    & '.\$Venv\Scripts\python.exe' server.py
} else {
    & py -$Python server.py
}
"@
Set-Content -LiteralPath (Join-Path $root 'start.bat') -Value $bat -Encoding ASCII
Set-Content -LiteralPath (Join-Path $root 'start.ps1') -Value $ps1 -Encoding UTF8
W-Ok "Lanzadores creados: start.bat (doble clic) y start.ps1 · puerto $Port"

# ------------------------------------------------------------------
# 7. Verificacion rapida del certificado y del servidor
# ------------------------------------------------------------------
W-Step 'Verificando certificado...'
if ($ssl) {
    $info = & $ssl.Exe x509 -in $crtFile -noout -text 2>$null
    $alg  = ($info | Select-String -Pattern 'Public Key Algorithm:').ToString().Trim()
    $curve = ($info | Select-String -Pattern 'ASN1 OID:').ToString().Trim()
    $sig  = ($info | Select-String -Pattern 'Signature Algorithm:' | Select-Object -First 1).ToString().Trim()
    W-Ok "$alg | $curve | $sig"
} else {
    & $pyExe -c "import ssl; c=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain(r'$crtFile', r'$keyFile'); print('[+] Certificado ECDSA cargado correctamente por Python ssl')"
}

Write-Host ''
Write-Host '  ==========================================================' -ForegroundColor Green
Write-Host '   INSTALACION COMPLETADA · YUNA CONSOLE LISTA             ' -ForegroundColor Green
Write-Host '  ==========================================================' -ForegroundColor Green
Write-Host "  Arrancar:  .\\start.bat   (o: pwsh -ExecutionPolicy Bypass -File .\\start.ps1)" -ForegroundColor Cyan
Write-Host "  Abrir:     https://localhost:$Port" -ForegroundColor Cyan
Write-Host '  Candado:   TLS 1.3 + ECDSA P-256 + ECDHE + AES-256-GCM' -ForegroundColor Cyan
Write-Host ''

if ($Launch) {
    W-Step 'Arrancando consola...'
    & $pyExe (Join-Path $root 'server.py')
}
