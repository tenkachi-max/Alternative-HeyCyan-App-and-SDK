#!/usr/bin/env python3
"""Firma para TestFlight sin Mac ni certificados guardados.

Con la clave de App Store Connect (variables ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH):
  setup   -> crea una clave y un certificado "Apple Distribution" nuevos, los perfiles App Store de
             la app y de la extensión, y los instala en un llavero temporal. Escribe en $GITHUB_ENV
             los nombres de los perfiles.
  cleanup -> revoca ese certificado y borra esos perfiles (lo subido a TestFlight no se ve afectado).
Solo usa Python y openssl del sistema (no instala nada).
"""
import base64, json, os, subprocess, sys, tempfile, time, urllib.request, urllib.error

API = "https://api.appstoreconnect.apple.com/v1"
STATE = os.path.join(os.environ.get("RUNNER_TEMP", tempfile.gettempdir()), "asc_signing_state.json")


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def der_to_raw(sig: bytes) -> bytes:
    # ECDSA DER (30 .. 02 r 02 s) -> r||s de 32 bytes cada uno (formato JWT ES256)
    i = 2 if sig[1] < 0x80 else 2 + (sig[1] & 0x7F)
    out = b""
    for _ in range(2):
        assert sig[i] == 0x02
        n = sig[i + 1]
        v = sig[i + 2:i + 2 + n].lstrip(b"\x00")
        out += v.rjust(32, b"\x00")
        i += 2 + n
    return out


def token() -> str:
    header = {"alg": "ES256", "kid": os.environ["ASC_KEY_ID"], "typ": "JWT"}
    now = int(time.time())
    payload = {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"}
    signing_input = (b64url(json.dumps(header).encode()) + "." + b64url(json.dumps(payload).encode())).encode()
    sig = subprocess.run(["openssl", "dgst", "-sha256", "-sign", os.environ["ASC_KEY_PATH"]],
                         input=signing_input, capture_output=True, check=True).stdout
    return signing_input.decode() + "." + b64url(der_to_raw(sig))


def call(method, path, body=None):
    req = urllib.request.Request(API + path, method=method,
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        detail = e.read().decode(errors="replace")
        raise SystemExit(f"Error de la API de Apple ({method} {path}): HTTP {e.code}\n{detail}")


def run(*cmd, **kw):
    return subprocess.run(list(cmd), check=True, **kw)


def bundle_id(identifier, name, create=False):
    found = call("GET", f"/bundleIds?filter[identifier]={identifier}&limit=50").get("data", [])
    for b in found:
        if b["attributes"]["identifier"] == identifier:
            return b["id"]
    if not create:
        raise SystemExit(f"No existe el identificador {identifier} en developer.apple.com (Identifiers).")
    print(f"Creando el identificador {identifier}")
    data = call("POST", "/bundleIds", {"data": {"type": "bundleIds", "attributes": {
        "identifier": identifier, "name": name, "platform": "IOS"}}})
    return data["data"]["id"]


def install_profile(content_b64, uuid):
    data = base64.b64decode(content_b64)
    for d in ["~/Library/MobileDevice/Provisioning Profiles", "~/Library/Developer/Xcode/UserData/Provisioning Profiles"]:
        path = os.path.expanduser(d)
        os.makedirs(path, exist_ok=True)
        with open(os.path.join(path, uuid + ".mobileprovision"), "wb") as f:
            f.write(data)


def setup():
    app_id = os.environ["BUNDLE_ID"]
    run_id = os.environ.get("GITHUB_RUN_NUMBER", str(int(time.time())))
    work = tempfile.mkdtemp()
    key, csr = os.path.join(work, "key.pem"), os.path.join(work, "csr.pem")
    run("openssl", "req", "-new", "-newkey", "rsa:2048", "-nodes", "-keyout", key,
        "-subj", "/CN=Lentes IA CI/C=CL", "-out", csr, capture_output=True)
    csr_text = open(csr).read()
    cert = call("POST", "/certificates", {"data": {"type": "certificates", "attributes": {
        "certificateType": "DISTRIBUTION", "csrContent": csr_text}}})["data"]
    state = {"certificate": cert["id"], "profiles": []}
    json.dump(state, open(STATE, "w"))
    print("Certificado de distribución creado:", cert["attributes"].get("name"), cert["attributes"].get("expirationDate"))

    cer = os.path.join(work, "cert.cer")
    open(cer, "wb").write(base64.b64decode(cert["attributes"]["certificateContent"]))
    pem = os.path.join(work, "cert.pem")
    run("openssl", "x509", "-inform", "der", "-in", cer, "-out", pem)
    p12, password = os.path.join(work, "cert.p12"), "lentes-ci"
    # /usr/bin/openssl (LibreSSL) arma un .p12 que el llavero de macOS acepta.
    run("/usr/bin/openssl", "pkcs12", "-export", "-inkey", key, "-in", pem, "-out", p12, "-passout", "pass:" + password)
    kc = os.path.join(os.environ.get("RUNNER_TEMP", work), "lentes-ci.keychain-db")
    run("security", "create-keychain", "-p", password, kc)
    run("security", "set-keychain-settings", "-lut", "3600", kc)
    run("security", "unlock-keychain", "-p", password, kc)
    run("security", "import", p12, "-k", kc, "-P", password, "-T", "/usr/bin/codesign", "-T", "/usr/bin/security")
    run("security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", password, kc, capture_output=True)
    current = subprocess.run(["security", "list-keychains", "-d", "user"], capture_output=True, text=True).stdout.split()
    run("security", "list-keychains", "-d", "user", "-s", kc, *[c.strip('"') for c in current])
    state["keychain"] = kc
    json.dump(state, open(STATE, "w"))

    names = {}
    for ident, label, env in [(app_id, "Lentes IA", "LENTES_APP_PROFILE"),
                              (app_id + ".widget", "Lentes IA Widget", "LENTES_WIDGET_PROFILE")]:
        bid = bundle_id(ident, label, create=ident.endswith(".widget"))
        name = f"{label} CI {run_id}"
        prof = call("POST", "/profiles", {"data": {"type": "profiles",
            "attributes": {"name": name, "profileType": "IOS_APP_STORE"},
            "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bid}},
                              "certificates": {"data": [{"type": "certificates", "id": cert["id"]}]}}}})["data"]
        state["profiles"].append(prof["id"])
        json.dump(state, open(STATE, "w"))
        install_profile(prof["attributes"]["profileContent"], prof["attributes"]["uuid"])
        names[env] = name
        print("Perfil creado:", name)
    with open(os.environ["GITHUB_ENV"], "a") as f:
        for k, v in names.items():
            f.write(f"{k}={v}\n")


def cleanup():
    if not os.path.exists(STATE):
        print("Nada que limpiar")
        return
    state = json.load(open(STATE))
    for pid in state.get("profiles", []):
        try:
            call("DELETE", f"/profiles/{pid}")
            print("Perfil borrado")
        except SystemExit as e:
            print(e)
    if state.get("certificate"):
        try:
            call("DELETE", f"/certificates/{state['certificate']}")
            print("Certificado revocado (lo ya subido a TestFlight no se ve afectado)")
        except SystemExit as e:
            print(e)
    if state.get("keychain"):
        subprocess.run(["security", "delete-keychain", state["keychain"]])


if __name__ == "__main__":
    {"setup": setup, "cleanup": cleanup}[sys.argv[1]]()
