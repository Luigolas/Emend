"""A stand-in for OpenAI's sign-in and Responses service, on 127.0.0.1 only, for Emend's --chatgpt selftest."""
import base64, hashlib, json, subprocess, sys, time, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs, urlencode

here = sys.argv[1]
def b64(b): return base64.urlsafe_b64encode(b).rstrip(b"=").decode()
def key(name):
    path = f"{here}/{name}.pem"
    subprocess.run(["openssl", "genrsa", "-out", path, "2048"], check=True, capture_output=True)
    return path
KEY, OTHER = key("key"), key("other")
mod = subprocess.run(["openssl", "rsa", "-in", KEY, "-noout", "-modulus"], check=True, capture_output=True, text=True).stdout.strip().split("=")[1]
JWK = {"kty": "RSA", "kid": "k1", "alg": "RS256", "use": "sig", "n": b64(bytes.fromhex(mod)), "e": "AQAB"}

def jwt(claims, keyfile):
    head = b64(json.dumps({"alg": "RS256", "kid": "k1", "typ": "JWT"}).encode()) + "." + b64(json.dumps(claims).encode())
    sig = subprocess.run(["openssl", "dgst", "-sha256", "-sign", keyfile], input=head.encode(), check=True, capture_output=True).stdout
    return head + "." + b64(sig)

S = {"mode": "ok", "codes": {}, "n": 0, "access": set(), "refresh": set(), "exchanges": 0,
     "stats": {"responses": 0, "badBodies": 0, "revoked": 0, "hostIDs": [], "tokenErrors": []}}
lock = threading.Lock()
UNSUPPORTED = ["background", "conversation", "max_output_tokens", "max_tool_calls", "metadata", "moderation", "multi_agent", "prompt",
               "prompt_cache_retention", "safety_identifier", "temperature", "top_logprobs", "top_p", "truncation", "user", "previous_response_id"]

class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    @property
    def base(self): return f"http://127.0.0.1:{self.server.server_address[1]}"
    def send(self, code, obj=None, headers=None, raw=None):
        body = raw if raw is not None else (json.dumps(obj).encode() if obj is not None else b"")
        self.send_response(code)
        for k, v in (headers or {}).items(): self.send_header(k, v)
        if obj is not None: self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(body))); self.send_header("connection", "close")
        self.end_headers(); self.wfile.write(body)
    def bearer_ok(self):
        return self.headers.get("authorization", "")[7:] in S["access"]

    def do_GET(self):
        u = urlparse(self.path); q = {k: v[0] for k, v in parse_qs(u.query).items()}
        st = S["stats"]
        if u.path == "/control":
            if "mode" in q: S["mode"] = q["mode"]
            return self.send(200, st)
        if u.path == "/.well-known/openid-configuration":
            return self.send(200, {"issuer": self.base, "jwks_uri": self.base + "/jwks", "revocation_endpoint": self.base + "/revoke"})
        if u.path == "/jwks": return self.send(200, {"keys": [JWK]})
        if u.path == "/api/accounts/authorize":
            first = q.get("client_id") == "dynamic_agent_client"
            pre = "first" if first else "return"
            st[pre + "HadNameHint"] = "agent_name_hint" in q; st[pre + "Client"] = q.get("client_id"); st[pre + "HadIDHint"] = "id_token_hint" in q
            st["hostIDs"].append(q.get("ext_agent_host_id", ""))
            need = {"response_type": "code", "resource": self.base + "/v1", "code_challenge_method": "S256",
                    "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"}
            if any(q.get(k) != v for k, v in need.items()) or not q.get("redirect_uri", "").startswith("http://127.0.0.1:") or not q.get("nonce"):
                st["tokenErrors"].append("authorize parameters"); return self.send(400, {"error": "invalid_request"})
            mode = S["mode"]
            with lock:
                S["n"] += 1; code = f"code-{S['n']}"
                S["codes"][code] = {"challenge": q["code_challenge"], "redirect": q["redirect_uri"], "nonce": q["nonce"], "mode": mode}
            back = {"state": "someone-elses" if mode == "badstate" else q["state"]}
            if mode == "denied": back["error"] = "access_denied"
            else:
                back["code"] = code; back["scope"] = "chatgpt.tokens.use.direct email offline_access openid profile resource.invoke"
                if first: back["client_id"] = "oaiapp_standin"
                if mode == "otherclient": back["client_id"] = "oaiapp_other"
            return self.send(302, headers={"location": q["redirect_uri"] + "?" + urlencode(back)})
        if u.path == "/v1/models":
            if not self.bearer_ok(): return self.send(401, {"detail": "not accepted"})
            return self.send(200, {"models": [{"slug": "standin-luna", "display_name": "Luna", "visibility": "list"},
                                              {"slug": "standin-hidden", "display_name": "Hidden", "visibility": "hide"},
                                              {"slug": "standin-big", "display_name": "Big", "visibility": "list"}]})
        self.send(404, {"error": "not found"})

    def tokens(self, client, nonce, mode, expires):
        with lock:
            S["n"] += 1; n = S["n"]
        at, rt = f"at-{n}", f"rt-{n}"
        if mode in ("ok",):
            S["refresh"] = {rt}
            if expires > 120: S["access"].add(at)     # the nearly expired first one is never accepted
        now = int(time.time())
        claims = {"iss": self.base, "aud": client, "sub": "user-2" if mode == "otheruser" else "user-1", "email": "user@example.com",
                  "iat": now, "exp": now + 3600, "nonce": "another" if mode == "badnonce" else nonce}
        return {"access_token": at, "refresh_token": rt, "id_token": jwt(claims, OTHER if mode == "badsignature" else KEY), "token_type": "Bearer",
                "expires_in": expires, "scope": "chatgpt.tokens.use.direct email offline_access openid profile resource.invoke"}

    def do_POST(self):
        u = urlparse(self.path); raw = self.rfile.read(int(self.headers.get("content-length", 0))); st = S["stats"]
        if u.path == "/api/accounts/oauth/token":
            f = {k: v[0] for k, v in parse_qs(raw.decode()).items()}
            if f.get("client_id") != "oaiapp_standin" or f.get("resource") != self.base + "/v1" or "client_secret" in f:
                st["tokenErrors"].append("client or resource"); return self.send(400, {"error": "invalid_client"})
            if f.get("grant_type") == "authorization_code":
                c = S["codes"].pop(f.get("code", ""), None)
                ok = c and c["redirect"] == f.get("redirect_uri") and b64(hashlib.sha256(f.get("code_verifier", "").encode()).digest()) == c["challenge"]
                if not ok: st["tokenErrors"].append("code exchange"); return self.send(400, {"error": "invalid_grant"})
                S["exchanges"] += 1
                return self.send(200, self.tokens("oaiapp_standin", c["nonce"], c["mode"], 60 if S["exchanges"] == 1 else 3600))
            if f.get("grant_type") == "refresh_token":
                if f.get("refresh_token") not in S["refresh"] and not (S["exchanges"] == 1 and f.get("refresh_token", "").startswith("rt-")):
                    return self.send(400, {"error": "invalid_grant"})
                if "scope" in f: st["tokenErrors"].append("scope sent on renewal")
                st["renewals"] = st.get("renewals", 0) + 1; time.sleep(0.3)
                return self.send(200, self.tokens("oaiapp_standin", "", "ok", 3600))
            return self.send(400, {"error": "unsupported_grant_type"})
        if u.path == "/revoke":
            f = {k: v[0] for k, v in parse_qs(raw.decode()).items()}
            if f.get("token") in S["refresh"] and f.get("token_type_hint") == "refresh_token" and f.get("client_id") == "oaiapp_standin":
                st["revoked"] += 1; S["refresh"] = set(); S["access"] = set()
            return self.send(200, raw=b"")
        if u.path == "/v1/responses":
            st["responses"] += 1
            if not self.bearer_ok(): return self.send(401, {"detail": "not accepted"})
            b = json.loads(raw)
            items = b.get("input")
            good = (b.get("store") is False and b.get("stream") is True and isinstance(b.get("instructions"), str) and isinstance(items, list)
                    and all(i.get("role") in ("user", "assistant") for i in items) and not any(k in b for k in UNSUPPORTED))
            if not good: st["badBodies"] += 1
            st["lastEffort"] = (b.get("reasoning") or {}).get("effort")
            if b.get("model") == "standin-picky" and st["lastEffort"] in ("none", "minimal"):
                return self.send(400, {"error": {"code": "unsupported_value", "param": "reasoning.effort", "message": "not this level"}})
            if b.get("model") == "standin-down" or (b.get("model") == "standin-busy" and st.setdefault("busy", 0) == 0):
                st["busy"] = 1
                return self.send(503, {"error": {"code": "subscription_sharing_user_unavailable", "message": "try again"}})
            if "text" in b:
                return self.send(400, {"error": {"code": "subscription_sharing_unsupported_capability", "param": "text.format", "message": "not here"}})
            ev = [{"type": "response.created"}, {"type": "response.output_text.delta", "delta": "Hello, "}]
            if b["model"] == "standin-limit":
                ev.append({"type": "response.failed", "response": {"error": {"code": "subscription_sharing_usage_limit_exceeded"}}})
            elif b["model"] != "standin-cut":
                ev += [{"type": "response.output_text.delta", "delta": "world!"},
                       {"type": "response.completed", "response": {"usage": {"input_tokens": 43, "output_tokens": 5}}}]
            body = "".join(f"event: {e['type']}\ndata: {json.dumps(e)}\n\n" for e in ev).encode()
            return self.send(200, raw=body, headers={"content-type": "text/event-stream"})
        self.send(404, {"error": "not found"})

srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
open(f"{here}/port", "w").write(str(srv.server_address[1]))
srv.serve_forever()
