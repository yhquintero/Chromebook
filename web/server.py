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
PORT = int(os.environ.get("PORT", "8443"))
HOST = "0.0.0.0"


def _force_utf8_output():
    """Evita UnicodeEncodeError al redirigir la salida en Windows (cp1252/cp850)."""
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, OSError, ValueError):
            pass


_force_utf8_output()


def _generate_with_openssl():
    subprocess.run(
        ["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", str(KEY)],
        check=True, capture_output=True,
    )
    os.chmod(KEY, 0o600)
    subprocess.run(
        [
            "openssl", "req", "-new", "-x509", "-key", str(KEY), "-out", str(CRT),
            "-days", "3650", "-sha384",
            "-subj", "/CN=CB5-571 Recovery Console/O=Arena Local Security/C=US",
            "-addext", "subjectAltName=DNS:localhost,DNS:*.e2b.app,IP:127.0.0.1",
            "-addext", "keyUsage=digitalSignature,keyEncipherment,keyAgreement",
            "-addext", "extendedKeyUsage=serverAuth",
        ],
        check=True, capture_output=True,
    )


def _generate_with_cryptography():
    """Fallback sin openssl.exe: usa la libreria 'cryptography' (bundled OpenSSL)."""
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
        pass  # Windows gestiona los permisos con ACL (install.ps1 los restringe)
    name = x509.Name([
        x509.NameAttribute(NameOID.COMMON_NAME, "CB5-571 Recovery Console"),
        x509.NameAttribute(NameOID.ORGANIZATION_NAME, "Arena Local Security"),
        x509.NameAttribute(NameOID.COUNTRY_NAME, "US"),
    ])
    now = datetime.datetime.now(datetime.timezone.utc)
    cert = (
        x509.CertificateBuilder()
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
        .sign(key, hashes.SHA384())
    )
    CRT.write_bytes(cert.public_bytes(serialization.Encoding.PEM))


# Convenciones aceptadas: install.ps1 genera server-*.pem; ec-p256.* es la antigua.
PAIRS = (
    (CERTS / "server-cert.pem", CERTS / "server-key.pem"),
    (CERTS / "ec-p256.crt", CERTS / "ec-p256.key"),
)

# YUNA_FORCE_CERT=1 (o --force-cert) fuerza a regenerar el par aunque exista.
FORCE_CERT = os.environ.get("YUNA_FORCE_CERT", "").lower() not in ("", "0", "false", "no")
if "--force-cert" in sys.argv:
    FORCE_CERT = True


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
        self.send_header("Strict-Transport-Security", "max-age=63072000; includeSubDomains; preload")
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
        # Acceso directo por HTTP local → forzar HTTPS (candado).
        if not self.is_tls and not host.endswith(".e2b.app") and not host.startswith("localhost"):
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


def main():
    mimetypes.add_type("application/javascript", ".js")
    mimetypes.add_type("text/css", ".css")
    os.chdir(ROOT)
    httpd = DualProtocolServer((HOST, PORT), SecureHandler)
    print(f"✔ Consola CB5-571 activa en https://0.0.0.0:{PORT}", flush=True)
    print("✔ Certificado ECDSA prime256v1 (P-256) · ecdsa-with-SHA384", flush=True)
    print("✔ TLS 1.3/1.2 · ECDHE-P256 · AES-256-GCM / CHACHA20-POLY1305", flush=True)
    print("✔ HSTS + CSP estricta + sin endpoints de escritura", flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        httpd.server_close()


if __name__ == "__main__":
    main()
