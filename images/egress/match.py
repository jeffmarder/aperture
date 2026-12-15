"""Egress decisions for the contained agent: the proxy-token parse and the label-anchored host match.
Copied unchanged from Daedalus (which took it from Prism); see docs/lineage.md. Stdlib only,
unit-tested on its own (test_match.py)."""
import base64
import binascii
import fnmatch


def parse_proxy_token(auth_header):
    """Extract the agent's token from a `Proxy-Authorization: Basic <b64(user:token)>` header.

    The username half is the agent name (informational); the password half is the per-agent token.
    Returns the token, or None if the header is absent/malformed/not Basic.
    """
    if not auth_header:
        return None
    parts = auth_header.split(None, 1)
    if len(parts) != 2 or parts[0].lower() != "basic":
        return None
    try:
        decoded = base64.b64decode(parts[1], validate=True).decode("utf-8", "replace")
    except (binascii.Error, ValueError):
        return None
    return decoded.split(":", 1)[1] if ":" in decoded else None


def host_match(pattern, host):
    """Match an allow-list `pattern` against `host`, LABEL-ANCHORED. A leading wildcard (`*.google.com`
    or a bare `*google.com`) means "google.com or any subdomain of it" — it matches only on a dot
    boundary, so it never matches `evilgoogle.com`. Other patterns fall back to fnmatch (exact hosts,
    mid-label globs). This closes the suffix-confusion where `*` would otherwise cross a label."""
    if pattern.startswith("*"):
        base = pattern[1:]
        if base.startswith("."):
            base = base[1:]                       # "*.google.com" → "google.com"
        if base:                                  # a bare "*google.com" is also treated as a dotted suffix
            return host == base or host.endswith("." + base)
    return fnmatch.fnmatch(host, pattern)
