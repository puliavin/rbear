import SwiftUI
import CryptoKit
import RBearCore

/// Drives the first-run / server-change setup using the user's own ssh (agent / keychain).
@MainActor
final class SetupRunner: ObservableObject {
    enum StepState: Equatable { case pending, running, done, failed }

    struct Step: Identifiable {
        let id: Int
        let title: String
        var state: StepState = .pending
        var note: String?
    }

    @Published var steps: [Step] = []
    @Published private(set) var running = false
    @Published var finished = false
    @Published var errorTitle: String?
    @Published var errorDetail: String?
    @Published var showSSHHint = false
    /// The pinned host keys as "TYPE SHA256:…" (shown so the user can compare them).
    @Published private(set) var fingerprints: [String] = []
    /// The last step (the VPN service tests and saves) is running; it can't be stopped.
    @Published private(set) var finishing = false

    let server: ServerProfile
    let keyPath: String?
    /// False in previews: never touch ssh or the helper.
    let autoStart: Bool
    private var task: Task<Void, Never>?

    init(server: ServerProfile, keyPath: String?, autoStart: Bool = true) {
        self.server = server
        self.keyPath = keyPath
        self.autoStart = autoStart
        reset()
    }

    private func reset() {
        steps = [
            Step(id: 0, title: "Checking SSH access to \(server.user)@\(server.ip)"),
            Step(id: 1, title: "Creating the tunnel key"),
            Step(id: 2, title: "Installing the key on the server"),
            Step(id: 3, title: "Server keys"),
            Step(id: 4, title: "Testing the tunnel and saving settings"),
        ]
        finished = false
        errorTitle = nil
        errorDetail = nil
        showSSHHint = false
        fingerprints = []
        finishing = false
    }

    /// Starts a run unless one is already going (there is only ever one).
    func start() {
        guard !running, !finished else { return }
        task?.cancel()
        task = Task { await run() }
    }

    /// Stops the run: the current ssh is terminated, later steps are skipped.
    func stop() {
        task?.cancel()
        task = nil
    }

    private var keyFile: String? {
        guard let k = keyPath?.trimmingCharacters(in: .whitespaces), !k.isEmpty else { return nil }
        return (k as NSString).expandingTildeInPath
    }

    /// The user's ssh, with anything in ~/.ssh/config that could interfere switched off.
    private var sshArgs: [String] {
        var a = ["-T",
                 "-o", "BatchMode=yes", "-o", "UseKeychain=yes",
                 "-o", "StrictHostKeyChecking=accept-new", "-o", "ConnectTimeout=10",
                 "-o", "RemoteCommand=none", "-o", "RequestTTY=no",
                 "-o", "ControlMaster=no", "-o", "ControlPath=none",
                 "-o", "ClearAllForwardings=yes", "-o", "PermitLocalCommand=no",
                 "-o", "LogLevel=ERROR", "-o", "Compression=no",
                 "-p", String(server.port)]
        if let k = keyFile { a += ["-i", k, "-o", "IdentitiesOnly=yes"] }
        a.append("\(server.user)@\(server.ip)")
        return a
    }

    private func ssh(_ remote: String, input: String? = nil, timeout: TimeInterval = 45) async -> Proc.Result {
        await Proc.run("/usr/bin/ssh", sshArgs + [remote], input: input, timeout: timeout)
    }

    private func set(_ i: Int, _ s: StepState, note: String? = nil) {
        steps[i].state = s
        if let note { steps[i].note = note }
    }

    private func fail(_ i: Int, _ title: String, _ detail: String?) {
        set(i, .failed)
        errorTitle = title
        let d = detail?.trimmingCharacters(in: .whitespacesAndNewlines)
        errorDetail = (d?.isEmpty ?? true) ? nil : d
    }

    private static func sshFailureText(_ r: Proc.Result) -> String {
        if r.timedOut { return "ssh timed out.\n" + r.stderr }
        return r.stderr.isEmpty ? "ssh exited with code \(r.status)" : r.stderr
    }

    /// Adds the tunnel key restricted to port forwarding. If the key is already
    /// there in any other form (e.g. without the restrictions), those lines are
    /// replaced by the restricted one. Runs as `sh -s` with this script on stdin,
    /// so it works whatever the user's login shell is (POSIX sh only). Matching is
    /// by fixed strings (`grep -F`), never by regex: key bodies contain `+` and `/`.
    private static func installScript(keyBody: String, pub: String) -> String {
        """
        umask 077
        mkdir -p "$HOME/.ssh" && touch "$HOME/.ssh/authorized_keys" || exit 1
        f="$HOME/.ssh/authorized_keys"
        key='\(keyBody)'
        line='restrict,port-forwarding,command="/bin/false" \(pub)'
        if grep -F "$key" "$f" | grep -qvxF "$line"; then
            tmp="$f.rbear.$$"
            grep -vF "$key" "$f" > "$tmp"
            if [ $? -gt 1 ]; then rm -f "$tmp"; exit 1; fi
            # Rewrite in place (cat, not mv) to keep the file's owner, mode and links.
            cat "$tmp" > "$f" || { rm -f "$tmp"; exit 1; }
            rm -f "$tmp"
        fi
        grep -qxF "$line" "$f" && exit 0
        if [ -s "$f" ] && [ -n "$(tail -c 1 "$f")" ]; then echo >> "$f"; fi
        printf '%s\\n' "$line" >> "$f"

        """
    }

    /// "ssh-ed25519 AAAA…" -> "ED25519 SHA256:…" (as `ssh-keygen -lf` prints it).
    static func fingerprint(_ key: String) -> String {
        let f = key.split(separator: " ")
        guard f.count >= 2, let blob = Data(base64Encoded: String(f[1])) else { return key }
        let hash = Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let type: String
        switch f[0] {
        case "ssh-ed25519": type = "ED25519"
        case "ssh-rsa": type = "RSA"
        default: type = f[0].hasPrefix("ecdsa") ? "ECDSA" : String(f[0])
        }
        return "\(type) SHA256:\(hash)"
    }

    /// The known_hosts files the user's ssh reads for this server (`ssh -G`).
    private func knownHostsFiles() async -> [String] {
        let g = await Proc.run("/usr/bin/ssh", ["-G"] + sshArgs, timeout: 10)
        var files: [String] = []
        for line in g.stdout.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: " ").map(String.init)
            guard let k = f.first?.lowercased(), k == "userknownhostsfile" || k == "globalknownhostsfile" else { continue }
            files += f.dropFirst().map { ($0 as NSString).expandingTildeInPath }
        }
        if files.isEmpty { files = [("~/.ssh/known_hosts" as NSString).expandingTildeInPath] }
        return files.filter { FileManager.default.isReadableFile(atPath: $0) }
    }

    /// Host keys the user's own ssh trusts for this server (hashed entries included;
    /// @revoked / @cert-authority lines are ignored).
    private func acceptedHostKeys() async -> Set<String> {
        var keys = Set<String>()
        for file in await knownHostsFiles() {
            let r = await Proc.run("/usr/bin/ssh-keygen", ["-F", server.hostSpec, "-f", file], timeout: 10)
            let lines = r.stdout.components(separatedBy: .newlines)
                .filter { !$0.hasPrefix("#") && !$0.hasPrefix("@") }
            keys.formUnion(RBSettings.normalizeHostKeys(lines))
        }
        return keys
    }

    private func run() async {
        guard !running else { return }
        reset()
        running = true
        defer { running = false; task = nil }

        // The tunnel in use can't move to another address under the running VPN.
        // (Other servers are fine: the kill switch lets SSH to every listed server
        // through, and a new one is reached through the tunnel itself.)
        let model = AppModel.shared
        if model.isInUse(server.id),
           let cur = model.status?.settings.server(server.id), cur.endpoint != server.endpoint {
            return fail(0, "Turn off the VPN first to change the address of the server it's using", nil)
        }

        // a. Our own SSH access works
        set(0, .running)
        let test = await ssh("true", timeout: 30)
        if Task.isCancelled { return }
        guard test.ok else {
            showSSHHint = true
            return fail(0, "Couldn't connect to the server over SSH", Self.sshFailureText(test))
        }
        // The keys ssh just accepted (or already knew): only these get pinned.
        let accepted = await acceptedHostKeys()
        if Task.isCancelled { return }
        set(0, .done)

        // b. Daemon creates (or reuses) the tunnel key
        set(1, .running)
        let pub: String
        do {
            let r = try await Daemon.send(Request(.prepareSetup, server: server), timeout: 30)
            pub = (r.publicKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return fail(1, "The VPN service couldn't create the key", error.localizedDescription)
        }
        if Task.isCancelled { return }
        let fields = pub.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count >= 2, RB.hostKeyTypes.contains(String(fields[0])) || fields[0].hasPrefix("ssh-"),
              fields[1].range(of: "^[A-Za-z0-9+/=]+$", options: .regularExpression) != nil,
              !pub.contains("'"), !pub.contains("\n"), !pub.contains("\\") else {
            return fail(1, "The VPN service returned an invalid key", pub)
        }
        let keyBody = String(fields[1])
        set(1, .done, note: String(fields[0]))

        // c. Install it on the server, restricted to port forwarding
        set(2, .running)
        let inst = await ssh("sh -s", input: Self.installScript(keyBody: keyBody, pub: pub))
        if Task.isCancelled { return }
        guard inst.ok else {
            return fail(2, "Couldn't add the key to ~/.ssh/authorized_keys", Self.sshFailureText(inst))
        }
        set(2, .done)

        // d. Server host keys (pinned by the daemon): read over our authenticated
        //    ssh; if the files aren't readable, fall back to ssh-keyscan. Either way,
        //    keep only keys the user's own ssh has accepted for this server.
        set(3, .running)
        guard !accepted.isEmpty else {
            return fail(3, "Your Mac doesn't have this server's key on record",
                        "ssh connected, but no key for \(server.hostSpec) was found in your known_hosts. Connect once in Terminal (ssh -p \(server.port) \(server.user)@\(server.ip)), check the fingerprint, then try again.")
        }
        let hk = await ssh("cat /etc/ssh/ssh_host_*_key.pub")
        if Task.isCancelled { return }
        let reported = RBSettings.normalizeHostKeys(hk.stdout.components(separatedBy: .newlines))
        var hostKeys = reported.filter { accepted.contains($0) }
        var detail: String?
        if reported.isEmpty {
            let scan = await Proc.run("/usr/bin/ssh-keyscan",
                                      ["-T", "10", "-p", String(server.port), server.ip], timeout: 30)
            if Task.isCancelled { return }
            let scanned = RBSettings.normalizeHostKeys(scan.stdout.components(separatedBy: .newlines))
            hostKeys = scanned.filter { accepted.contains($0) }
            if scanned.isEmpty {
                detail = scan.ok ? "Neither /etc/ssh/ssh_host_*_key.pub nor ssh-keyscan returned usable keys."
                                 : Self.sshFailureText(scan)
            }
        }
        guard !hostKeys.isEmpty else {
            return fail(3, "The server's keys don't match the ones your Mac knows",
                        detail ?? "None of the keys the server reported is in your known_hosts for \(server.hostSpec). If the server was reinstalled, remove its old entry (ssh-keygen -R \(server.hostSpec)), connect once in Terminal to check the new fingerprint, then try again.")
        }
        fingerprints = hostKeys.map(Self.fingerprint)
        set(3, .done, note: hostKeys.count == 1 ? "1 key" : "\(hostKeys.count) keys")

        // e. Daemon verifies forwarding with the new key and saves everything (up to ~30 s)
        set(4, .running)
        finishing = true
        defer { finishing = false }
        do {
            _ = try await Daemon.send(Request(.completeSetup, server: server, hostKeys: hostKeys), timeout: 90)
        } catch {
            return fail(4, "Tunnel test failed", error.localizedDescription)
        }
        set(4, .done)
        finished = true
        await AppModel.shared.refresh()
    }
}

