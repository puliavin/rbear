import SwiftUI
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
            Step(id: 0, title: "Проверка SSH-доступа к \(server.user)@\(server.ip)"),
            Step(id: 1, title: "Создание ключа туннеля"),
            Step(id: 2, title: "Установка ключа на сервер"),
            Step(id: 3, title: "Получение ключей сервера"),
            Step(id: 4, title: "Проверка туннеля и сохранение настроек"),
        ]
        finished = false
        errorTitle = nil
        errorDetail = nil
        showSSHHint = false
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
        if r.timedOut { return "Превышено время ожидания ssh.\n" + r.stderr }
        return r.stderr.isEmpty ? "ssh завершился с кодом \(r.status)" : r.stderr
    }

    /// Appends the tunnel key, restricted to port forwarding. Runs as `sh -s` with
    /// this script on stdin, so it works whatever the user's login shell is.
    private static func installScript(keyBody: String, pub: String) -> String {
        """
        umask 077
        mkdir -p "$HOME/.ssh" && touch "$HOME/.ssh/authorized_keys" || exit 1
        f="$HOME/.ssh/authorized_keys"
        grep -qF '\(keyBody)' "$f" && exit 0
        if [ -s "$f" ] && [ -n "$(tail -c 1 "$f")" ]; then echo >> "$f"; fi
        printf '%s\\n' 'restrict,port-forwarding,command="/bin/false" \(pub)' >> "$f"

        """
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
        if model.endpointLocked(server.id),
           let cur = model.status?.settings.server(server.id), cur.endpoint != server.endpoint {
            return fail(0, "Чтобы сменить адрес сервера, через который работает VPN, сначала выключите VPN", nil)
        }

        // a. Our own SSH access works
        set(0, .running)
        let test = await ssh("true", timeout: 30)
        if Task.isCancelled { return }
        guard test.ok else {
            showSSHHint = true
            return fail(0, "Не удалось подключиться к серверу по SSH", Self.sshFailureText(test))
        }
        set(0, .done)

        // b. Daemon creates (or reuses) the tunnel key
        set(1, .running)
        let pub: String
        do {
            let r = try await Daemon.send(Request(.prepareSetup, server: server), timeout: 30)
            pub = (r.publicKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return fail(1, "Помощник не смог подготовить ключ", error.localizedDescription)
        }
        if Task.isCancelled { return }
        let fields = pub.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count >= 2, RB.hostKeyTypes.contains(String(fields[0])) || fields[0].hasPrefix("ssh-"),
              fields[1].range(of: "^[A-Za-z0-9+/=]+$", options: .regularExpression) != nil,
              !pub.contains("'"), !pub.contains("\n"), !pub.contains("\\") else {
            return fail(1, "Помощник вернул некорректный публичный ключ", pub)
        }
        let keyBody = String(fields[1])
        set(1, .done, note: String(fields[0]))

        // c. Install it on the server, restricted to port forwarding
        set(2, .running)
        let inst = await ssh("sh -s", input: Self.installScript(keyBody: keyBody, pub: pub))
        if Task.isCancelled { return }
        guard inst.ok else {
            return fail(2, "Не удалось добавить ключ в ~/.ssh/authorized_keys", Self.sshFailureText(inst))
        }
        set(2, .done)

        // d. Server host keys (pinned by the daemon): read over our authenticated
        //    ssh; if the files aren't readable, fall back to ssh-keyscan.
        set(3, .running)
        let hk = await ssh("cat /etc/ssh/ssh_host_*_key.pub")
        if Task.isCancelled { return }
        var hostKeys = RBSettings.normalizeHostKeys(hk.stdout.components(separatedBy: .newlines))
        var scanFailure: String?
        if hostKeys.isEmpty {
            let scan = await Proc.run("/usr/bin/ssh-keyscan",
                                      ["-T", "10", "-p", String(server.port), server.ip], timeout: 30)
            if Task.isCancelled { return }
            hostKeys = RBSettings.normalizeHostKeys(scan.stdout.components(separatedBy: .newlines))
            if hostKeys.isEmpty { scanFailure = scan.ok ? nil : Self.sshFailureText(scan) }
        }
        guard !hostKeys.isEmpty else {
            return fail(3, "Не удалось получить ключи сервера",
                        scanFailure ?? "Ни /etc/ssh/ssh_host_*_key.pub, ни ssh-keyscan не вернули подходящих ключей.")
        }
        set(3, .done, note: "\(hostKeys.count) шт.")

        // e. Daemon verifies forwarding with the new key and saves everything (up to ~30 s)
        set(4, .running)
        do {
            _ = try await Daemon.send(Request(.completeSetup, server: server, hostKeys: hostKeys), timeout: 90)
        } catch {
            if Task.isCancelled { return }
            return fail(4, "Проверка туннеля не прошла", error.localizedDescription)
        }
        set(4, .done)
        finished = true
        await AppModel.shared.refresh()
    }
}

