#!/usr/bin/env python3
"""
Consola de Recuperación CB5-571 (YUNA) — Servidor HTTPS con ECDSA P-256
=======================================================================
Python 3 estándar + OpenSSL. Sin dependencias externas, sin telemetría,
sin endpoints de escritura: todo el procesamiento ocurre en el navegador.

Diseño de transporte:
  - Si el cliente habla TLS (primer byte 0x16): TLS 1.3 / 1.2 con
    certificado ECDSA prime256v1 (curva elíptica NIST P-256),
    intercambio ECDHE sobre P-256 y suites AEAD únicamente.
  - Si el cliente habla HTTP plano (p. ej. el proxy de vista previa que
    termina TLS con certificado de confianza): se sirve el mismo contenido
    con HSTS y CSP estrictos; en acceso directo local se redirige a HTTPS.
"""
import http.server
import mimetypes
import os
import socket
import ssl
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
CERTS = ROOT / "certs"
# Acepta tanto la convencion de install.ps1 (server-*.pem) como ec-p256.*
KEY = CERTS / "server-key.pem"
CRT = CERTS / "server-cert.pem"
# install.ps1 puede elegir otro prefijo (-CertName); se comunica por variable.
_cert_name = (os.environ.get("YUNA_CERT_NAME") or "").strip()
if _cert_name and _cert_name.lower() not in ("server",):
    KEY = CERTS / f"{_cert_name}-key.pem"
    CRT = CERTS / f"{_cert_name}-cert.pem"
# Autoridad de certificacion local: el certificado del servidor se emite con
# ella y, al instalar yuna-ca.pem en el almacen de raices de Windows, el
# navegador muestra el candado completo (igual que mkcert / devcert).
CA_KEY = CERTS / "yuna-ca-key.pem"
CA_CRT = CERTS / "yuna-ca.pem"
CA_CN = "YUNA Local CA"
PORT = int(os.environ.get("PORT", "8443"))
HOST = "0.0.0.0"
# El HSTS sobre un certificado autofirmado local es una trampa: en cuanto el
# navegador lo cachea, oculta el enlace "Avanzada > continuar" y bloquea tu
# propia consola (NET::ERR_CERT_AUTHORITY_INVALID permanente). Va opt-in.
HSTS = os.environ.get("YUNA_HSTS", "").lower() not in ("", "0", "false", "no")


def _force_utf8_output():
    """Evita UnicodeEncodeError al redirigir la salida en Windows (cp1252/cp850)."""
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, OSError, ValueError):
            pass


_force_utf8_output()


def _env_int(name, default):
    try:
        val = int((os.environ.get(name) or "").strip())
        return val if 1 <= val <= 36500 else default
    except ValueError:
        return default


def _env_list(name, default):
    items = [x.strip() for x in (os.environ.get(name) or "").split(",") if x.strip()]
    return items or list(default)


# Hoja de vida corta (397 dias, politica actual de navegadores); CA a 10 anos.
# Tope de 825 dias: es el maximo que aceptan los navegadores para hojas emitidas por CA.
LEAF_DAYS = min(_env_int("YUNA_LEAF_DAYS", 397), 825)
CA_DAYS = _env_int("YUNA_CA_DAYS", 3650)
LEAF_CN = (os.environ.get("YUNA_LEAF_CN") or "CB5-571 Recovery Console").strip()
DNS_NAMES = _env_list("YUNA_SAN", ["localhost", "*.e2b.app"])
if "localhost" not in DNS_NAMES:
    DNS_NAMES.append("localhost")
IP_ADDRS = _env_list("YUNA_IPSAN", ["127.0.0.1"])


def _san_ext():
    items = [f"DNS:{d}" for d in DNS_NAMES] + [f"IP:{i}" for i in IP_ADDRS]
    return "subjectAltName=" + ",".join(items)


def _ossl(*args):
    return subprocess.run(["openssl", *args], check=True, capture_output=True)


def _ca_ready():
    return CA_KEY.exists() and CA_CRT.exists()


def _ensure_ca_openssl():
    """CA local ECDSA P-256 (10 anos). Es lo que convierte el candado en verde."""
    if _ca_ready() and _pair_loads(CA_KEY, CA_CRT):
        return True
    _drop(CA_KEY, CA_CRT)
    _ossl("ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", str(CA_KEY))
    os.chmod(CA_KEY, 0o600)
    _ossl("req", "-new", "-x509", "-key", str(CA_KEY), "-out", str(CA_CRT),
          "-days", str(CA_DAYS), "-sha384",
          "-subj", f"/CN={CA_CN}/O=Arena Local Security/C=US",
          "-addext", "basicConstraints=critical,CA:TRUE,pathlen:0",
          "-addext", "keyUsage=critical,digitalSignature,keyCertSign,cRLSign",
          "-addext", "subjectKeyIdentifier=hash")
    return _ca_ready()


def _issue_leaf_openssl():
    """Emite la hoja del servidor firmada por la CA local y escribe la cadena."""
    _ossl("ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", str(KEY))
    os.chmod(KEY, 0o600)
    csr = CERTS / "leaf.csr"
    leaf = CERTS / "leaf.pem"
    ext = CERTS / "leaf.cnf"
    ext.write_text(
        "basicConstraints=critical,CA:FALSE\n"
        "keyUsage=critical,digitalSignature,keyEncipherment\n"
        "extendedKeyUsage=serverAuth\n"
        "subjectKeyIdentifier=hash\n"
        "authorityKeyIdentifier=keyid,issuer\n"
        f"{_san_ext()}\n",
        encoding="ascii",
    )
    try:
        _ossl("req", "-new", "-key", str(KEY), "-out", str(csr),
              "-subj", f"/CN={LEAF_CN}/O=Arena Local Security/C=US")
        _ossl("x509", "-req", "-in", str(csr), "-out", str(leaf),
              "-CA", str(CA_CRT), "-CAkey", str(CA_KEY), "-CAcreateserial",
              "-days", str(LEAF_DAYS), "-sha384", "-extfile", str(ext))
        # Cadena completa (hoja + CA): el navegador valida sin depender de AIA/OCSP.
        CRT.write_bytes(leaf.read_bytes() + CA_CRT.read_bytes())
    finally:
        _drop(csr, leaf, ext, CERTS / "yuna-ca.srl")


def _selfsigned_leaf_openssl():
    """Respaldo si la CA no se puede crear (openssl < 1.1.1, sin -addext, etc.)."""
    _ossl("ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", str(KEY))
    os.chmod(KEY, 0o600)
    _ossl("req", "-new", "-x509", "-key", str(KEY), "-out", str(CRT),
          "-days", str(LEAF_DAYS), "-sha384",
          "-subj", f"/CN={LEAF_CN}/O=Arena Local Security/C=US",
          "-addext", _san_ext(),
          "-addext", "keyUsage=digitalSignature,keyEncipherment,keyAgreement",
          "-addext", "extendedKeyUsage=serverAuth")


def _generate_with_openssl():
    try:
        if _ensure_ca_openssl():
            _issue_leaf_openssl()
            return
    except (FileNotFoundError, OSError, subprocess.CalledProcessError):
        pass
    _selfsigned_leaf_openssl()


def _ensure_ca_cryptography():
    """CA local ECDSA P-256 usando la libreria 'cryptography' (sin openssl.exe)."""
    import datetime
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    from cryptography.x509.oid import NameOID

    if _ca_ready():
        try:
            prev = x509.load_pem_x509_certificate(CA_CRT.read_bytes())
            bc = prev.extensions.get_extension_for_class(x509.BasicConstraints).value
            if bc.ca and _pair_loads(CA_KEY, CA_CRT) and not _pair_expired(CA_CRT):
                return True
        except Exception:
            pass
        _drop(CA_KEY, CA_CRT)
    ca_key = ec.generate_private_key(ec.SECP256R1())
    CA_KEY.write_bytes(ca_key.private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption()))
    try:
        os.chmod(CA_KEY, 0o600)
    except OSError:
        pass
    name = x509.Name([
        x509.NameAttribute(NameOID.COMMON_NAME, CA_CN),
        x509.NameAttribute(NameOID.ORGANIZATION_NAME, "Arena Local Security"),
        x509.NameAttribute(NameOID.COUNTRY_NAME, "US"),
    ])
    now = datetime.datetime.now(datetime.timezone.utc)
    cert = (
        x509.CertificateBuilder()
        .subject_name(name).issuer_name(name)
        .public_key(ca_key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - datetime.timedelta(minutes=5))
        .not_valid_after(now + datetime.timedelta(days=CA_DAYS))
        .add_extension(x509.BasicConstraints(ca=True, path_length=0), critical=True)
        .add_extension(x509.KeyUsage(
            digital_signature=True, content_commitment=False,
            key_encipherment=False, data_encipherment=False,
            key_agreement=False, key_cert_sign=True, crl_sign=True,
            encipher_only=False, decipher_only=False), critical=True)
        .add_extension(x509.SubjectKeyIdentifier.from_public_key(ca_key.public_key()), critical=False)
        .sign(ca_key, hashes.SHA384())
    )
    CA_CRT.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
    return _ca_ready()


def _issue_leaf_cryptography():
    import datetime
    import ipaddress
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

    ca_key = serialization.load_pem_private_key(CA_KEY.read_bytes(), password=None)
    ca_cert = x509.load_pem_x509_certificate(CA_CRT.read_bytes())
    key = ec.generate_private_key(ec.SECP256R1())
    KEY.write_bytes(key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption(),
    ))
    try:
        os.chmod(KEY, 0o600)
    except OSError:
        pass  # Windows gestiona los permisos con ACL (install.ps1 los restringe)
    name = x509.Name([
        x509.NameAttribute(NameOID.COMMON_NAME, LEAF_CN),
        x509.NameAttribute(NameOID.ORGANIZATION_NAME, "Arena Local Security"),
        x509.NameAttribute(NameOID.COUNTRY_NAME, "US"),
    ])
    items = []
    for d in DNS_NAMES:
        if d not in [n for n in items]:
            items.append(x509.DNSName(d))
    for i in IP_ADDRS:
        items.append(x509.IPAddress(ipaddress.ip_address(i)))
    now = datetime.datetime.now(datetime.timezone.utc)
    cert = (
        x509.CertificateBuilder()
        .subject_name(name).issuer_name(ca_cert.subject)
        .public_key(key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - datetime.timedelta(minutes=5))
        .not_valid_after(now + datetime.timedelta(days=LEAF_DAYS))
        .add_extension(x509.SubjectAlternativeName(items), critical=False)
        .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
        .add_extension(x509.KeyUsage(
            digital_signature=True, content_commitment=False,
            key_encipherment=True, data_encipherment=False,
            key_agreement=False, key_cert_sign=False, crl_sign=False,
            encipher_only=False, decipher_only=False), critical=True)
        .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), critical=False)
        .add_extension(x509.SubjectKeyIdentifier.from_public_key(key.public_key()), critical=False)
        .add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(ca_cert.public_key()), critical=False)
        .sign(ca_key, hashes.SHA384())
    )
    CRT.write_bytes(cert.public_bytes(serialization.Encoding.PEM) + CA_CRT.read_bytes())


def _selfsigned_leaf_cryptography():
    import datetime
    import ipaddress
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

    key = ec.generate_private_key(ec.SECP256R1())
    KEY.write_bytes(key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption(),
    ))
    try:
        os.chmod(KEY, 0o600)
    except OSError:
        pass
    name = x509.Name([
        x509.NameAttribute(NameOID.COMMON_NAME, LEAF_CN),
        x509.NameAttribute(NameOID.ORGANIZATION_NAME, "Arena Local Security"),
        x509.NameAttribute(NameOID.COUNTRY_NAME, "US"),
    ])
    items = [x509.DNSName(d) for d in DNS_NAMES] + [
        x509.IPAddress(ipaddress.ip_address(i)) for i in IP_ADDRS
    ]
    now = datetime.datetime.now(datetime.timezone.utc)
    cert = (
        x509.CertificateBuilder()
        .subject_name(name).issuer_name(name)
        .public_key(key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - datetime.timedelta(minutes=5))
        .not_valid_after(now + datetime.timedelta(days=LEAF_DAYS))
        .add_extension(x509.SubjectAlternativeName(items), critical=False)
        .add_extension(x509.KeyUsage(
            digital_signature=True, content_commitment=False,
            key_encipherment=True, data_encipherment=False,
            key_agreement=True, key_cert_sign=False, crl_sign=False,
            encipher_only=False, decipher_only=False), critical=True)
        .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), critical=False)
        .sign(key, hashes.SHA384())
    )
    CRT.write_bytes(cert.public_bytes(serialization.Encoding.PEM))


def _generate_with_cryptography():
    """Respaldo sin openssl.exe: usa la libreria 'cryptography' (OpenSSL incluido)."""
    if _ensure_ca_cryptography():
        _issue_leaf_cryptography()
    else:
        _selfsigned_leaf_cryptography()


# Convenciones aceptadas: install.ps1 genera server-*.pem; ec-p256.* es la antigua.
PAIRS = tuple(dict.fromkeys([
    (CRT, KEY),                                     # preferido (incluye -CertName)
    (CERTS / "server-cert.pem", CERTS / "server-key.pem"),
    (CERTS / "ec-p256.crt", CERTS / "ec-p256.key"),
]))

# YUNA_FORCE_CERT=1 (o --force-cert) fuerza a regenerar el par aunque exista.
FORCE_CERT = os.environ.get("YUNA_FORCE_CERT", "").lower() not in ("", "0", "false", "no")
if "--force-cert" in sys.argv:
    FORCE_CERT = True
SETUP_ONLY = "--setup-cert" in sys.argv
if "--hsts" in sys.argv:
    HSTS = True
if "--no-hsts" in sys.argv:
    HSTS = False


def _pair_loads(key, crt):
    """True solo si clave y certificado forman un par usable por TLS.

    Un `ssl.SSLError: [X509: KEY_VALUES_MISMATCH]` significa que el .pem de la
    clave y el .crt/.pem del certificado proceden de generaciones distintas
    (típico resto de un instalador interrumpido). La mera existencia de ambos
    ficheros NO prueba que sean válidos.
    """
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    try:
        ctx.load_cert_chain(certfile=str(crt), keyfile=str(key))
        return True
    except (ssl.SSLError, OSError, ValueError):
        return False


def _pair_expired(crt):
    """Best-effort: descarta certificados caducados si 'cryptography' está disponible."""
    try:
        import datetime

        from cryptography import x509
        data = Path(crt).read_bytes()
        try:
            cert = x509.load_pem_x509_certificate(data)
        except Exception:
            cert = x509.load_der_x509_certificate(data)
        exp = getattr(cert, "not_valid_after_utc", None)
        if exp is None:
            exp = cert.not_valid_after.replace(tzinfo=datetime.timezone.utc)
        return exp < datetime.datetime.now(datetime.timezone.utc)
    except Exception:
        return False


def _drop(*files):
    for f in files:
        try:
            Path(f).unlink()
        except OSError:
            pass


def _has_ca_chain(crt):
    """True si el fichero de certificado trae cadena (hoja + CA), no solo hoja."""
    try:
        return Path(crt).read_text(errors="ignore").count("BEGIN CERTIFICATE") >= 2
    except OSError:
        return False


def ensure_ecdsa_cert(force=None):
    """Localiza, valida o genera un par ECDSA P-256 (openssl o cryptography)."""
    global KEY, CRT
    if force is None:
        force = FORCE_CERT
    for crt, key in PAIRS:
        if not (crt.exists() and key.exists()):
            continue
        if force:
            print(f"[i] YUNA_FORCE_CERT: se descarta {crt.name} + {key.name}", file=sys.stderr)
            _drop(crt, key)
            continue
        if not _pair_loads(key, crt):
            print(f"[!] {crt.name} y {key.name} no son un par coherente (KEY_VALUES_MISMATCH): "
                  f"se regeneran.", file=sys.stderr)
            _drop(crt, key)
            continue
        if _pair_expired(crt):
            print(f"[!] {crt.name} está caducado: se regenera.", file=sys.stderr)
            _drop(crt, key)
            continue
        if _ca_ready() and not _has_ca_chain(crt):
            # Autofirmado viejo: re-emitir con la CA local para que, al importar
            # yuna-ca.pem, el navegador muestre el candado sin advertencias.
            print(f"[!] {crt.name} es autofirmado (sin cadena de la CA local): se re-emite.",
                  file=sys.stderr)
            _drop(crt, key)
            continue
        KEY, CRT = key, crt
        return

    CERTS.mkdir(exist_ok=True)
    _drop(KEY, CRT)  # evita mezclar restos de generaciones anteriores
    try:
        _generate_with_openssl()
    except (FileNotFoundError, OSError, subprocess.CalledProcessError):
        try:
            _generate_with_cryptography()
        except ImportError as exc:
            raise RuntimeError(
                "No se encontro openssl.exe ni el modulo 'cryptography'. "
                "Ejecuta 'powershell -ExecutionPolicy Bypass -File .\\install.ps1' "
                "o instala OpenSSL / 'pip install cryptography'."
            ) from exc
    if not _pair_loads(KEY, CRT):
        raise RuntimeError(
            f"El par generado ({CRT.name} + {KEY.name}) no carga en TLS. "
            "Borra la carpeta web/certs y vuelve a lanzar install.ps1."
        )


def build_ssl_context():
    ensure_ecdsa_cert()
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    # Solo ECDHE + certificado ECDSA + cifrado autenticado (AEAD).
    ctx.set_ciphers(
        "ECDHE-ECDSA-AES256-GCM-SHA384:"
        "ECDHE-ECDSA-CHACHA20-POLY1305:"
        "ECDHE-ECDSA-AES128-GCM-SHA256:"
        "!aNULL:!eNULL:!MD5:!RC4:!3DES:!CBC:!RSA"
    )
    ctx.set_ecdh_curve("prime256v1")
    try:
        ctx.load_cert_chain(certfile=str(CRT), keyfile=str(KEY))
    except ssl.SSLError:
        # Ultima barrida: par corrupto/caducado/ilegible -> regenerar y reintentar.
        print("[!] El par de certificados no cargo; regenerando...", file=sys.stderr)
        _drop(CRT, KEY)
        ensure_ecdsa_cert(force=True)
        ctx.load_cert_chain(certfile=str(CRT), keyfile=str(KEY))
    print(f"[i] TLS: certificado {CRT.name} + clave {KEY.name} (ECDSA P-256)", flush=True)
    ctx.options |= ssl.OP_NO_COMPRESSION
    ctx.options |= getattr(ssl, "OP_NO_RENEGOTIATION", 0)
    return ctx


SSL_CTX = build_ssl_context()

CSP = (
    "default-src 'self'; "
    "script-src 'self'; "
    "style-src 'self'; "
    "img-src 'self' data:; "
    "font-src 'self'; "
    "connect-src 'self'; "
    "media-src 'none'; "
    "object-src 'none'; "
    "frame-src 'none'; "
    "worker-src 'none'; "
    "base-uri 'none'; "
    "form-action 'none'; "
    "frame-ancestors 'self' https://*.e2b.app; "
    "upgrade-insecure-requests"
)


class SecureHandler(http.server.SimpleHTTPRequestHandler):
    server_version = "YunaSecure/1.0"
    sys_version = ""

    @property
    def is_tls(self):
        return isinstance(self.connection, ssl.SSLSocket)

    def end_headers(self):
        # HSTS solo si se pide explicitamente: cacheado sobre un certificado
        # autofirmado/CA local, Edge y Chrome ocultan el enlace "Continuar" y
        # la consola queda inaccesible hasta borrar edge://net-internals/#hsts
        if HSTS and self.is_tls:
            self.send_header(
                "Strict-Transport-Security",
                "max-age=31536000; includeSubDomains",
            )
        self.send_header("Content-Security-Policy", CSP)
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "SAMEORIGIN")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Permissions-Policy", "camera=(), microphone=(), geolocation=(), usb=()")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-TLS-Auth", "ECDSA-P256" if self.is_tls else "proxy-terminated")
        super().end_headers()

    def do_GET(self):
        host = self.headers.get("Host", "")
        # Acceso directo por HTTP local -> forzar HTTPS (candado). El unico plano
        # permitido es el del proxy de vista previa (*.e2b.app), que ya termina
        # TLS con certificado propio; YUNA_ALLOW_HTTP=1 desactiva el salto.
        if (not self.is_tls and not host.endswith(".e2b.app")
                and os.environ.get("YUNA_ALLOW_HTTP", "").lower() not in ("1", "true", "si")):
            self.send_response(301)
            self.send_header("Location", f"https://{host}{self.path}")
            self.end_headers()
            return
        return super().do_GET()

    def do_HEAD(self):
        return super().do_HEAD()

    def do_POST(self):
        self.send_error(405, "Solo lectura: esta consola no recibe datos del cliente")

    def do_PUT(self):
        self.do_POST()

    def do_DELETE(self):
        self.do_POST()

    def guess_type(self, path):
        return mimetypes.guess_type(path)[0] or "application/octet-stream"

    def list_directory(self, path):
        self.send_error(403, "Listado de directorios deshabilitado")

    def log_message(self, fmt, *args):
        sys.stderr.write("[%s] %s - %s\n" % (self.address_string(), self.command, fmt % args))


class DualProtocolServer(http.server.ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True

    def get_request(self):
        sock, addr = super().get_request()
        try:
            sock.settimeout(2.0)
            first = sock.recv(1, socket.MSG_PEEK)
            sock.settimeout(None)
            if first == b"\x16":  # TLS ClientHello
                sock = SSL_CTX.wrap_socket(sock, server_side=True)
        except (socket.timeout, OSError, ssl.SSLError):
            try:
                sock.close()
            except OSError:
                pass
            raise
        return sock, addr


def cert_report():
    """Resume que par se esta usando y si depende de la CA local."""
    lines = [f"  clave       : {KEY}", f"  certificado : {CRT}"]
    if _ca_ready():
        lines.append(f"  CA local    : {CA_CRT}  (CN={CA_CN})")
        try:
            import subprocess as sp
            out = sp.run(["openssl", "x509", "-in", str(CRT), "-noout", "-issuer", "-dates"],
                         capture_output=True, text=True).stdout
            for ln in out.splitlines():
                lines.append("  " + ln.strip())
        except (FileNotFoundError, OSError):
            pass
        lines.append("  candado     : importa yuna-ca.pem en el almacen de raices (ver README)")
    else:
        lines.append("  CA local    : no hay -> certificado autofirmado")
    return "\n".join(lines)


def setup_cert():
    """Genera/verifica CA + hoja y sale. Lo usa install.ps1 como unica fuente."""
    ensure_ecdsa_cert()
    ok = _pair_loads(KEY, CRT)
    print(cert_report(), flush=True)
    if not ok:
        print("✘ El par generado no carga en TLS", file=sys.stderr, flush=True)
        return 1
    print("✔ Par CA + hoja ECDSA P-256 validado", flush=True)
    return 0


def main():
    mimetypes.add_type("application/javascript", ".js")
    mimetypes.add_type("text/css", ".css")
    os.chdir(ROOT)
    httpd = DualProtocolServer((HOST, PORT), SecureHandler)
    print(f"✔ Consola CB5-571 activa en https://0.0.0.0:{PORT}", flush=True)
    print("✔ Certificado ECDSA prime256v1 (P-256) · ecdsa-with-SHA384", flush=True)
    print("✔ TLS 1.3/1.2 · ECDHE-P256 · AES-256-GCM / CHACHA20-POLY1305", flush=True)
    print("✔ CSP estricta + sin endpoints de escritura · HSTS "
          + ("ACTIVO" if HSTS else "desactivado (opt-in con --hsts)"), flush=True)
    print(cert_report(), flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        httpd.server_close()


if __name__ == "__main__":
    if SETUP_ONLY:
        raise SystemExit(setup_cert())
    main()
