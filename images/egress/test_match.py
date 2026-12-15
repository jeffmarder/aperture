"""The egress decisions, without a network: the proxy token, the label-anchored match, the port and the
fail-closed defaults. Run: python3 -m unittest test_match (from egress/)."""
import base64
import unittest

from proxy import decide

CFG = {"tokens": {"tok": {"agent": "builder-local", "allow": ["api.anthropic.com"]}}}
def auth(t): return "Basic " + base64.b64encode(f"builder:{t}".encode()).decode()


class Decide(unittest.TestCase):
    def test_allowlisted_host_on_443(self):
        self.assertEqual("allow", decide(CFG, auth("tok"), "api.anthropic.com:443")[0])
    def test_no_or_unknown_token_needs_auth(self):
        self.assertEqual("auth", decide(CFG, None, "api.anthropic.com:443")[0])
        self.assertEqual("auth", decide(CFG, auth("nope"), "api.anthropic.com:443")[0])
    def test_other_hosts_are_denied(self):
        for t in ["example.com:443", "anthropic.com:443", "evilapi.anthropic.com.attacker.net:443", "statsig.anthropic.com:443"]:
            self.assertEqual("deny", decide(CFG, auth("tok"), t)[0], t)
    def test_label_anchoring(self):
        cfg = {"tokens": {"tok": {"agent": "a", "allow": ["*.anthropic.com"]}}}
        self.assertEqual("allow", decide(cfg, auth("tok"), "api.anthropic.com:443")[0])
        self.assertEqual("deny", decide(cfg, auth("tok"), "evilanthropic.com:443")[0])
    def test_only_443(self):
        self.assertEqual("deny", decide(CFG, auth("tok"), "api.anthropic.com:80")[0])
        self.assertEqual("deny", decide(CFG, auth("tok"), "api.anthropic.com:8443")[0])
    def test_malformed_targets(self):
        for t in ["api.anthropic.com", ":443", "api.anthropic.com:abc"]:
            self.assertEqual("deny", decide(CFG, auth("tok"), t)[0], t)
    def test_trailing_dot_and_case(self):
        self.assertEqual("allow", decide(CFG, auth("tok"), "API.Anthropic.com.:443")[0])


if __name__ == "__main__":
    unittest.main()
