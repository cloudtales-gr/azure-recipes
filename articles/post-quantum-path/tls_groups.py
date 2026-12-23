#!/usr/bin/env python3
"""Shows which TLS key exchange groups a server accepts, or a client offers. Python 3.8+, no packages.

  python3 tls_groups.py ask HOST[:PORT] ...   what does the server pick when I offer only one hybrid group?
  python3 tls_groups.py listen PORT ...       what does each client that connects offer? (one JSON line per client)

Only the first message of the handshake is used. It is sent in clear text, so no certificate or key is needed,
and no handshake is ever completed. A server that picks a hybrid group here has agreed to it.
"""
import json
import os
import socket
import struct
import sys
import threading

GROUPS = {
    0x11EC: "X25519MLKEM768", 0x11EB: "SecP256r1MLKEM768", 0x11ED: "SecP384r1MLKEM1024",
    0x001D: "x25519", 0x0017: "secp256r1", 0x0018: "secp384r1", 0x0019: "secp521r1", 0x001E: "x448",
}
HYBRID = [0x11EC, 0x11EB, 0x11ED]
CLASSICAL = [0x001D, 0x0017, 0x0018, 0x0019]
RETRY = bytes.fromhex("cf21ad74e59a6111be1d8c021e65b891c2a211167abb8c5e079e09e2c8a8339c")  # HelloRetryRequest
# The generator points of P-256 and P-384: valid public keys, which is all a server checks at this stage.
P256 = bytes.fromhex("046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296"
                     "4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5")
P384 = bytes.fromhex("04aa87ca22be8b05378eb1c71ef320ad746e1d3b628ba79b9859f741e082542a385502f25dbf55296c3a545e3872760ab7"
                     "3617de4a96262c6f5d9e98bf9292dc29f8f41dbd289a147ce9da3113b5f0b8c00a60b1ce1d7e819d7a431d7c90ea0e5f")
TIMEOUT = 8


def mlkem_key(k):
    """A well-formed ML-KEM encapsulation key: 256*k coefficients below 3329, packed in 12 bits, plus a seed."""
    out = bytearray()
    for _ in range(128 * k):
        a, b = (int.from_bytes(os.urandom(4), "big") % 3329 for _ in range(2))
        out += bytes((a & 255, (a >> 8) | ((b & 15) << 4), b >> 4))
    return bytes(out) + os.urandom(32)


def x25519_key():
    """A real X25519 public key (RFC 7748). 32 random bytes are not enough: some servers check the point."""
    p, base = 2 ** 255 - 19, 9
    k = (int.from_bytes(os.urandom(32), "little") & ~7 & (2 ** 255 - 1)) | 2 ** 254
    x2, z2, x3, z3, swap = 1, 0, base, 1, 0
    for t in range(254, -1, -1):
        bit = (k >> t) & 1
        if swap ^ bit:
            x2, x3, z2, z3 = x3, x2, z3, z2
        swap = bit
        a, b, c, d = x2 + z2, x2 - z2, x3 + z3, x3 - z3
        aa, bb, da, cb = a * a % p, b * b % p, d * a % p, c * b % p
        e = aa - bb
        x3, z3 = (da + cb) ** 2 % p, base * (da - cb) ** 2 % p
        x2, z2 = aa * bb % p, e * (aa + 121665 * e) % p
    if swap:
        x2, z2 = x3, z3
    return (x2 * pow(z2, p - 2, p) % p).to_bytes(32, "little")


def key_share(group):
    return {0x11EC: lambda: mlkem_key(3) + x25519_key(),
            0x11EB: lambda: P256 + mlkem_key(3),
            0x11ED: lambda: P384 + mlkem_key(4),
            0x001D: x25519_key}[group]()


def vec(data, size):
    return len(data).to_bytes(size, "big") + data


def client_hello(host, groups, alpn, tls12):
    ext = b""

    def add(kind, body):
        nonlocal ext
        ext += struct.pack("!H", kind) + vec(body, 2)

    add(0, vec(b"\0" + vec(host.encode(), 2), 2))
    add(10, vec(b"".join(struct.pack("!H", g) for g in groups), 2))
    add(11, b"\1\0")
    add(13, vec(bytes.fromhex("040308040401050308050501080606010809080a080b"), 2))
    add(16, vec(b"".join(vec(p.encode(), 1) for p in alpn), 2))
    add(23, b"")
    add(43, vec(b"\3\4\3\3" if tls12 else b"\3\4", 1))
    add(45, b"\1\1")
    add(51, vec(struct.pack("!H", groups[0]) + vec(key_share(groups[0]), 2), 2))
    ciphers = bytes.fromhex("130113021303" + ("c02bc02fc02cc030" if tls12 else ""))
    body = b"\3\3" + os.urandom(32) + vec(os.urandom(32), 1) + vec(ciphers, 2) + b"\1\0" + vec(ext, 2)
    return b"\x16\3\1" + vec(b"\1" + vec(body, 3), 2)


def exactly(sock, n):
    data = b""
    while len(data) < n:
        part = sock.recv(n - len(data))
        if not part:
            raise ConnectionError("closed")
        data += part
    return data


def handshake_message(sock):
    """The first handshake message, put together from as many records as it takes."""
    data = b""
    while len(data) < 4 or len(data) < 4 + int.from_bytes(data[1:4], "big"):
        kind, _, size = struct.unpack("!BHH", exactly(sock, 5))
        record = exactly(sock, size)
        if kind == 21:
            raise ConnectionError(f"alert {record[1]}")
        if kind != 22:
            raise ConnectionError("not TLS")
        data += record
    return data[0], data[4:4 + int.from_bytes(data[1:4], "big")]


def extensions(data):
    found, i = {}, 0
    while i + 4 <= len(data):
        kind, size = struct.unpack("!HH", data[i:i + 4])
        found[kind] = data[i + 4:i + 4 + size]
        i += 4 + size
    return found


def ask_once(host, port, groups, tls12=False):
    """Returns the group the server picked, 'TLS 1.2', or raises."""
    alpn = ["tds/8.0"] if port == 1433 else ["http/1.1"]
    with socket.create_connection((host, port), TIMEOUT) as sock:
        sock.settimeout(TIMEOUT)
        sock.sendall(client_hello(host, groups, alpn, tls12))
        kind, body = handshake_message(sock)
    if kind != 2:
        raise ConnectionError(f"unexpected message {kind}")
    i = 35 + body[34] + 3
    ext = extensions(body[i + 2:])
    if ext.get(43) != b"\3\4":
        return "TLS 1.2"
    if 51 not in ext:
        raise ConnectionError("no group in the answer")
    group = struct.unpack("!H", ext[51][:2])[0]
    return GROUPS.get(group, hex(group)) + (" (retry)" if body[2:34] == RETRY else "")


def ask(target, tries):
    host, _, port = target.partition(":")
    port = int(port or 443)
    result = {"target": target, "tries": tries, "hybrid": {}}
    answers = []
    for _ in range(tries):
        try:
            answers.append(ask_once(host, port, CLASSICAL, tls12=True))
        except OSError as e:
            answers.append(f"error: {e}")
    result["classical"] = sorted(set(answers))
    result["reachable"] = any(not a.startswith("error") for a in answers)
    for group in HYBRID if result["reachable"] else []:
        accepted, reasons = 0, set()
        for _ in range(tries):
            try:
                picked = ask_once(host, port, [group])
                accepted += picked.startswith(GROUPS[group])
                if not picked.startswith(GROUPS[group]):
                    reasons.add(picked)
            except OSError as e:
                reasons.add(str(e))
        result["hybrid"][GROUPS[group]] = {"accepted": accepted, "refused_with": sorted(reasons)}
    return result


def describe_client(body):
    i = 34
    i += 1 + body[i]
    i += 2 + int.from_bytes(body[i:i + 2], "big")
    i += 1 + body[i]
    ext = extensions(body[i + 2:])
    grease = {0x0A0A + 0x1010 * n for n in range(16)}

    def names(data):
        ids = [int.from_bytes(data[j:j + 2], "big") for j in range(0, len(data) - 1, 2)]
        return [GROUPS.get(g, hex(g)) for g in ids if g not in grease]

    shares, data, j = [], ext.get(51, b"\0\0")[2:], 0
    while j + 4 <= len(data):
        shares += names(data[j:j + 2])
        j += 4 + int.from_bytes(data[j + 2:j + 4], "big")
    versions = ext.get(43, b"\0")[1:]
    groups = names(ext.get(10, b"\0\0")[2:])
    return {
        "sni": ext[0][5:].decode("ascii", "replace") if len(ext.get(0, b"")) > 5 else None,
        "tls13": b"\3\4" in [versions[k:k + 2] for k in range(0, len(versions), 2)],
        "groups": groups, "key_shares": shares,
        "offers_hybrid": any("MLKEM" in g for g in groups),
    }


def listen(ports):
    def client(conn, address, port):
        with conn:
            conn.settimeout(TIMEOUT)
            try:
                kind, body = handshake_message(conn)
                if kind == 1:
                    print(json.dumps({"port": port, "from": address[0], **describe_client(body)}), flush=True)
                conn.sendall(b"\x15\3\3\0\2\2\x28")  # fatal alert: handshake_failure
            except (OSError, IndexError, struct.error):
                pass

    def serve(port):
        with socket.create_server(("", port)) as server:
            while True:
                conn, address = server.accept()
                threading.Thread(target=client, args=(conn, address, port), daemon=True).start()

    for port in ports[1:]:
        threading.Thread(target=serve, args=(port,), daemon=True).start()
    print(json.dumps({"listening": ports}), flush=True)
    serve(ports[0])


def main():
    if len(sys.argv) < 3 or sys.argv[1] not in ("ask", "listen"):
        sys.exit(__doc__)
    if sys.argv[1] == "listen":
        return listen([int(p) for p in sys.argv[2:]])
    tries = int(os.environ.get("TRIES", "5"))
    as_json = os.environ.get("JSON") == "1"
    if not as_json:
        print(f"{'target':<46} {'hybrid group accepted':<34} classical client gets")
    for target in sys.argv[2:]:
        r = ask(target, tries)
        if as_json:
            print(json.dumps(r), flush=True)
            continue
        yes = [f"{name} {h['accepted']}/{tries}" for name, h in r["hybrid"].items() if h["accepted"]]
        verdict = ", ".join(yes) or ("NONE" if r["reachable"] else "not reachable")
        print(f"{target:<46} {verdict:<34} {', '.join(r['classical'])}", flush=True)


if __name__ == "__main__":
    main()
