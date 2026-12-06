import os
import signal
import sys

import psycopg

VERSION = os.environ.get("APP_VERSION", "dev")


def db_conninfo() -> dict:
    """libpq settings from env. With DB_SSL_DIR set, mutual TLS is used: the client verifies the
    historian's certificate (verify-full) and authenticates with its own client certificate,
    no password. TCP keepalives make a dead peer (lost site) visible within ~10 s."""
    kw = dict(host=os.environ.get("DB_HOST", "historian"), port=int(os.environ.get("DB_PORT", "5432")),
              dbname=os.environ.get("DB_NAME", "scada"), user=os.environ.get("DB_USER", "scada"),
              connect_timeout=3, keepalives=1, keepalives_idle=3, keepalives_interval=2, keepalives_count=3, tcp_user_timeout=8000,
              application_name=os.environ.get("HOSTNAME", "ccl"))
    d = os.environ.get("DB_SSL_DIR")
    if d:
        kw.update(sslmode="verify-full", sslrootcert=f"{d}/ca.crt", sslcert=f"{d}/tls.crt", sslkey=f"{d}/tls.key")
    else:
        kw["password"] = os.environ.get("DB_PASSWORD", "")
    return kw


def connect():
    return psycopg.connect(**db_conninfo(), autocommit=True)


def exit_on_sigterm(grace_s: float = 0.0, on_term=None):
    """Python as PID 1 ignores SIGTERM by default, so Kubernetes would wait the full grace period
    (30 s) and a terminating replica would keep taking part in leader election. Exit promptly.
    grace_s lets a web server keep answering while its endpoint is removed from the Service;
    on_term runs first (e.g. hand over leadership)."""
    def handler(*_):
        if on_term:
            on_term()
        if grace_s:
            import threading
            threading.Timer(grace_s, lambda: os._exit(0)).start()
        else:
            os._exit(0)
    signal.signal(signal.SIGTERM, handler)
    signal.signal(signal.SIGINT, lambda *_: sys.exit(130))
