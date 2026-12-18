import AppKit
import CryptoKit
import Foundation
import Security

/// Checking with the owner's ChatGPT plan instead of a pay-per-token key.
///
/// This is OpenAI's documented route for open-source apps that run on the user's own machine
/// (https://developers.openai.com/siwc/token-sharing-open-source): the app registers itself the first time the user
/// signs in with ChatGPT in the browser, gets an access token that is allowed to use the plan, and sends requests to
/// the public Responses API. It never calls ChatGPT's own backend addresses and never reads another tool's sign-in.
///
/// Tokens are kept in a file only the owner can read, and are never logged or printed.
enum ChatGPTPlan {
    /// OpenAI's addresses. Only `selfCheck` points them elsewhere, at a stand-in on this Mac, with a folder of its own.
    private(set) static var issuer = "https://auth.openai.com"
    private(set) static var resource = "https://api.openai.com/v1"
    private static var standIn = false
    static var authorizeEndpoint: String { issuer + "/api/accounts/authorize" }
    static var tokenEndpoint: String { issuer + "/api/accounts/oauth/token" }
    /// The first sign-in registers the app under this name; after that the client ID it was given is used.
    static let firstSignIn = "dynamic_agent_client"
    static let appName = "Emend"
    static let planScope = "chatgpt.tokens.use.direct"
    static let scopes = "openid profile email offline_access resource.invoke " + planScope
    static let usageSettings = "https://chatgpt.com/settings/usage"

    enum Failure: LocalizedError {
        case notSignedIn, declined, noPlanPermission, timedOut, cancelled, noListener, badCallback(String), badToken(String), service(Int, String)

        var errorDescription: String? {
            switch self {
            case .notSignedIn: "Sign in with ChatGPT first."
            case .declined: "The sign-in was declined."
            case .noPlanPermission: "Signed in, but without permission to use the ChatGPT plan."
            case .timedOut: "Nobody finished the sign-in in the browser."
            case .cancelled: "Sign-in cancelled."
            case .noListener: "Couldn't open a local port for the sign-in to come back to."
            case .badCallback(let why): "The sign-in came back wrong: \(why)"
            case .badToken(let why): "The sign-in token didn't check out: \(why)"
            case .service(let code, let msg): "OpenAI answered with an error (\(code)). \(msg)"
            }
        }
    }

    // MARK: What is kept

    /// One sign-in: who it is, the client ID this app was given for them, and the tokens.
    struct Credentials: Codable, Equatable {
        var email: String?
        var subject: String
        var clientID: String
        var idToken: String
        var accessToken: String
        var refreshToken: String
        var scopes: [String]
        var expiresAt: Date

        var canUsePlan: Bool { scopes.contains(ChatGPTPlan.planScope) }
    }

    private static var folder: URL = {
        let dir = AppFolder.support.appendingPathComponent("chatgpt", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }()
    private static var file: URL { folder.appendingPathComponent("credentials.json") }

    /// The saved sign-in. Views ask often, so the file is only read again when it has changed (a test run can
    /// renew the tokens while the app is running).
    static func load() -> Credentials? {
        let path = file.path
        let stamp = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let c = cache, c.path == path, c.stamp == stamp { return c.value }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let value = (try? Data(contentsOf: file)).flatMap { try? decoder.decode(Credentials.self, from: $0) }
        cache = (path, stamp, value)
        return value
    }
    private static var cache: (path: String, stamp: Date?, value: Credentials?)?
    private static let cacheLock = NSLock()

    private static func save(_ c: Credentials) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let tmp = folder.appendingPathComponent("credentials.\(UUID().uuidString).tmp")
        // Created readable by the owner only, then moved into place in one step.
        guard FileManager.default.createFile(atPath: tmp.path, contents: try encoder.encode(c), attributes: [.posixPermissions: 0o600]) else {
            throw Failure.badToken("can't write the sign-in file")
        }
        guard rename(tmp.path, file.path) == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            throw Failure.badToken("can't write the sign-in file")
        }
    }

    /// Forgets the tokens. The client ID stays, so the next sign-in is a return and not a new registration.
    static func forget() {
        guard let c = load() else { return }
        try? FileManager.default.removeItem(at: file)
        try? Data(c.clientID.utf8).write(to: folder.appendingPathComponent("client-id"), options: .atomic)
    }

    /// Signs out: asks OpenAI to end the renewable session, then forgets the tokens. False when OpenAI couldn't be
    /// told (the tokens are forgotten here either way; the app can still be disconnected in ChatGPT's settings).
    @discardableResult
    static func signOut() async -> Bool {
        guard let c = load() else { return true }
        defer { forget() }
        guard let endpoint = (try? await getJSON(issuer + "/.well-known/openid-configuration"))?["revocation_endpoint"] as? String,
              trusted(endpoint), let url = URL(string: endpoint) else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "content-type")
        req.httpBody = formBody(["token": c.refreshToken, "token_type_hint": "refresh_token", "client_id": c.clientID])
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    static func formBody(_ form: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return Data(form.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&").utf8)
    }

    private static var savedClientID: String? {
        load()?.clientID ?? (try? String(contentsOf: folder.appendingPathComponent("client-id"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A made-up name for this Mac's copy of the app, the same for every sign-in. It identifies nobody.
    static func hostID() -> String {
        let url = folder.appendingPathComponent("host-id")
        if let saved = (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines), saved.hasPrefix("urn:uuid:") { return saved }
        let id = "urn:uuid:" + UUID().uuidString.lowercased()
        try? Data(id.utf8).write(to: url, options: .atomic)
        return id
    }

    // MARK: Sign-in

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func decodeBase64url(_ s: String) -> Data? {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t)
    }

    static func random(_ count: Int = 32) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return base64url(Data(bytes))
    }

    /// PKCE: the challenge sent with the sign-in for a verifier only this app knows.
    static func challenge(for verifier: String) -> String {
        base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /// The page the browser is sent to. `clientID` nil is the first sign-in, which also registers the app.
    static func authorizeURL(clientID: String?, hostID: String, redirect: String, state: String, nonce: String, challenge: String,
                             idTokenHint: String? = nil, loginHint: String? = nil, askAgain: Bool = false) -> URL {
        var items = [URLQueryItem(name: "client_id", value: clientID ?? firstSignIn)]
        if clientID == nil { items.append(.init(name: "agent_name_hint", value: appName)) }
        items.append(.init(name: "ext_agent_host_id", value: hostID))
        if let idTokenHint { items.append(.init(name: "id_token_hint", value: idTokenHint)) }
        if let loginHint { items.append(.init(name: "login_hint", value: loginHint)) }
        // After plan use was declined once, the permission page has to be shown again for the owner to allow it.
        if askAgain { items.append(.init(name: "prompt", value: "consent")) }
        items += [.init(name: "response_type", value: "code"), .init(name: "redirect_uri", value: redirect), .init(name: "scope", value: scopes),
                  .init(name: "resource", value: resource), .init(name: "state", value: state), .init(name: "nonce", value: nonce),
                  .init(name: "code_challenge_method", value: "S256"), .init(name: "code_challenge", value: challenge)]
        var c = URLComponents(string: authorizeEndpoint)!
        c.queryItems = items
        // URLComponents leaves "+" and ":" as they are in a query; a server reads "+" as a space.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }

    /// Opens the browser for the owner to sign in and allow plan use, waits for it to come back, and keeps the result.
    @discardableResult
    static func signIn(askAgain: Bool = false, open: (URL) -> Void = { NSWorkspace.shared.open($0) }) async throws -> Credentials {
        guard let listener = Loopback() else { throw Failure.noListener }
        defer { listener.close() }
        let redirect = "http://127.0.0.1:\(listener.port)\(Loopback.path)"
        let state = random(), nonce = random(), verifier = random(48)
        let saved = load()
        let known = savedClientID
        open(authorizeURL(clientID: known, hostID: hostID(), redirect: redirect, state: state, nonce: nonce, challenge: challenge(for: verifier),
                          idTokenHint: saved?.idToken, loginHint: saved?.email, askAgain: askAgain))

        let query = await withTaskCancellationHandler { await listener.wait(seconds: 300) } onCancel: { listener.cancel() }
        guard let query else { throw listener.wasCancelled ? Failure.cancelled : Failure.timedOut }
        guard query["state"] == state else { throw Failure.badCallback("it doesn't belong to this sign-in") }
        if let error = query["error"] { if error == "access_denied" { throw Failure.declined } else { throw Failure.badCallback(error) } }
        guard let code = query["code"] else { throw Failure.badCallback("no code") }
        // A first sign-in brings the client ID this app was given; a return must not bring a different one.
        let clientID: String
        if let known {
            if let got = query["client_id"], got != known { throw Failure.badCallback("another app's client ID") }
            clientID = known
        } else {
            guard let got = query["client_id"], got != firstSignIn, !got.isEmpty else { throw Failure.badCallback("the registration didn't finish") }
            clientID = got
        }
        let reply = try await token(["grant_type": "authorization_code", "client_id": clientID, "code": code, "code_verifier": verifier,
                                     "redirect_uri": redirect, "resource": resource])
        guard let idToken = reply["id_token"] as? String, let access = reply["access_token"] as? String, let refresh = reply["refresh_token"] as? String else {
            throw Failure.badToken("the reply has no tokens")
        }
        let who = try await identity(idToken, clientID: clientID, nonce: nonce)
        if let saved, saved.subject != who.subject { throw Failure.badCallback("a different ChatGPT account than the one saved; sign out first") }
        let c = Credentials(email: who.email, subject: who.subject, clientID: clientID, idToken: idToken, accessToken: access, refreshToken: refresh,
                            scopes: (reply["scope"] as? String ?? "").split(separator: " ").map(String.init),
                            expiresAt: Date().addingTimeInterval(TimeInterval(reply["expires_in"] as? Int ?? 3600)))
        try save(c)
        return c
    }

    private static func token(_ form: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: tokenEndpoint)!)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "content-type")
        req.httpBody = formBody(form)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure.service(status, errorCode(json)) }
        return json
    }

    /// The machine-readable name of an error, never the whole reply (a reply can repeat what was sent).
    static func errorCode(_ json: [String: Any]) -> String {
        if let e = json["error"] as? [String: Any] {
            let code = (e["code"] as? String) ?? (e["type"] as? String) ?? String((e["message"] as? String ?? "").prefix(160))
            return (e["param"] as? String).map { "\(code) [\($0)]" } ?? code
        }
        return (json["error"] as? String) ?? String((json["detail"] as? String ?? "").prefix(160))
    }

    // MARK: Renewing

    private static let renewing = Renewer()

    /// A token that is good for at least the next two minutes, renewed when it isn't.
    static func current() async throws -> Credentials { try await renewing.current() }

    private actor Renewer {
        /// The renewal under way. An actor lets a second caller in while the first waits for the service, so
        /// without this both would renew, and the second would wait for ever on the lock the first one holds.
        private var underWay: Task<Credentials, Error>?

        func current() async throws -> Credentials {
            guard let c = ChatGPTPlan.load() else { throw Failure.notSignedIn }
            if c.expiresAt.timeIntervalSinceNow > 120 { return c }
            if let underWay { return try await underWay.value }
            let renewal = Task { try await Renewer.renew() }
            underWay = renewal
            defer { underWay = nil }
            return try await renewal.value
        }

        private static func renew() async throws -> Credentials {
            // The renewal token changes with every use: a test run and the app must not both spend the same one.
            // The lock is asked for without waiting in it, so no thread is ever held by another process's renewal.
            let lock = open(ChatGPTPlan.folder.appendingPathComponent("renew.lock").path, O_CREAT | O_RDWR, 0o600)
            defer { if lock >= 0 { flock(lock, LOCK_UN); close(lock) } }
            if lock >= 0 {
                var tries = 0
                while flock(lock, LOCK_EX | LOCK_NB) != 0 {
                    tries += 1
                    if tries > 150 { throw Failure.service(0, "another renewal didn't finish") }
                    try await Task.sleep(nanoseconds: 200_000_000)
                }
            }
            guard var now = ChatGPTPlan.load() else { throw Failure.notSignedIn }
            if now.expiresAt.timeIntervalSinceNow > 120 { return now }
            do {
                let reply = try await ChatGPTPlan.token(["grant_type": "refresh_token", "client_id": now.clientID, "refresh_token": now.refreshToken, "resource": ChatGPTPlan.resource])
                guard let access = reply["access_token"] as? String else { throw Failure.badToken("the renewal has no token") }
                now.accessToken = access
                if let r = reply["refresh_token"] as? String { now.refreshToken = r }
                if let i = reply["id_token"] as? String { now.idToken = i }
                if let s = reply["scope"] as? String { now.scopes = s.split(separator: " ").map(String.init) }
                now.expiresAt = Date().addingTimeInterval(TimeInterval(reply["expires_in"] as? Int ?? 3600))
                try ChatGPTPlan.save(now)
                return now
            } catch Failure.service(let code, let why) where ChatGPTPlan.endsSession(why) {
                // The renewal token is used up, expired or revoked: only a new sign-in helps.
                Log.write("chatgpt: renewal refused (\(code) \(why)); sign-in needed", key: "chatgpt")
                ChatGPTPlan.forget()
                throw Failure.notSignedIn
            }
        }
    }

    /// The errors a renewal gives when its token can't be used any more. Anything else (the network, the service
    /// being down) keeps the sign-in.
    static func endsSession(_ code: String) -> Bool {
        ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"].contains { code.contains($0) }
    }

    // MARK: The ID token

    /// Checks who signed in: the token must be signed by OpenAI, made for this app and this attempt, and not expired.
    static func identity(_ idToken: String, clientID: String, nonce: String) async throws -> (subject: String, email: String?) {
        let config = try await getJSON(issuer + "/.well-known/openid-configuration")
        guard let jwksURL = config["jwks_uri"] as? String, trusted(jwksURL) else { throw Failure.badToken("no keys to check it with") }
        let keys = (try await getJSON(jwksURL))["keys"] as? [[String: Any]] ?? []
        return try verify(idToken, keys: keys, issuer: issuer, clientID: clientID, nonce: nonce, now: Date())
    }

    /// An address the sign-in service names is only used when it is OpenAI's own (or, in `selfCheck`, the stand-in's).
    private static func trusted(_ url: String) -> Bool {
        guard let host = URL(string: url)?.host else { return false }
        if standIn { return url.hasPrefix(issuer + "/") }
        return url.hasPrefix("https://") && (host == "openai.com" || host.hasSuffix(".openai.com"))
    }

    private static func getJSON(_ url: String) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: url)!)
        req.timeoutInterval = 20
        let (data, _) = try await URLSession.shared.data(for: req)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    static func verify(_ jwt: String, keys: [[String: Any]], issuer: String, clientID: String, nonce: String, now: Date) throws -> (subject: String, email: String?) {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let h = decodeBase64url(parts[0]), let p = decodeBase64url(parts[1]), let signature = decodeBase64url(parts[2]),
              let header = (try? JSONSerialization.jsonObject(with: h)) as? [String: Any],
              let claims = (try? JSONSerialization.jsonObject(with: p)) as? [String: Any] else { throw Failure.badToken("not a token") }
        guard header["alg"] as? String == "RS256" else { throw Failure.badToken("signed in a way Emend doesn't check (\(header["alg"] as? String ?? "?"))") }
        let kid = header["kid"] as? String
        guard let jwk = keys.first(where: { $0["kty"] as? String == "RSA" && (kid == nil || $0["kid"] as? String == kid) }),
              let n = (jwk["n"] as? String).flatMap(decodeBase64url), let e = (jwk["e"] as? String).flatMap(decodeBase64url),
              let key = rsaKey(modulus: n, exponent: e) else { throw Failure.badToken("no matching key") }
        guard SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data((parts[0] + "." + parts[1]).utf8) as CFData, signature as CFData, nil) else {
            throw Failure.badToken("the signature is wrong")
        }
        let audience = (claims["aud"] as? [String]) ?? (claims["aud"] as? String).map { [$0] } ?? []
        guard claims["iss"] as? String == issuer else { throw Failure.badToken("wrong issuer") }
        guard audience.contains(clientID) else { throw Failure.badToken("made for another app") }
        guard let exp = (claims["exp"] as? NSNumber)?.doubleValue, exp > now.timeIntervalSince1970 else { throw Failure.badToken("expired") }
        guard claims["nonce"] as? String == nonce else { throw Failure.badToken("from another sign-in attempt") }
        guard let sub = claims["sub"] as? String, !sub.isEmpty else { throw Failure.badToken("names nobody") }
        return (sub, claims["email"] as? String)
    }

    /// An RSA public key from the two numbers a key set gives (as PKCS#1: SEQUENCE { INTEGER n, INTEGER e }).
    static func rsaKey(modulus: Data, exponent: Data) -> SecKey? {
        func length(_ n: Int) -> [UInt8] {
            if n < 128 { return [UInt8(n)] }
            var bytes: [UInt8] = [], v = n
            while v > 0 { bytes.insert(UInt8(v & 0xff), at: 0); v >>= 8 }
            return [0x80 | UInt8(bytes.count)] + bytes
        }
        func integer(_ d: Data) -> [UInt8] {
            var b = Array(d.drop { $0 == 0 })
            if b.isEmpty { b = [0] }
            if b[0] & 0x80 != 0 { b.insert(0, at: 0) }
            return [0x02] + length(b.count) + b
        }
        let body = integer(modulus) + integer(exponent)
        let der = Data([0x30] + length(body.count) + body)
        let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        return SecKeyCreateWithData(der as CFData, attrs as CFDictionary, nil)
    }

    // MARK: Models

    /// The models the signed-in account may use, as the service lists them for a picker.
    static func models() async throws -> [(slug: String, name: String)] {
        let c = try await current()
        var req = URLRequest(url: URL(string: resource + "/models")!)
        req.timeoutInterval = 30
        req.setValue("Bearer \(c.accessToken)", forHTTPHeaderField: "authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure.service(status, errorCode(json)) }
        let list = (json["models"] as? [[String: Any]]) ?? (json["data"] as? [[String: Any]]) ?? []
        return list.filter { ($0["visibility"] as? String ?? "list") == "list" }.compactMap { m in
            guard let slug = (m["slug"] as? String) ?? (m["id"] as? String) else { return nil }
            return (slug, m["display_name"] as? String ?? slug)
        }
    }

    /// The models to start with: the small fast one ("luna", else "mini") for checking, the first listed for rewrites.
    static func defaultModels(from slugs: [String]) -> (check: String, chat: String)? {
        guard let first = slugs.first else { return nil }
        let fast = slugs.first { $0.contains("luna") && !$0.contains("pro") } ?? slugs.first { $0.contains("luna") } ?? slugs.first { $0.contains("mini") } ?? first
        return (fast, first)
    }

    /// `--chatgpt-model SLUG` on the command line sends a test run's requests through the plan, whatever Settings say.
    static let forcedModel: String? = {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--chatgpt-model"), i + 1 < a.count else { return nil }
        return a[i + 1]
    }()
}

// MARK: - The reply stream

/// What a streamed Responses reply adds up to. Fed one line at a time.
struct ResponseStream {
    var text = ""
    var usage: Usage?
    var completed = false
    /// The error code of a reply that failed part-way (a usage limit can arrive after the text has started).
    var failure: String?

    mutating func feed(_ line: String) {
        guard line.hasPrefix("data:") else { return }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard payload != "[DONE]", let e = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { return }
        switch e["type"] as? String {
        case "response.output_text.delta":
            text += e["delta"] as? String ?? ""
        case "response.completed":
            completed = true
            if let u = (e["response"] as? [String: Any])?["usage"] as? [String: Any] {
                // Plan use has no price per request: it counts against the plan's allowance.
                usage = Usage(input: u["input_tokens"] as? Int ?? 0, output: u["output_tokens"] as? Int ?? 0, plan: true)
            }
        case "response.failed", "response.incomplete", "error":
            let r = (e["response"] as? [String: Any]) ?? e
            failure = ((r["error"] as? [String: Any])?["code"] as? String) ?? (e["code"] as? String) ?? (e["type"] as? String ?? "failed")
        default:
            break
        }
    }
}

// MARK: - When the plan can't answer

/// The owner's pay-per-token key steps in when the plan can't answer: its usage limit is reached, the sign-in ran
/// out, the account isn't let in, or the service is in trouble. Those requests are charged, and are counted and
/// shown like any other paid request. A request the service refuses as wrong (400) is not passed on: that is a
/// fault to see, not to pay around.
enum PlanFallback {
    /// The paid provider to use: one the owner has chosen models for. No keychain read here.
    static func target(_ choices: [String: ModelChoice]) -> (provider: Provider, check: String, chat: String)? {
        for p in [Provider.openrouter, .anthropic, .openai, .gemini] {
            if let c = choices[p.rawValue], !c.check.isEmpty { return (p, c.check, c.chat.isEmpty ? c.check : c.chat) }
        }
        return nil
    }

    /// Why the plan couldn't answer, in a few words for the cost panel. Nil for an error the paid key shouldn't cover.
    static func reason(_ error: Error) -> String? {
        switch error {
        case AIError.planLimit: return "usage limit reached"
        case AIError.signIn: return "sign-in needed"
        case AIError.http(let status, _) where status == 401 || status == 403: return "account not accepted"
        case AIError.http(let status, _) where status == 429 || status >= 500: return "service not available"
        case ChatGPTPlan.Failure.service: return "service not available"
        default: return nil
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var until = Date.distantPast
    nonisolated(unsafe) private static var why: String?

    /// While true the plan isn't tried: after a usage limit asking again each time would only slow every check down.
    static var resting: Bool { lock.lock(); defer { lock.unlock() }; return Date() < until }

    /// For the cost panel: why paid requests are being made in place of plan ones. Nil while the plan answers.
    static var notice: String? { lock.lock(); defer { lock.unlock() }; return why }

    static func stepIn(_ reason: String) {
        lock.lock()
        let first = why != reason
        why = reason
        if Date() >= until { until = Date().addingTimeInterval(reason == "usage limit reached" ? 900 : reason == "sign-in needed" ? 0 : 120) }
        lock.unlock()
        if first { Log.write("chatgpt: plan can't answer (\(reason)); using the pay-per-token key", key: "chatgpt-fallback") }
    }

    static func planAnswered() {
        lock.lock()
        let was = why
        why = nil
        until = .distantPast
        lock.unlock()
        if was != nil { Log.write("chatgpt: plan answers again", key: "chatgpt-fallback") }
    }
}

/// The plan first, the paid key when it can't answer. `plan` is nil while nobody is signed in.
struct PlanWithFallback: LLMClient {
    let plan: LLMClient?
    /// Reads the key when it is first needed, not before: a build macOS hasn't seen asks for the keychain then.
    let paid: @Sendable () -> LLMClient?

    func complete(system: String, messages: [ChatMessage], jsonSchema: [String: Any]?, purpose: AIPurpose) async throws -> String {
        var cause: Error = AIError.signIn
        var reason = PlanFallback.notice ?? "sign-in needed"
        if let plan, !PlanFallback.resting {
            do {
                let reply = try await plan.complete(system: system, messages: messages, jsonSchema: jsonSchema, purpose: purpose)
                PlanFallback.planAnswered()
                return reply
            } catch {
                guard let r = PlanFallback.reason(error) else { throw error }
                (cause, reason) = (error, r)
            }
        } else if plan != nil {
            cause = AIError.planLimit
        }
        guard let other = paid() else { throw cause }
        PlanFallback.stepIn(reason)
        return try await other.complete(system: system, messages: messages, jsonSchema: jsonSchema, purpose: purpose)
    }
}

// MARK: - The client

struct ChatGPTClient: LLMClient {
    let checkModel: String
    let chatModel: String

    /// Thinking levels, least first. Checks have to be quick, so they start with none; a rewrite gets a little.
    static let efforts = ["none", "minimal", "low"]
    /// The thinking level of the natural-wording pass, as an index into `efforts`. `--natural-effort` sets it for a test run.
    nonisolated(unsafe) static var wordingEffort = 0

    func complete(system: String, messages: [ChatMessage], jsonSchema: [String: Any]?, purpose: AIPurpose) async throws -> String {
        let body: [String: Any] = [
            "model": purpose.isFast ? checkModel : chatModel,
            "instructions": system,
            "input": messages.map { ["role": $0.role.rawValue, "content": $0.text] },
            "store": false,
            "stream": true,
        ]
        // Not every model takes every thinking level, and the documentation doesn't say whether this route takes a
        // reply schema. What is refused is remembered, so only the first request pays for finding out.
        var known = ChatGPTClient.learned.get()
        var lastError: Error = AIError.badResponse
        for _ in 0..<5 {
            var attempt = body
            let level = max(known.effort, purpose == .wording ? ChatGPTClient.wordingEffort : purpose.isFast ? 0 : 2)
            if level < ChatGPTClient.efforts.count { attempt["reasoning"] = ["effort": ChatGPTClient.efforts[level]] }
            if let schema = jsonSchema {
                if known.noSchema {
                    attempt["instructions"] = system + "\n\nReply with only a JSON object."
                } else {
                    attempt["text"] = ["format": ["type": "json_schema", "name": "result", "schema": schema, "strict": true]]
                }
            }
            do { return try await sendPatiently(attempt, purpose) } catch AIError.http(400, let why) {
                lastError = AIError.http(400, why)
                switch ChatGPTClient.refusedField(why, hadSchema: attempt["text"] != nil, hadReasoning: attempt["reasoning"] != nil) {
                case "text": known.noSchema = true
                case "reasoning": known.effort = level + 1
                default: throw lastError
                }
                ChatGPTClient.learned.set(known)
                Log.write("chatgpt: the plan route refused \(attempt["text"] != nil && known.noSchema ? "a reply schema" : "a thinking level"); going on without it", key: "chatgpt")
            }
        }
        throw lastError
    }

    /// Which part of a request a 400 is about: named in the error, else the schema first, then the thinking level.
    static func refusedField(_ why: String, hadSchema: Bool, hadReasoning: Bool) -> String? {
        let w = why.lowercased()
        if hadReasoning, w.contains("reasoning") || w.contains("effort") { return "reasoning" }
        if hadSchema, w.contains("text") || w.contains("schema") || w.contains("format") { return "text" }
        return hadSchema ? "text" : hadReasoning ? "reasoning" : nil
    }

    struct Learned { var noSchema = false; var effort = 0 }
    private final class LearnedBox: @unchecked Sendable {
        private var value = Learned()
        private let lock = NSLock()
        func get() -> Learned { lock.lock(); defer { lock.unlock() }; return value }
        func set(_ v: Learned) { lock.lock(); value = v; lock.unlock() }
    }
    private static let learned = LearnedBox()

    /// The plan route now and then answers 503 ("unavailable") to a request it takes a moment later: ask once more.
    private func sendPatiently(_ body: [String: Any], _ purpose: AIPurpose) async throws -> String {
        do { return try await send(body, purpose) } catch AIError.http(503, _) {
            try await Task.sleep(nanoseconds: 400_000_000)
            return try await send(body, purpose)
        }
    }

    private func send(_ body: [String: Any], _ purpose: AIPurpose) async throws -> String {
        let credentials: ChatGPTPlan.Credentials
        do { credentials = try await ChatGPTPlan.current() } catch ChatGPTPlan.Failure.notSignedIn { throw AIError.signIn }
        guard credentials.canUsePlan else { throw AIError.http(403, ChatGPTPlan.Failure.noPlanPermission.localizedDescription) }
        var req = URLRequest(url: URL(string: ChatGPTPlan.resource + "/responses")!)
        req.httpMethod = "POST"
        req.timeoutInterval = purpose.isFast ? 30 : 90
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue("text/event-stream", forHTTPHeaderField: "accept")
        req.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let started = Date()
        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var data = Data()
            for try await b in bytes { data.append(b); if data.count > 4000 { break } }
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let code = ChatGPTPlan.errorCode(json)
            throw code.contains("usage_limit") ? AIError.planLimit : AIError.http(status, code)
        }
        var stream = ResponseStream()
        for try await line in bytes.lines { stream.feed(line) }
        if let failure = stream.failure { throw failure.contains("usage_limit") ? AIError.planLimit : AIError.http(502, failure) }
        guard stream.completed, !stream.text.isEmpty else { throw AIError.badResponse }
        // The stand-in service of `--chatgpt selftest` is no use of the plan: it stays out of the cost.
        if var usage = stream.usage, ChatGPTPlan.resource.contains("api.openai.com") {
            // What the same request costs with a pay-per-token key, to show what the plan is worth.
            usage.cost = Usage.listPrice(body["model"] as? String ?? "", usage)
            Spend.record(usage, purpose: purpose, source: "chatgpt:" + (body["model"] as? String ?? ""), started: started)
        }
        return stream.text
    }
}

// MARK: - The sign-in's way back

/// A one-request web server on 127.0.0.1: the browser is sent here when the sign-in is done.
final class Loopback {
    static let path = "/auth/callback"
    let port: Int
    private let socketFD: Int32
    private let lock = NSLock()
    private var stop = false

    /// Stops waiting (the owner pressed Cancel).
    func cancel() { lock.lock(); stop = true; lock.unlock() }
    var wasCancelled: Bool { lock.lock(); defer { lock.unlock() }; return stop }

    /// Port 1455 is the one OpenAI's examples use; any free port is taken when it is busy.
    init?() {
        guard let (fd, port) = Loopback.bindLocal() else { return nil }
        socketFD = fd
        self.port = port
    }

    private static func bindLocal() -> (Int32, Int)? {
        for wanted in [1455, 0] {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { continue }
            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(wanted).bigEndian
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            guard bound == 0, listen(fd, 4) == 0 else { Darwin.close(fd); continue }
            var actual = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &actual) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
            return (fd, Int(in_port_t(bigEndian: actual.sin_port)))
        }
        return nil
    }

    func close() { Darwin.close(socketFD) }

    /// The query of the first request to the callback path, or nil when none comes in time.
    func wait(seconds: Int) async -> [String: String]? {
        let fd = socketFD
        return await withCheckedContinuation { done in
            DispatchQueue.global().async {
                let deadline = Date().addingTimeInterval(TimeInterval(seconds))
                while Date() < deadline, !self.wasCancelled {
                    var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                    guard poll(&p, 1, 500) > 0 else { continue }
                    let client = accept(fd, nil, nil)
                    guard client >= 0 else { continue }
                    var buffer = [UInt8](repeating: 0, count: 16_384)
                    var tv = timeval(tv_sec: 5, tv_usec: 0)
                    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                    let n = recv(client, &buffer, buffer.count, 0)
                    let request = n > 0 ? String(decoding: buffer[0..<n], as: UTF8.self) : ""
                    let query = Loopback.query(ofRequest: request)
                    let page = query == nil ? "Not here." : "<html><body style=\"font: 16px -apple-system; margin: 3em\"><h3>Emend</h3><p>You can close this tab and go back to what you were doing.</p></body></html>"
                    let reply = "HTTP/1.1 \(query == nil ? "404 Not Found" : "200 OK")\r\ncontent-type: text/html; charset=utf-8\r\ncontent-length: \(page.utf8.count)\r\nconnection: close\r\n\r\n\(page)"
                    _ = reply.withCString { send(client, $0, strlen($0), 0) }
                    Darwin.close(client)
                    if let query { done.resume(returning: query); return }
                }
                done.resume(returning: nil)
            }
        }
    }

    /// The query items of "GET /auth/callback?… HTTP/1.1"; nil for any other request (a browser also asks for an icon).
    static func query(ofRequest request: String) -> [String: String]? {
        let first = request.prefix { $0 != "\r" && $0 != "\n" }.split(separator: " ")
        guard first.count >= 2, first[0] == "GET", let c = URLComponents(string: "http://127.0.0.1" + first[1]), c.path == path else { return nil }
        var out: [String: String] = [:]
        for item in c.queryItems ?? [] { out[item.name] = item.value ?? "" }
        return out
    }
}

// MARK: - From the command line

extension ChatGPTPlan {
    /// `--chatgpt login | status | models | test [MODEL] | logout | selftest URL`. Prints what happened, never a token.
    static func command(_ args: [String]) async -> Bool {
        do {
            switch args.first ?? "status" {
            case "login":
                print("Opening your browser to sign in with ChatGPT. Waiting up to five minutes…")
                let c = try await signIn()
                print("Signed in. Permission to use the ChatGPT plan: \(c.canUsePlan ? "yes" : "NO"). The token is good for \(Int(c.expiresAt.timeIntervalSinceNow / 60)) minutes and renews itself.")
                return c.canUsePlan
            case "selftest":
                guard args.count > 1 else { print("Usage: --chatgpt selftest http://127.0.0.1:PORT"); return false }
                return await selfCheck(baseURL: args[1])
            case "logout":
                let told = await signOut()
                print("Signed out on this Mac\(told ? "" : ", but OpenAI couldn't be told to end the session"). To disconnect the app itself, use \(usageSettings).")
                return true
            case "models":
                let list = try await models()
                print("\(list.count) models for this account:")
                for m in list { print("  \(m.slug)  (\(m.name))") }
                return !list.isEmpty
            case "test":
                let model: String
                if args.count > 1 { model = args[1] } else {
                    guard let first = try await models().first?.slug else { print("No models listed for this account."); return false }
                    model = first
                }
                let client = ChatGPTClient(checkModel: model, chatModel: model)
                // An invented sentence, the same one each time.
                let user = "{\"sentences\":[{\"id\":1,\"text\":\"She dont know where is the keys and he have went home already.\"}]}"
                for schema in [nil, CorrectPrompt.schema] as [[String: Any]?] {
                    let start = Date()
                    let out = try await client.complete(system: CorrectPrompt.system(languageName: "English"), messages: [.init(role: .user, text: user)], jsonSchema: schema, purpose: .check)
                    print(String(format: "%@ %@: %.2f s → %@", model, schema == nil ? "plain" : "with schema", Date().timeIntervalSince(start), String(out.prefix(160))))
                }
                return true
            default:
                guard let c = load() else { print("Not signed in."); return false }
                print("Signed in. Plan permission: \(c.canUsePlan ? "yes" : "no"). Token good for \(Int(c.expiresAt.timeIntervalSinceNow / 60)) more minutes (it renews itself).")
                return true
            }
        } catch {
            print("Failed: \(error.localizedDescription)")
            return false
        }
    }
}

// MARK: - Checking the whole path without OpenAI

extension ChatGPTPlan {
    /// `--chatgpt selftest URL`: runs the sign-in, renewal, model list, requests and sign-out against a stand-in
    /// service on this Mac (URL must be http://127.0.0.1:port), with a folder of its own. No browser, no account,
    /// nothing sent to OpenAI. The stand-in plays the browser's part by answering the sign-in page with the redirect.
    static func selfCheck(baseURL: String) async -> Bool {
        guard baseURL.hasPrefix("http://127.0.0.1:"), !baseURL.dropFirst(17).contains("/") else {
            print("The stand-in must be at http://127.0.0.1:PORT")
            return false
        }
        issuer = baseURL
        resource = baseURL + "/v1"
        standIn = true
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("emend-chatgpt-selftest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }

        var failed = 0
        func check(_ ok: Bool, _ name: String) { print(ok ? "  ok   \(name)" : "  FAIL \(name)"); if !ok { failed += 1 } }
        func mode(_ m: String) async { _ = try? await URLSession.shared.data(from: URL(string: "\(baseURL)/control?mode=\(m)")!) }
        func stats() async -> [String: Any] {
            guard let (d, _) = try? await URLSession.shared.data(from: URL(string: "\(baseURL)/control")!) else { return [:] }
            return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        }
        let browser: (URL) -> Void = { url in Task { _ = try? await URLSession.shared.data(from: url) } }
        func outcome(_ work: () async throws -> Void) async -> String {
            do { try await work(); return "ok" } catch let f as Failure { return String(describing: f).components(separatedBy: "(")[0] } catch let e as AIError {
                return String(describing: e).components(separatedBy: "(")[0]
            } catch { return "other" }
        }

        // First sign-in: registers, checks the ID token, keeps the result.
        check(await outcome { try await signIn(open: browser) } == "ok", "first sign-in")
        let first = load()
        check(first?.clientID == "oaiapp_standin" && first?.canUsePlan == true && first?.subject == "user-1", "the issued client ID, identity and plan permission are kept")
        let perms = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.posixPermissions] as? NSNumber
        check(perms?.intValue == 0o600, "the sign-in file is readable by the owner only")
        var seen = await stats()
        check(seen["firstHadNameHint"] as? Bool == true && seen["firstClient"] as? String == firstSignIn, "first sign-in registers under the app's name")
        check((seen["hostIDs"] as? [String])?.first?.hasPrefix("urn:uuid:") == true, "a host ID is sent")

        // The stand-in's first token is nearly expired: the next use has to renew it, and renewal tokens rotate.
        // Several requests find it expiring at once, as a check and a suggestion do in the app: one renewal, and
        // none of them left waiting for another.
        let together = await withTaskGroup(of: Bool.self) { group -> Int in
            for _ in 0..<4 { group.addTask { (try? await current()) != nil } }
            group.addTask { try? await Task.sleep(nanoseconds: 20_000_000_000); return false }
            var good = 0
            for await ok in group { if ok { good += 1 } else { break } }
            group.cancelAll()
            return good
        }
        let renewals = (await stats())["renewals"] as? Int
        check(together == 4 && renewals == 1, "requests that find the token expiring together renew it once")
        let list = (try? await models()) ?? []
        check(list.map(\.slug) == ["standin-luna", "standin-big"], "models listed, hidden ones left out")
        let renewed = load()
        check(renewed?.accessToken != first?.accessToken && renewed?.refreshToken != first?.refreshToken, "an expiring token is renewed and the new renewal token kept")

        // Requests.
        let client = ChatGPTClient(checkModel: "standin-luna", chatModel: "standin-luna")
        var reply = ""
        check(await outcome { reply = try await client.complete(system: "s", messages: [.init(role: .user, text: "u")], jsonSchema: nil, purpose: .check) } == "ok" && reply == "Hello, world!", "a streamed reply is put together")
        // The stand-in refuses a reply schema: the client goes on without it, and doesn't ask again.
        check(await outcome { reply = try await client.complete(system: "s", messages: [.init(role: .user, text: "u")], jsonSchema: CorrectPrompt.schema, purpose: .check) } == "ok", "a refused reply schema is dropped")
        let before = (await stats())["responses"] as? Int ?? 0
        _ = try? await client.complete(system: "s", messages: [.init(role: .user, text: "u")], jsonSchema: CorrectPrompt.schema, purpose: .check)
        seen = await stats()
        check((seen["responses"] as? Int ?? 0) == before + 1, "what the route refuses is remembered")
        check(seen["badBodies"] as? Int == 0, "every request had store false, stream true, instructions, and no unsupported field")
        let limited = ChatGPTClient(checkModel: "standin-limit", chatModel: "standin-limit")
        check(await outcome { _ = try await limited.complete(system: "s", messages: [.init(role: .user, text: "u")], jsonSchema: nil, purpose: .check) } == "planLimit", "a usage limit that arrives mid-reply is reported as one")
        let busy = ChatGPTClient(checkModel: "standin-busy", chatModel: "standin-busy")
        check(await outcome { _ = try await busy.complete(system: "s", messages: [.init(role: .user, text: "u")], jsonSchema: nil, purpose: .check) } == "ok", "a request refused as unavailable is asked once more")
        let down = ChatGPTClient(checkModel: "standin-down", chatModel: "standin-down")
        let beforeDown = (await stats())["responses"] as? Int ?? 0
        let downOutcome = await outcome { _ = try await down.complete(system: "s", messages: [.init(role: .user, text: "u")], jsonSchema: nil, purpose: .check) }
        let afterDown = (await stats())["responses"] as? Int ?? 0
        check(downOutcome != "ok" && afterDown == beforeDown + 2, "a service that stays unavailable is asked twice, no more")
        // The paid key steps in for a limit, and the plan is left alone for a while after it.
        struct Paid: LLMClient { func complete(system: String, messages: [ChatMessage], jsonSchema: [String: Any]?, purpose: AIPurpose) async throws -> String { "paid" } }
        let ask = { (c: LLMClient) async -> String in (try? await c.complete(system: "s", messages: [.init(role: .user, text: "u")], jsonSchema: nil, purpose: .check)) ?? "error" }
        let guarded = PlanWithFallback(plan: limited, paid: { Paid() })
        let firstPaid = await ask(guarded)
        let beforeRest = (await stats())["responses"] as? Int ?? 0
        let secondPaid = await ask(guarded)
        let afterRest = (await stats())["responses"] as? Int ?? 0
        check(firstPaid == "paid" && secondPaid == "paid" && afterRest == beforeRest && PlanFallback.notice == "usage limit reached", "at the usage limit the paid key answers, and the plan isn't asked again straight away")
        PlanFallback.planAnswered()
        let healthy = await ask(PlanWithFallback(plan: client, paid: { Paid() }))
        check(healthy == "Hello, world!" && PlanFallback.notice == nil, "while the plan answers, the paid key is not used")
        let noKey = await outcome { _ = try await PlanWithFallback(plan: limited, paid: { nil }).complete(system: "s", messages: [.init(role: .user, text: "u")], jsonSchema: nil, purpose: .check) }
        check(noKey == "planLimit", "without a paid key the plan's own error is shown")
        PlanFallback.planAnswered()
        let nobody = await ask(PlanWithFallback(plan: nil, paid: { Paid() }))
        check(nobody == "paid" && PlanFallback.notice == "sign-in needed", "signed out, the paid key answers and the panel says why")
        PlanFallback.planAnswered()
        let cut = ChatGPTClient(checkModel: "standin-cut", chatModel: "standin-cut")
        check(await outcome { _ = try await cut.complete(system: "s", messages: [.init(role: .user, text: "u")], jsonSchema: nil, purpose: .check) } == "badResponse", "a reply that stops before it is complete is not used")

        check(seen["lastEffort"] as? String == "none", "a check asks for no thinking")
        let picky = ChatGPTClient(checkModel: "standin-picky", chatModel: "standin-picky")
        check(await outcome { reply = try await picky.complete(system: "s", messages: [.init(role: .user, text: "u")], jsonSchema: nil, purpose: .check) } == "ok" && reply == "Hello, world!",
              "a model that refuses a thinking level gets the next one up")
        seen = await stats()
        check(seen["lastEffort"] as? String == "low", "and the level it took is the one used from then on")

        // Signing in again: no new registration, and nothing that doesn't belong to this attempt is accepted.
        check(await outcome { try await signIn(open: browser) } == "ok", "signing in again")
        seen = await stats()
        check(seen["returnHadNameHint"] as? Bool == false && seen["returnClient"] as? String == "oaiapp_standin" && seen["returnHadIDHint"] as? Bool == true, "a return uses the issued client ID and names the account")
        let good = load()
        for (m, want, name) in [("badstate", "badCallback", "an answer for another attempt is refused"),
                                ("denied", "declined", "a declined sign-in is reported as declined"),
                                ("otherclient", "badCallback", "another app's client ID is refused"),
                                ("badsignature", "badToken", "an ID token signed by someone else is refused"),
                                ("badnonce", "badToken", "an ID token from another attempt is refused"),
                                ("otheruser", "badCallback", "another account doesn't replace the saved one")] {
            await mode(m)
            check(await outcome { try await signIn(open: browser) } == want, name)
        }
        await mode("ok")
        check(load() == good, "a refused sign-in leaves the saved one as it was")

        // A renewal token that is refused: the tokens are dropped, and the next request says to sign in.
        check(await signOut(), "signing out ends the session at the service")
        seen = await stats()
        check(load() == nil && seen["revoked"] as? Int == 1, "signing out forgets the tokens")
        check(await outcome { _ = try await client.complete(system: "s", messages: [.init(role: .user, text: "u")], jsonSchema: nil, purpose: .check) } == "signIn", "a request while signed out asks for a sign-in")
        print(failed == 0 ? "All passed" : "\(failed) failed")
        return failed == 0
    }
}
