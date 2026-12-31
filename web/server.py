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
KEY = CERTS / "ec-p256.key"
CRT = CERTS / "ec-p256.crt"
PORT = int(os.environ.get("PORT", "8443"))
HOST = "0.0.0.0"


def ensure_ecdsa_cert():
    """Genera un par de claves ECDSA P-256 si no existe (sinificar con openssl)."""
    if KEY.exists() and CRT.exists():
        return
    CERTS.mkdir(exist_ok=True)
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
    ctx.load_cert_chain(certfile=str(CRT), keyfile=str(KEY))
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
    print(f"✔ Consola CB5-571 activa en https://0.0.0.0:{PORT}")
    print("✔ Certificado ECDSA prime256v1 (P-256) · ecdsa-with-SHA384")
    print("✔ TLS 1.3/1.2 · ECDHE-P256 · AES-256-GCM / CHACHA20-POLY1305")
    print("✔ HSTS + CSP estricta + sin endpoints de escritura")
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        httpd.server_close()


if __name__ == "__main__":
    main()
