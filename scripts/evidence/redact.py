#!/usr/bin/env python3
"""stdin -> stdout redaction filter for evidence files.

Replaces: public IPv4 addresses (private/loopback/link-local/CGNAT kept),
WireGuard-style 44-char base64 keys, `key: value` secrets, PEM private keys.
Deliberately conservative: it may over-redact, never under-redact on purpose.
Manual review before committing is still required.
"""
import ipaddress
import re
import sys

IP = re.compile(r"(?<![\d.])(\d{1,3}(?:\.\d{1,3}){3})(?![\d.])")
CGNAT = ipaddress.IPv4Network("100.64.0.0/10")
WG_KEY = re.compile(r"(?<![A-Za-z0-9+/])[A-Za-z0-9+/]{43}=(?![A-Za-z0-9+/=])")
SECRET = re.compile(
    r"(?i)\b(password|passwd|secret|token|bearer|api[_-]?key|private[_-]?key|client[_-]?secret)"
    r"(\s*[:=]\s*)(\S+)"
)


def ip_sub(m: re.Match) -> str:
    s = m.group(1)
    try:
        a = ipaddress.IPv4Address(s)
    except ValueError:
        return s  # not an address (e.g. a 4-part version string with >255)
    if a.is_private or a.is_loopback or a.is_link_local or a.is_unspecified or a in CGNAT:
        return s
    return "<public-ip>"


def main() -> None:
    in_pem = False
    for line in sys.stdin:
        if "-----BEGIN" in line and "PRIVATE KEY" in line:
            in_pem = True
            sys.stdout.write("[REDACTED PRIVATE KEY BLOCK]\n")
            continue
        if in_pem:
            if "-----END" in line:
                in_pem = False
            continue
        line = IP.sub(ip_sub, line)
        line = WG_KEY.sub("<key-redacted>", line)
        line = SECRET.sub(lambda m: f"{m.group(1)}{m.group(2)}<redacted>", line)
        sys.stdout.write(line)


if __name__ == "__main__":
    main()
