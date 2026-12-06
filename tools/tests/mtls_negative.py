import os, psycopg
D = "/etc/ccl/db-tls"
base = dict(host="historian", dbname="scada", connect_timeout=3)
cases = [
  ("no TLS at all (sslmode=disable)", dict(user="scada", sslmode="disable")),
  ("TLS but no client certificate", dict(user="scada", sslmode="verify-full", sslrootcert=f"{D}/ca.crt")),
  ("password instead of a certificate", dict(user="scada", password="guess", sslmode="verify-full", sslrootcert=f"{D}/ca.crt")),
  ("valid cert CN=%s, claims another DB user" % os.environ.get("ME"), dict(user="scada" if os.environ.get("ME") == "gridapps" else "gridapps", sslmode="verify-full", sslrootcert=f"{D}/ca.crt", sslcert=f"{D}/tls.crt", sslkey=f"{D}/tls.key")),
  ("valid cert, own user (expected to work)", dict(user=os.environ.get("ME"), sslmode="verify-full", sslrootcert=f"{D}/ca.crt", sslcert=f"{D}/tls.crt", sslkey=f"{D}/tls.key")),
]
for name, kw in cases:
    try:
        c = psycopg.connect(**base, **kw)
        r = c.execute("select current_user, (select version from pg_stat_ssl where pid=pg_backend_pid())").fetchone()
        msg = f"CONNECTED as {r[0]} over {r[1]}"
        if os.environ.get("ME") == "gridapps":
            try:
                c.execute("insert into measurements values (now(), 'fake', 1, 'attacker')"); msg += "; INSERT measurements: allowed"
            except Exception as e:
                msg += "; INSERT measurements: DENIED (" + str(e).split("\n")[0][:40] + ")"
        c.close()
    except Exception as e:
        t = str(e).replace("\n", " ")
        msg = "REJECTED: " + (t[t.find("FATAL:") + 7:] if "FATAL:" in t else t)[:88]
    print(f"  {name:<46} {msg}")
