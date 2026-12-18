import Combine
import SwiftUI

/// The ChatGPT sign-in as Settings shows it. The tokens stay in `ChatGPTPlan`; this holds only what is on screen.
@MainActor
final class ChatGPTAccount: ObservableObject {
    static let shared = ChatGPTAccount()

    enum State: Equatable {
        case signedOut, signingIn
        /// `plan` false: signed in, but the owner didn't allow plan use.
        case signedIn(email: String?, plan: Bool)
        case failed(String)
    }

    @Published private(set) var state: State = .signedOut
    /// The one-time "You're using your ChatGPT plan" notice is up.
    @Published var showNotice = false
    private var attempt: Task<Void, Never>?

    private init() { refresh() }

    var isSignedIn: Bool { if case .signedIn = state { return true } else { return false } }

    /// Reads the saved sign-in again (a renewal that was refused removes it).
    func refresh() {
        guard state != .signingIn, !previewing else { return }
        let now: State = ChatGPTPlan.load().map { .signedIn(email: $0.email, plan: $0.canUsePlan) } ?? .signedOut
        if case .failed = state, now == .signedOut { return }
        if now != state { state = now }
    }

    /// Opens the browser. `askAgain` shows OpenAI's permission page again, to allow plan use after declining it.
    func signIn(askAgain: Bool = false) {
        guard state != .signingIn else { return }
        state = .signingIn
        attempt = Task {
            do {
                let c = try await ChatGPTPlan.signIn(askAgain: askAgain)
                state = .signedIn(email: c.email, plan: c.canUsePlan)
                if c.canUsePlan, !AppSettings.shared.chatGPTNoticeSeen { showNotice = true }
                Log.write("chatgpt: signed in, plan use \(c.canUsePlan ? "allowed" : "not allowed")", key: "chatgpt")
            } catch ChatGPTPlan.Failure.cancelled {
                state = .signedOut
                refresh()
            } catch {
                Log.write("chatgpt: sign-in failed (\(String(describing: type(of: error))))", key: "chatgpt")
                state = .failed(error.localizedDescription)
            }
            Coordinator.shared.checker.invalidate()
        }
    }

    func cancel() { attempt?.cancel() }

    /// For `--snapshot`: shows a state without signing in, and keeps it until `preview(nil)`.
    func preview(_ s: State?) {
        previewing = s != nil
        if let s { state = s } else { state = .signedOut; refresh() }
    }
    private var previewing = false

    func signOut() {
        Task {
            let told = await ChatGPTPlan.signOut()
            state = told ? .signedOut : .failed("Signed out on this Mac. OpenAI couldn't be told to end the session: you can disconnect Emend in ChatGPT's settings.")
            Coordinator.shared.checker.invalidate()
        }
    }
}

/// Settings → AI Engine, with "ChatGPT plan" as the provider: the sign-in, who is signed in, and where usage is managed.
struct ChatGPTSection: View {
    @ObservedObject var account = ChatGPTAccount.shared
    @ObservedObject var settings = AppSettings.shared

    private var usage: URL { URL(string: ChatGPTPlan.usageSettings)! }

    var body: some View {
        Group {
            switch account.state {
            case .signedOut, .failed:
                LabeledContent("Use your ChatGPT plan") {
                    Button { account.signIn() } label: {
                        Text("Continue with ChatGPT").font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(Color.black, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                Text("Opens your browser. You sign in at OpenAI and allow Emend to use your plan for its requests. Emend never sees your password, and gets no access to your ChatGPT conversations.")
                    .font(.caption).foregroundStyle(.secondary)
                if case .failed(let why) = account.state {
                    Text(why).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            case .signingIn:
                LabeledContent("Use your ChatGPT plan") {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Waiting for you in the browser…").foregroundStyle(.secondary)
                        Button("Cancel") { account.cancel() }
                    }
                }
            case .signedIn(let email, let plan):
                LabeledContent("Account") {
                    HStack {
                        if plan {
                            Label("Using ChatGPT plan", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Label("Plan use not allowed", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        if let email { Text(email).foregroundStyle(.secondary).lineLimit(1) }
                        Button("Sign out") { account.signOut() }
                    }
                }
                if plan {
                    HStack {
                        Text("Emend's requests count against your plan's allowance, not a pay-per-token key. ChatGPT shows how much is left and lets you cap what Emend may use.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Link("Manage usage", destination: usage)
                    }
                } else {
                    HStack {
                        Text("You signed in without allowing Emend to use your plan, so it can't check with it.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Allow plan use…") { account.signIn(askAgain: true) }
                    }
                }
            }
            if let other = PlanFallback.target(settings.modelChoices) {
                Toggle(isOn: $settings.planFallback) {
                    Text("Use my \(other.provider.label) key when the plan can't answer")
                    Text("At the plan's usage limit, when the sign-in has run out or ChatGPT is unavailable, checks go on with \(other.check). Those requests are charged and show in the menu bar cost.")
                }
            }
        }
        .onAppear { account.refresh() }
        .alert("You're using your ChatGPT plan", isPresented: $account.showNotice) {
            Button("Got it") { settings.chatGPTNoticeSeen = true }
        } message: {
            Text("Emend's AI requests now use your ChatGPT plan's allowance. You can see the usage and set a limit for Emend in ChatGPT's settings, under Usage.")
        }
    }
}
