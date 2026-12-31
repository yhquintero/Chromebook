#Requires -Version 5.1
# =====================================================================
# YUNA CONSOLE - Instalador Windows (PowerShell 5.1+ / PowerShell 7+)
# ASCII-only a proposito: evita ParserError por codificacion en WinPS 5.1
# =====================================================================
# - Refresca PATH desde el Registro (necesario tras winget / MSI: ShiningLight
#   NO anade C:\Program Files\OpenSSL-Win64\bin al PATH y la sesion abierta
#   tampoco se refresca sola).
# - Localiza Python 3.12 (o el indicado con -Python) y crea .vent
# - Localiza openssl.exe en PATH o rutas habituales; si no existe, usa o
#   instala el modulo Python 'cryptography' (mismo certificado ECDSA P-256)
# - Asegura requirements.txt vacio (solo stdlib: sin pip obligatorio, npm, CDN)
# - Genera certs\<CertName>-key.pem y <CertName>-cert.pem (ECDSA P-256,
#   ecdsa-with-SHA384, SAN localhost / *.e2b.app / 127.0.0.1) si no existe,
#   o con -Force
# - Restringe la clave privada con icacls y crea start.bat / start.ps1
#
# Ejemplos
#   pwsh -ExecutionPolicy Bypass -File .\install.ps1
#   powershell -ExecutionPolicy Bypass -File .\install.ps1 -Force -Launch
#   pwsh -ExecutionPolicy Bypass -File .\install.ps1 -CertName ec-p256
# =====================================================================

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

function Step($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "[+] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "[!] $m" -ForegroundColor Yellow }
function Fail($m) { Write-Host "[x] $m" -ForegroundColor Red }

# Join-Path seguro: devuelve $null si falta la raiz (evita errores con env vars vacias)
function Jp($a, $b) { if ($a) { Join-Path $a $b } }

$root = if ($PSScriptRoot) { $PSScriptRoot }
        elseif ($MyInvocation.MyCommand.Path) { Split-Path -Parent $MyInvocation.MyCommand.Path }
        else { (Get-Location).Path }

Push-Location $root
try {

    Write-Host ''
    Write-Host '  ==========================================================' -ForegroundColor Magenta
    Write-Host '   YUNA CONSOLE - Instalador Windows - HTTPS ECDSA P-256    ' -ForegroundColor Magenta
    Write-Host '  ==========================================================' -ForegroundColor Magenta
    Write-Host ''

    # -------------------------------------------------------------
    # 0) Refrescar PATH desde el Registro
    # -------------------------------------------------------------
    function Refresh-PathFromRegistry {
        $machine  = [Environment]::GetEnvironmentVariable('Path', 'Machine')
        $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
        $combined = @($machine, $userPath, $env:PATH) -join ';'
        $list = $combined -split ';' |
            Where-Object { $_ -and ($_.Trim() -ne '') } |
            ForEach-Object { $_.Trim().TrimEnd('\') } |
            Select-Object -Unique
        $env:PATH = ($list -join [IO.Path]::PathSeparator)
    }

    Step 'Refrescando PATH desde el Registro (Machine + User)...'
    Refresh-PathFromRegistry

    # -------------------------------------------------------------
    # 1) Python
    # -------------------------------------------------------------
    Step "Localizando Python $Python..."

    $pyExe    = $null
    $pyPrefix = @()
    $pyVer    = ''
    $probe    = 'import sys; print(sys.executable + "|" + ".".join(map(str, sys.version_info[:3])))'

    $pyCandidates = @(
        @{ Exe = 'py';            Prefix = @("-$Python") },
        @{ Exe = 'py';            Prefix = @('-3') },
        @{ Exe = "python$Python"; Prefix = @() },
        @{ Exe = 'python3';       Prefix = @() },
        @{ Exe = 'python';        Prefix = @() }
    )
    foreach ($c in $pyCandidates) {
        if (-not (Get-Command $c.Exe -ErrorAction SilentlyContinue)) { continue }
        $pre = $c.Prefix
        $out = ''
        try { $out = (& $c.Exe @pre -c $probe 2>$null) -join '' } catch { $out = '' }
        if (-not $out) { continue }
        $bits = "$out".Trim() -split '\|'
        if ($bits.Count -ge 2 -and (Test-Path -LiteralPath $bits[0])) {
            $pyExe    = $bits[0]
            $pyPrefix = $c.Prefix
            $pyVer    = $bits[1]
            Ok ("{0} {1} -> Python {2}" -f $c.Exe, (($c.Prefix) -join ' '), $pyVer)
            break
        }
    }
    if (-not $pyExe) {
        Fail "Python $Python no encontrado. Descargalo de https://www.python.org/downloads/ y marca 'Add python.exe to PATH'."
        exit 1
    }

    # -------------------------------------------------------------
    # 2) OpenSSL (PATH + rutas conocidas + winget + cryptography)
    # -------------------------------------------------------------
    function Find-OpenSSL {
        $cmd = Get-Command openssl -ErrorAction SilentlyContinue
        if ($cmd) {
            $v = ''
            try { $v = (& $cmd.Source version 2>$null) -join '' } catch { $v = '' }
            if ($LASTEXITCODE -eq 0 -and $v) {
                return @{ Exe = $cmd.Source; Version = ("$v".Trim() -split '\s+')[0] }
            }
        }

        $pf    = $env:ProgramFiles
        $pf86  = ${env:ProgramFiles(x86)}
        $local = $env:LOCALAPPDATA
        $pgd   = $env:ProgramData

        $cands = New-Object System.Collections.Generic.List[string]
        $cands.Add((Jp $pf    'OpenSSL-Win64\bin\openssl.exe'))
        $cands.Add((Jp $pf    'OpenSSL-Win32\bin\openssl.exe'))
        $cands.Add((Jp $pf    'OpenSSL\bin\openssl.exe'))
        $cands.Add((Jp $pf86  'OpenSSL-Win32\bin\openssl.exe'))
        $cands.Add((Jp $pf86  'OpenSSL-Win64\bin\openssl.exe'))
        $cands.Add((Jp $local 'Programs\OpenSSL-Win64\bin\openssl.exe'))
        $cands.Add((Jp $local 'Microsoft\WinGet\Links\openssl.exe'))
        $cands.Add((Jp $pgd   'chocolatey\bin\openssl.exe'))
        $cands.Add((Jp $local 'scoop\apps\openssl\current\bin\openssl.exe'))
        $cands.Add((Jp $pf    'Git\usr\bin\openssl.exe'))
        $cands.Add((Jp $pf    'Git\mingw64\bin\openssl.exe'))
        $cands.Add((Jp $pf86  'Git\usr\bin\openssl.exe'))
        $cands.Add('C:\msys64\usr\bin\openssl.exe')
        $cands.Add('C:\msys64\mingw64\bin\openssl.exe')
        $cands.Add('C:\openssl\bin\openssl.exe')

        # Carpetas OpenSSL* bajo Program Files (p. ej. OpenSSL-Win64, OpenSSL_v3)
        foreach ($base in @($pf, $pf86)) {
            if (-not $base -or -not (Test-Path -LiteralPath $base)) { continue }
            $dirs = @(Get-ChildItem -LiteralPath $base -Directory -Filter 'OpenSSL*' -ErrorAction SilentlyContinue)
            foreach ($dir in $dirs) { $cands.Add((Join-Path $dir.FullName 'bin\openssl.exe')) }
        }

        foreach ($exe in $cands) {
            if (-not $exe -or -not (Test-Path -LiteralPath $exe)) { continue }
            $v = ''
            try { $v = (& $exe version 2>$null) -join '' } catch { $v = '' }
            if ($LASTEXITCODE -eq 0 -and $v) {
                return @{ Exe = $exe; Version = ("$v".Trim() -split '\s+')[0] }
            }
        }
        return $null
    }

    Step 'Localizando OpenSSL...'
    $ssl = Find-OpenSSL
    if ($ssl) {
        Ok ("OpenSSL {0} -> {1}" -f $ssl.Version, $ssl.Exe)
    } else {
        Warn 'OpenSSL no esta en PATH ni en las rutas habituales (ShiningLight no lo anade al PATH).'

        if (-not $NoWinget -and (Get-Command winget -ErrorAction SilentlyContinue)) {
            Step 'Intentando instalar ShiningLight.OpenSSL.Light con winget...'
            try {
                & winget install --id ShiningLight.OpenSSL.Light --exact `
                    --accept-source-agreements --accept-package-agreements 2>&1 | Out-Host
            } catch {
                Warn ("winget devolvio: {0}" -f $_.Exception.Message)
            }
            Refresh-PathFromRegistry
            $ssl = Find-OpenSSL
            if ($ssl) { Ok ("OpenSSL {0} disponible tras winget -> {1}" -f $ssl.Version, $ssl.Exe) }
        }

        if (-not $ssl) {
            Step 'Alternativa sin openssl.exe: modulo Python cryptography...'
            $hasCrypto = $false
            try { & $pyExe -c 'import cryptography' 2>$null; $hasCrypto = ($LASTEXITCODE -eq 0) } catch { $hasCrypto = $false }
            if (-not $hasCrypto) {
                Step 'Instalando cryptography...'
                try { & $pyExe -m pip install --quiet --disable-pip-version-check cryptography 2>&1 | Out-Host } catch { Warn 'pip fallo.' }
                try { & $pyExe -c 'import cryptography' 2>$null; $hasCrypto = ($LASTEXITCODE -eq 0) } catch { $hasCrypto = $false }
            }
            if (-not $hasCrypto) {
                Fail 'No se pudo localizar OpenSSL ni instalar cryptography.'
                Fail 'Opciones: reinicia PowerShell y reintenta, o ejecuta:'
                Fail ("   {0} -m pip install cryptography" -f $pyExe)
                Fail '   o anade C:\Program Files\OpenSSL-Win64\bin al PATH del sistema.'
                exit 1
            }
            Ok 'cryptography disponible -> certificado ECDSA P-256 sin openssl.exe'
        }
    }

    # -------------------------------------------------------------
    # 3) Virtualenv .vent
    # -------------------------------------------------------------
    if (-not $NoVenv) {
        Step "Preparando entorno virtual '$VenvDir'..."
        $venvPy = Jp (Join-Path $root $VenvDir) 'Scripts\python.exe'
        if ($venvPy -and (Test-Path -LiteralPath $venvPy)) {
            Warn "'$VenvDir' ya existe; no se recrea."
            $pyExe = $venvPy
        } else {
            $venvArgs = @($pyPrefix) + @('-m', 'venv', $VenvDir)
            try { & $pyExe @venvArgs 2>&1 | Out-Null } catch { Warn ("venv: {0}" -f $_.Exception.Message) }
            if ($venvPy -and (Test-Path -LiteralPath $venvPy)) {
                Ok "Venv creado en '$VenvDir'."
                $pyExe = $venvPy
            } else {
                Warn 'No se pudo crear el venv; se usara el Python del sistema.'
            }
        }
    } else {
        Warn 'Entorno virtual omitido (-NoVenv).'
    }

    # -------------------------------------------------------------
    # 4) requirements.txt (vacio: solo stdlib)
    # -------------------------------------------------------------
    Step 'Asegurando requirements.txt...'
    $reqPath = Join-Path $root 'requirements.txt'
    if (-not (Test-Path -LiteralPath $reqPath)) {
        $reqText = @(
            '# Proyecto sin dependencias obligatorias de Python (solo stdlib).',
            '# Requiere Python 3.12 y, para generar el certificado ECDSA P-256:',
            '#   - OpenSSL (openssl.exe en PATH o en C:\Program Files\OpenSSL-Win64\bin)',
            '#   - o bien: pip install cryptography  (respaldo usado por install.ps1)',
            '# Sin pip install obligatorio, sin npm y sin CDN.'
        ) -join "`r`n"
        Set-Content -LiteralPath $reqPath -Value $reqText -Encoding ASCII
        Ok 'requirements.txt creado.'
    } else {
        Warn 'requirements.txt ya existe.'
    }

    # -------------------------------------------------------------
    # 5) Certificado ECDSA P-256 (SHA-384 + SAN)
    # -------------------------------------------------------------
    Step 'Verificando certificado ECDSA P-256...'
    $certDirAbs = Join-Path $root $CertDir
    if (-not (Test-Path -LiteralPath $certDirAbs)) { New-Item -ItemType Directory -Path $certDirAbs -Force | Out-Null }
    $keyPath  = Join-Path $certDirAbs ($CertName + '-key.pem')
    $certPath = Join-Path $certDirAbs ($CertName + '-cert.pem')

    if ((-not $Force) -and (Test-Path -LiteralPath $keyPath) -and (Test-Path -LiteralPath $certPath)) {
        Warn "Certificado ya presente en '$CertDir'; no se regenera (usa -Force)."
    } else {
        Step 'Generando clave privada ECDSA NIST P-256 (prime256v1)...'
        $names = @($CommonName, 'localhost') | Where-Object { $_ } | Select-Object -Unique
        $san = 'subjectAltName=' + (($names | ForEach-Object { 'DNS:' + $_ }) -join ',') + ',DNS:*.e2b.app,IP:127.0.0.1'
        $ku  = 'keyUsage=digitalSignature,keyEncipherment,keyAgreement'
        $eku = 'extendedKeyUsage=serverAuth'
        $dn  = '/CN=' + $CommonName + '/O=Arena Local Security/C=US'

        if ($ssl) {
            $sslArgs = @(
                'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:prime256v1',
                '-nodes', '-sha384', '-days', "$CertDays", '-subj', $dn,
                '-addext', $san, '-addext', $ku, '-addext', $eku,
                '-keyout', $keyPath, '-out', $certPath
            )
            $out = ''
            try { $out = (& $ssl.Exe @sslArgs 2>$null) -join "`n" } catch { $out = $_.Exception.Message }
            if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $keyPath)) {
                # Fallback para OpenSSL < 1.1.1 (sin -addext)
                Warn 'Reintentando sin -addext (OpenSSL antiguo)...'
                $sslArgs = @(
                    'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:prime256v1',
                    '-nodes', '-days', "$CertDays", '-subj', ('/CN=' + $CommonName),
                    '-keyout', $keyPath, '-out', $certPath
                )
                try { $out = (& $ssl.Exe @sslArgs 2>$null) -join "`n" } catch { $out = $_.Exception.Message }
                if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $keyPath)) { Fail 'Error generando certificado con openssl.exe.'; exit 1 }
                Warn 'Certificado generado SIN SANs (OpenSSL < 1.1.1).'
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
dns = []
for d in (cn, "localhost", "*.e2b.app"):
    if d and d not in dns:
        dns.append(d)
subj_alt = [x509.DNSName(d) for d in dns] + [x509.IPAddress(ipaddress.ip_address("127.0.0.1"))]
now = datetime.datetime.now(datetime.timezone.utc)
cert = (x509.CertificateBuilder()
    .subject_name(name).issuer_name(name)
    .public_key(key.public_key())
    .serial_number(x509.random_serial_number())
    .not_valid_before(now - datetime.timedelta(minutes=5))
    .not_valid_after(now + datetime.timedelta(days=days))
    .add_extension(x509.SubjectAlternativeName(subj_alt), critical=False)
    .add_extension(x509.KeyUsage(
        digital_signature=True, content_commitment=False,
        key_encipherment=True, data_encipherment=False,
        key_agreement=True, key_cert_sign=False, crl_sign=False,
        encipher_only=False, decipher_only=False), critical=True)
    .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), critical=False)
    .sign(key, hashes.SHA384()))
with open(crt_path, "wb") as f:
    f.write(cert.public_bytes(serialization.Encoding.PEM))
print("[+] Certificado ECDSA P-256 generado con cryptography")
'@
            $tmpPy = Join-Path $env:TEMP 'yuna_gen_cert.py'
            Set-Content -LiteralPath $tmpPy -Value $pyScript -Encoding ASCII
            try {
                $out = ''
                try { $out = (& $pyExe $tmpPy $keyPath $certPath $CommonName "$CertDays" 2>&1) -join "`n" } catch { $out = $_.Exception.Message }
                if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $keyPath)) {
                    Fail 'Error generando certificado con cryptography.'
                    Fail ("Detalle: " + ($out -replace "`r?`n", ' | '))
                    exit 1
                }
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

    # -------------------------------------------------------------
    # 5b) Permisos NTFS de la clave privada
    # -------------------------------------------------------------
    try {
        if (Get-Command icacls -ErrorAction SilentlyContinue) {
            $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
            & icacls $keyPath /inheritance:r /grant ($me + ':F') 2>$null | Out-Null
            Ok "Permisos de la clave restringidos a $me"
        }
    } catch {
        Warn 'No se pudieron ajustar los permisos ACL de la clave privada.'
    }

    # -------------------------------------------------------------
    # 6) Lanzadores start.bat / start.ps1
    # -------------------------------------------------------------
    $bat = '@echo off' + "`r`n" +
           'cd /d "%~dp0"' + "`r`n" +
           'set PORT=' + $Port + "`r`n" +
           'if exist "' + $VenvDir + '\Scripts\python.exe" (' + "`r`n" +
           '    "' + $VenvDir + '\Scripts\python.exe" server.py' + "`r`n" +
           ') else (' + "`r`n" +
           '    py -' + $Python + ' server.py' + "`r`n" +
           ')' + "`r`n" +
           'pause'
    Set-Content -LiteralPath (Join-Path $root 'start.bat') -Value $bat -Encoding ASCII

    $ps1 = "`$ErrorActionPreference = 'Stop'" + "`r`n" +
           'Set-Location -LiteralPath (Split-Path -Parent $MyInvocation.MyCommand.Path)' + "`r`n" +
           "`$env:PORT = '" + $Port + "'" + "`r`n" +
           'if (Test-Path -LiteralPath ".\' + $VenvDir + '\Scripts\python.exe") {' + "`r`n" +
           '    & ".\' + $VenvDir + '\Scripts\python.exe" server.py' + "`r`n" +
           '} else {' + "`r`n" +
           '    & py -' + $Python + ' server.py' + "`r`n" +
           '}'
    Set-Content -LiteralPath (Join-Path $root 'start.ps1') -Value $ps1 -Encoding ASCII
    Ok "Lanzadores creados: start.bat y start.ps1 (puerto $Port)"

    # -------------------------------------------------------------
    # 7) Verificacion y resumen
    # -------------------------------------------------------------
    Step 'Verificando certificado...'
    $pyCheck = "import ssl;c=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER);c.load_cert_chain(r'$certPath',r'$keyPath');print('[+] Certificado ECDSA valido para TLS (Python ssl)')"
    try {
        $res = (& $pyExe -c $pyCheck 2>&1) -join "`n"
        if ($LASTEXITCODE -eq 0) { Ok ("$res") } else { Fail ('El certificado no cargo: ' + $res) }
    } catch {
        Warn 'No se pudo verificar el certificado con Python ssl.'
    }
    if ($ssl) {
        $txt = ''
        try { $txt = (& $ssl.Exe x509 -in $certPath -noout -text 2>$null) -join "`n" } catch { $txt = '' }
        if ($txt -match '(?m)^\s*Signature Algorithm:\s*(\S+)')       { $sigAlg = $Matches[1] } else { $sigAlg = '?' }
        if ($txt -match '(?m)^\s*Public Key Algorithm:\s*(\S+)')      { $pubAlg  = $Matches[1] } else { $pubAlg  = '?' }
        if ($txt -match '(?m)^\s*ASN1 OID:\s*(\S+)')                  { $crv     = $Matches[1] } else { $crv     = '?' }
        Ok ("openssl: $pubAlg / $crv / $sigAlg")
    }

    Write-Host ''
    Ok 'Instalacion completada.'
    Write-Host ("  Python : {0}" -f $pyExe)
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

}
finally {
    Pop-Location
}
