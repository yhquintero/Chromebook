#Requires -Version 5.1
<#
.SYNOPSIS
    Instalador del entorno .vent para YUNA CONSOLE (Windows, PowerShell 5.1+ / 7+).

.DESCRIPTION
    - Refresca PATH desde el Registro (soluciona OpenSSL instalado con winget,
      que no anade su carpeta bin al PATH de la sesion actual).
    - Verifica Python 3.12 (o el indicado con -Python).
    - Localiza OpenSSL por PATH o por rutas habituales de ShiningLight, WinGet,
      Chocolatey, Scoop, Git for Windows y MSYS2. Si no existe, instala/usa el
      modulo Python 'cryptography' y genera el mismo certificado ECDSA P-256.
    - Crea el virtualenv en la carpeta .vent (-VenvDir).
    - Asegura requirements.txt vacio (solo stdlib: sin pip install, npm ni CDN).
    - Genera certificado ECDSA P-256 autofirmado (SHA-384, SAN localhost /
      *.e2b.app / 127.0.0.1) si no existe o si se indica -Force.
    - Restringe los permisos de la clave privada con icacls.
    - Crea start.bat y start.ps1 para arrancar el servidor HTTPS.

.EXAMPLE
    pwsh -ExecutionPolicy Bypass -File .\install.ps1
    pwsh -ExecutionPolicy Bypass -File .\install.ps1 -Force -Launch
    pwsh -ExecutionPolicy Bypass -File .\install.ps1 -CertName ec-p256 -CertDays 3650
#>
[CmdletBinding()]
param(
    [string]$VenvDir    = '.vent',
    [string]$CertDir    = 'certs',
    [string]$CertName   = 'server',
    [int]   $CertDays   = 3650,
    [string]$CommonName = 'localhost',
    [string]$Python     = '3.12',
    [int]   $Port       = 8443,
    [switch]$Force,
    [switch]$NoVenv,
    [switch]$NoWinget,
    [switch]$Launch
)

$ErrorActionPreference = 'Stop'
    Instalador del entorno .vent.
.DESCRIPTION
    - Verifica Python 3.12 y OpenSSL (únicas dependencias).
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

    Write-Host ''
    Write-Host '  ==========================================================' -ForegroundColor Magenta
    Write-Host '   YUNA CONSOLE · Instalador Windows · HTTPS ECDSA P-256    ' -ForegroundColor Magenta
    Write-Host '  ==========================================================' -ForegroundColor Magenta
    Write-Host ''

    # ─────────────────────────────────────────────
    # 0) Refrescar PATH desde el Registro
    #    (winget / MSI no actualizan el PATH del proceso ya abierto)
    # ─────────────────────────────────────────────
    function Refresh-PathFromRegistry {
        $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
        $userEnv = [Environment]::GetEnvironmentVariable('Path', 'User')
        $combined = @($machine, $userEnv, $env:PATH) -join ';'
        $parts = $combined -split ';' |
            Where-Object { $_ -and ($_.Trim() -ne '') } |
            ForEach-Object { $_.Trim().TrimEnd('\') } |
            Select-Object -Unique
        $env:PATH = $parts -join [IO.Path]::PathSeparator
    }

    Step 'Refrescando PATH desde el Registro (Machine + User)...'
    Refresh-PathFromRegistry

    # ─────────────────────────────────────────────
    # 1) Python
    # ─────────────────────────────────────────────
    Step "Localizando Python $Python..."

    $pyExe    = $null
    $pyPrefix = @()
    $pyVer    = ''

    $pyCandidates = @(
        @{ Exe = 'py';         Prefix = @("-$Python") },
        @{ Exe = 'py';         Prefix = @('-3') },
        @{ Exe = "python$Python"; Prefix = @() },
        @{ Exe = 'python3';    Prefix = @() },
        @{ Exe = 'python';     Prefix = @() }
    )
    foreach ($c in $pyCandidates) {
        if (-not (Get-Command $c.Exe -ErrorAction SilentlyContinue)) { continue }
        $p = $c.Prefix
        $out = & $c.Exe @p -c 'import sys; print(sys.executable + "|" + ".".join(map(str, sys.version_info[:3])))' 2>$null
        if ($LASTEXITCODE -eq 0 -and $out) {
            $parts = "$out".Trim().Split('|')
            if ($parts.Count -ge 2 -and (Test-Path -LiteralPath $parts[0])) {
                $pyExe    = $parts[0]
                $pyPrefix = $c.Prefix
                $pyVer    = $parts[1]
                Ok ("{0} {1} -> Python {2}" -f $c.Exe, ($c.Prefix -join ' '), $pyVer)
                break
            }
        }
    }
    if (-not $pyExe) {
        Fail "Python $Python no encontrado. Instálalo en https://www.python.org/downloads/ (marca 'Add python.exe to PATH')."
    # ─────────────────────────────────────────────
    # 1) Python 3.11
    # ─────────────────────────────────────────────
    Step "Localizando Python 3.12..."
    $pyExe    = $null
    $pyPrefix = @()

    $candidates = @(
        @{ Exe = "py";         Prefix = @("-3.12") },
        @{ Exe = "python3.12"; Prefix = @() },
        @{ Exe = "python3";    Prefix = @() },
        @{ Exe = "python";     Prefix = @() }
    )

    foreach ($c in $candidates) {
        try {
            $p   = $c.Prefix
            $ver = & $c.Exe @p --version 2>&1
            if ($LASTEXITCODE -eq 0 -and "$ver" -match "Python 3\.12\.") {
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
    # 2) OpenSSL (PATH + rutas conocidas + winget + cryptography)
    # ─────────────────────────────────────────────
    function Find-OpenSSL {
        $cmd = Get-Command openssl -ErrorAction SilentlyContinue
        if ($cmd) {
            $v = & $cmd.Source version 2>$null
            if ($LASTEXITCODE -eq 0 -and $v) {
                return @{ Exe = $cmd.Source; Version = "$v".Trim().Split(' ')[0] }
            }
        }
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
        )
        foreach ($base in @($pf, $pf86)) {
            if ($base -and (Test-Path -LiteralPath $base)) {
                Get-ChildItem -LiteralPath $base -Directory -Filter 'OpenSSL*' -ErrorAction SilentlyContinue | ForEach-Object {
                    $hit = Join-Path $_.FullName 'bin\openssl.exe'
                    if (Test-Path -LiteralPath $hit) { $cands += $hit }
                }
            }
        }
        foreach ($exe in ($cands | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique)) {
            $v = & $exe version 2>$null
            if ($LASTEXITCODE -eq 0 -and $v) {
                return @{ Exe = $exe; Version = "$v".Trim().Split(' ')[0] }
            }
        }
        return $null
    }

    Step 'Localizando OpenSSL...'
    $ssl = Find-OpenSSL
    if ($ssl) {
        Ok ("OpenSSL {0} -> {1}" -f $ssl.Version, $ssl.Exe)
    } else {
        Warn 'OpenSSL no está en PATH ni en las rutas habituales (ShiningLight NO lo añade al PATH).'

        if (-not $NoWinget -and (Get-Command winget -ErrorAction SilentlyContinue)) {
            Step 'Intentando instalar ShiningLight.OpenSSL.Light con winget...'
            try {
                & winget install --id ShiningLight.OpenSSL.Light --exact `
                    --accept-source-agreements --accept-package-agreements 2>&1 | Out-Host
                Refresh-PathFromRegistry
                $ssl = Find-OpenSSL
                if ($ssl) { Ok ("OpenSSL {0} disponible tras winget -> {1}" -f $ssl.Version, $ssl.Exe) }
            } catch {
                Warn ("winget no pudo instalar OpenSSL: {0}" -f $_.Exception.Message)
            }
        }

        if (-not $ssl) {
            Step 'Comprobando alternativa sin openssl.exe: módulo Python cryptography...'
            $hasCrypto = $false
            & $pyExe -c 'import cryptography' 2>$null
            if ($LASTEXITCODE -eq 0) { $hasCrypto = $true }
            if (-not $hasCrypto) {
                Step 'Instalando cryptography en el entorno Python...'
                & $pyExe -m pip install --quiet --disable-pip-version-check cryptography 2>&1 | Out-Host
                & $pyExe -c 'import cryptography' 2>$null
                $hasCrypto = ($LASTEXITCODE -eq 0)
            }
            if (-not $hasCrypto) {
                Fail 'No se pudo localizar OpenSSL ni instalar cryptography.'
                Fail 'Soluciones: reinicia PowerShell y reintenta, o ejecuta:'
                Fail ("  {0} -m pip install cryptography" -f $pyExe)
                Fail '  o agrega C:\Program Files\OpenSSL-Win64\bin al PATH del sistema.'
                exit 1
            }
            Ok 'cryptography disponible -> certificado ECDSA P-256 sin openssl.exe'
        }
    }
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
    $venvPy = Join-Path (Join-Path $root $VenvDir) 'Scripts\python.exe'
    if (-not $NoVenv) {
        Step "Preparando entorno virtual '$VenvDir'..."
        if (Test-Path -LiteralPath $venvPy) {
            Warn "'$VenvDir' ya existe; no se recrea."
            $pyExe = $venvPy
        } else {
            $venvArgs = @($pyPrefix) + @('-m', 'venv', $VenvDir)
            & $pyExe @venvArgs
            if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $venvPy)) {
                Warn 'No se pudo crear el venv; se usará el Python del sistema.'
            } else {
                Ok "Venv creado en '$VenvDir'."
                $pyExe = $venvPy
            }
        }
    } else {
        Warn 'Entorno virtual omitido (-NoVenv).'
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
    Step 'Asegurando requirements.txt...'
    $reqPath = Join-Path $root 'requirements.txt'
    if (-not (Test-Path -LiteralPath $reqPath)) {
        @"
# Proyecto sin dependencias obligatorias de Python (solo stdlib).
# Requiere Python 3.12 y, para generar el certificado ECDSA P-256:
#   - OpenSSL (openssl.exe en PATH o en C:\Program Files\OpenSSL-Win64\bin)
#   - o bien: pip install cryptography  (usado como respaldo por install.ps1)
# Sin pip install obligatorio, sin npm y sin CDN.
"@ | Set-Content -LiteralPath $reqPath -Encoding UTF8
        Ok 'requirements.txt creado.'
    } else {
        Warn 'requirements.txt ya existe.'
    }

    # ─────────────────────────────────────────────
    # 5) Certificado ECDSA P-256 (SHA-384 + SAN)
    # ─────────────────────────────────────────────
    Step 'Verificando certificado ECDSA P-256...'
    $certDirAbs = Join-Path $root $CertDir
    if (-not (Test-Path -LiteralPath $certDirAbs)) { New-Item -ItemType Directory -Path $certDirAbs -Force | Out-Null }
    $keyPath  = Join-Path $certDirAbs "$CertName-key.pem"
    $certPath = Join-Path $certDirAbs "$CertName-cert.pem"

    if ((-not $Force) -and (Test-Path -LiteralPath $keyPath) -and (Test-Path -LiteralPath $certPath)) {
        Warn "Certificado ya presente en '$CertDir'; no se regenera (usa -Force para forzar)."
    } else {
        Step 'Generando clave privada ECDSA NIST P-256 (prime256v1)...'
        $san = "subjectAltName=DNS:$CommonName,DNS:localhost,DNS:*.e2b.app,IP:127.0.0.1"
        $ku  = 'keyUsage=digitalSignature,keyEncipherment,keyAgreement'
        $eku = 'extendedKeyUsage=serverAuth'

        if ($ssl) {
            $sslArgs = @(
                'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:prime256v1',
                '-nodes', '-sha384', '-days', "$CertDays",
                '-subj', "/CN=$CommonName/O=Arena Local Security/C=US",
                '-addext', $san, '-addext', $ku, '-addext', $eku,
                '-keyout', $keyPath, '-out', $certPath
            )
            $out = & $ssl.Exe @sslArgs 2>&1
            if ($LASTEXITCODE -ne 0) {
                # Fallback para OpenSSL < 1.1.1 (sin -addext)
                $sslArgs = @(
                    'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:prime256v1',
                    '-nodes', '-days', "$CertDays", '-subj', "/CN=$CommonName",
                    '-keyout', $keyPath, '-out', $certPath
                )
                $out = & $ssl.Exe @sslArgs 2>&1
                if ($LASTEXITCODE -ne 0) { Fail ("Error generando certificado: {0}" -f ($out -join "`n")); exit 1 }
                Warn 'Certificado generado SIN SANs (OpenSSL antiguo < 1.1.1).'
            }
        } else {
            $pyScript = @'
import sys, datetime, ipaddress
from cryptography import x509
from cryptography.x509.oid import NameOID, ExtendedKeyUsageOID
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

key_path, crt_path, cn, days = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
key = ec.generate_private_key(ec.SECP256R1())
with open(key_path, "wb") as f:
    f.write(key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption()))

name = x509.Name([
    x509.NameAttribute(NameOID.COMMON_NAME, cn),
    x509.NameAttribute(NameOID.ORGANIZATION_NAME, "Arena Local Security"),
    x509.NameAttribute(NameOID.COUNTRY_NAME, "US"),
])
now = datetime.datetime.now(datetime.timezone.utc)
cert = (x509.CertificateBuilder()
    .subject_name(name).issuer_name(name)
    .public_key(key.public_key())
    .serial_number(x509.random_serial_number())
    .not_valid_before(now - datetime.timedelta(minutes=5))
    .not_valid_after(now + datetime.timedelta(days=days))
    .add_extension(x509.SubjectAlternativeName([
        x509.DNSName(cn), x509.DNSName("localhost"),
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
'@
            $tmpPy = Join-Path $env:TEMP 'yuna_gen_cert.py'
            Set-Content -LiteralPath $tmpPy -Value $pyScript -Encoding UTF8
            try {
                $out = & $pyExe $tmpPy $keyPath $certPath $CommonName "$CertDays" 2>&1
                if ($LASTEXITCODE -ne 0) { throw ($out -join "`n") }
            } finally {
                Remove-Item -LiteralPath $tmpPy -ErrorAction SilentlyContinue
            }
        }
        if (-not ((Test-Path -LiteralPath $keyPath) -and (Test-Path -LiteralPath $certPath))) {
            Fail 'No se generaron los ficheros de certificado.'
            exit 1
        }
        Ok 'Certificado ECDSA P-256 (ecdsa-with-SHA384) generado.'
    }

    # Restringir ACL de la clave privada al usuario actual
    try {
        if (Get-Command icacls -ErrorAction SilentlyContinue) {
            $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
            & icacls $keyPath /inheritance:r /grant "${me}:F" 2>$null | Out-Null
            Ok "Permisos de la clave restringidos a $me"
        }
    } catch {
        Warn 'No se pudieron ajustar los permisos ACL de la clave privada.'
    }

    # ─────────────────────────────────────────────
    # 6) Lanzadores start.bat / start.ps1
    # ─────────────────────────────────────────────
    $bat = @"
@echo off
cd /d "%~dp0"
set PORT=$Port
if exist "$VenvDir\Scripts\python.exe" (
    "$VenvDir\Scripts\python.exe" server.py
) else (
    py -$Python server.py
)
pause
"@
    $ps1 = @"
`$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath (Split-Path -Parent `$MyInvocation.MyCommand.Path)
`$env:PORT = '$Port'
if (Test-Path -LiteralPath '.\$VenvDir\Scripts\python.exe') {
    & '.\$VenvDir\Scripts\python.exe' server.py
} else {
    & py -$Python server.py
}
"@
    Set-Content -LiteralPath (Join-Path $root 'start.bat') -Value $bat -Encoding ASCII
    Set-Content -LiteralPath (Join-Path $root 'start.ps1') -Value $ps1 -Encoding UTF8
    Ok "Lanzadores creados: start.bat y start.ps1 (puerto $Port)"

    # ─────────────────────────────────────────────
    # 7) Verificación y resumen
    # ─────────────────────────────────────────────
    Step 'Verificando certificado...'
    if ($ssl) {
        $info = & $ssl.Exe x509 -in $certPath -noout -text 2>$null
        $alg  = ($info | Select-String -Pattern 'Public Key Algorithm:').ToString().Trim()
        $curve = ($info | Select-String -Pattern 'ASN1 OID:').ToString().Trim()
        $sig  = ($info | Select-String -Pattern 'Signature Algorithm:' | Select-Object -First 1).ToString().Trim()
        Ok "$alg | $curve | $sig"
    } else {
        & $pyExe -c "import ssl; c=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain(r'$certPath', r'$keyPath'); print('[+] Certificado ECDSA cargado correctamente por Python ssl')"
    }

    Write-Host ''
    Ok 'Instalación completada.'
    Step "Asegurando requirements.txt..."
    $reqPath = Join-Path $root "requirements.txt"
    if (-not (Test-Path -LiteralPath $reqPath)) {
        @"
# Proyecto sin dependencias externas de Python.
# Solo requiere:
#   - Python 3.12 (stdlib, sin pip install)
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
    Write-Host ("  Arrancar: .\start.bat  ->  https://localhost:{0}" -f $Port) -ForegroundColor Cyan
    Write-Host ("  Activar entorno -> .\{0}\Scripts\Activate.ps1" -f $VenvDir) -ForegroundColor Yellow
    Write-Host ''

    if ($Launch) {
        Step 'Arrancando consola...'
        & $pyExe (Join-Path $root 'server.py')
    }
    Write-Host ""
    Write-Host ("Activar entorno ->  .\{0}\Scripts\Activate.ps1" -f $VenvDir) -ForegroundColor Yellow

}
finally {
    Pop-Location
}
}
