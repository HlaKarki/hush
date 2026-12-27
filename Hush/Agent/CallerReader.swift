import Foundation
import HushCore
import LightweightCodeRequirements
import Security

// Names who holds a control connection, from the running processes and never from what the client says.
struct CallerReader {
    struct Peer {
        let pid: Int32
        let token: audit_token_t
    }

    let agent: String

    init(agent: URL) {
        self.agent = Self.realFile(agent.path) ?? agent.path
    }

    // The socket names whoever used it last, so this runs once, at accept.
    static func peer(of fd: Int32) -> Peer? {
        var pid: Int32 = 0
        var pidSize = socklen_t(MemoryLayout<Int32>.size)
        var token = audit_token_t()
        var tokenSize = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &pidSize) == 0,
              getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &tokenSize) == 0 else { return nil }
        return Peer(pid: pid, token: token)
    }

    // nil means the peer ended or became another program while this read it.
    func read(_ peer: Peer, stored: [Signer] = []) -> Caller? {
        var chain: [Hop] = []
        var pid = peer.pid
        var driven = false
        while pid > 1, chain.count < 64, let facts = Self.facts(pid) {
            let role: Hop.Role
            let token = pid == peer.pid ? peer.token : Self.token(of: pid)
            if facts.pbsi_uid != getuid() {
                role = .closed(name: Self.path(of: pid).map { ($0 as NSString).lastPathComponent } ?? "A program")
            } else if driven {
                role = .unread
            } else if let token {
                role = self.role(of: pid, token: token, stored: stored)
            } else {
                role = .closed(name: "A program")
            }
            // A parent that ended leaves its pid free for another program, so the link has to hold after the read too.
            if let child = chain.last?.process.pid, Self.facts(child)?.pbsi_ppid != UInt32(pid) { break }
            chain.append(Hop(process: ProcessStamp(pid: pid, started: Self.started(pid)), role: role))
            if case .closed = role { break }
            if case .program = role { driven = true }
            pid = Int32(bitPattern: facts.pbsi_ppid)
        }
        if case .closed? = chain.first?.role { return Caller(chain: chain) }
        guard let now = Self.token(of: peer.pid), Self.same(now, peer.token) else { return nil }
        return Caller(chain: chain)
    }

    private func role(of pid: Int32, token: audit_token_t, stored: [Signer]) -> Hop.Role {
        let launch = Self.launch(of: pid)
        let identifier = SecTaskCreateWithAuditToken(nil, token).flatMap { SecTaskCopySigningIdentifier($0, nil) as String? }
        if let signer = ScriptHost.signers.first(where: { $0.identifier == identifier && Self.passes($0, token) }), let host = ScriptHost(signer: signer) {
            guard let launch else { return .host(.inline, signer: signer) }
            return .host(host.script(arguments: launch.arguments, folder: Self.folder(of: pid) ?? "/", agent: agent, resolve: Self.realFile), signer: signer)
        }
        // macOS has no path for a program whose file is gone, like an app that updated itself, so the path it launched with stands in.
        let path = Self.path(of: pid) ?? launch?.path ?? ""
        let file = (path as NSString).lastPathComponent
        let read = Signing(token: token)
        // The files of Apple's developer tools name a team while the kernel runs them as Apple's own, so both get a try.
        if let signer = [read?.signer, identifier.map(Signer.apple)].compactMap({ $0 }).first(where: { Self.passes($0, token) }) {
            if case .apple = signer, !path.contains(".app/Contents/") { return .tool }
            return .program(signer: signer, name: read?.name ?? file, maker: read?.maker)
        }
        return .program(signer: stored.first { Self.passes($0, token) }, name: file, maker: nil)
    }

    // The kernel answers for the running process, so a deleted or replaced file changes nothing.
    private static func passes(_ signer: Signer, _ token: audit_token_t) -> Bool {
        guard signer.checkable, let task = SecTaskCreateWithAuditToken(nil, token) else { return false }
        do {
            let need = switch signer {
            case .team(let identifier, let team):
                try ProcessCodeRequirement.allOf {
                    SigningIdentifier(identifier)
                    TeamIdentifier(team)
                    ValidationCategory.in(.testflight, .development, .appStore, .enterprise, .developerID)
                }
            case .apple(let identifier):
                try ProcessCodeRequirement.allOf {
                    SigningIdentifier(identifier)
                    ValidationCategory(.platform)
                }
            case .adHoc(let hash):
                try ProcessCodeRequirement.allOf { CodeDirectoryHash(hash) }
            }
            return try SecTaskValidateForRequirement(task: task, requirement: need)
        } catch {
            return false
        }
    }

    // What the program's file says about it, which counts only once the running process passes for the same signer.
    private struct Signing {
        let signer: Signer
        let name: String?
        let maker: String?

        init?(token: audit_token_t) {
            var code: SecCode?
            var file: SecStaticCode?
            var read: CFDictionary?
            let guest = [kSecGuestAttributeAudit: withUnsafeBytes(of: token) { Data($0) }] as CFDictionary
            guard SecCodeCopyGuestWithAttributes(nil, guest, [], &code) == errSecSuccess, let code,
                  SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
                  SecCodeCopySigningInformation(file, SecCSFlags(rawValue: kSecCSSigningInformation), &read) == errSecSuccess,
                  let info = read as? [CFString: Any], let hash = info[kSecCodeInfoUnique] as? Data else { return nil }
            let identifier = info[kSecCodeInfoIdentifier] as? String ?? ""
            if let team = info[kSecCodeInfoTeamIdentifier] as? String {
                signer = .team(identifier: identifier, team: team)
            } else if info[kSecCodeInfoPlatformIdentifier] != nil {
                signer = .apple(identifier: identifier)
            } else {
                signer = .adHoc(hash: hash)
            }
            let plist = info[kSecCodeInfoPList] as? [String: Any]
            name = (plist?["CFBundleDisplayName"] ?? plist?["CFBundleName"]) as? String
            maker = (info[kSecCodeInfoCertificates] as? [SecCertificate])?.first.flatMap(Self.organization)
        }

        private static func organization(_ certificate: SecCertificate) -> String? {
            let subject = kSecOIDX509V1SubjectName
            guard let values = SecCertificateCopyValues(certificate, [subject] as CFArray, nil) as? [CFString: [CFString: Any]],
                  let parts = values[subject]?[kSecPropertyKeyValue] as? [[CFString: Any]] else { return nil }
            let name = parts.first { $0[kSecPropertyKeyLabel] as? String == kSecOIDOrganizationName as String }?[kSecPropertyKeyValue] as? String
            // Apple signs every App Store app again as itself, so its name there says nothing about who made the app.
            return name == "Apple Inc." ? nil : name
        }
    }

    private static func facts(_ pid: Int32) -> proc_bsdshortinfo? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        return proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size ? info : nil
    }

    // In microseconds, and 0 for another user's process, because macOS keeps that from us.
    private static func started(_ pid: Int32) -> UInt64 {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return 0 }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    private static func token(of pid: Int32) -> audit_token_t? {
        var port = mach_port_name_t()
        guard task_name_for_pid(mach_task_self_, pid, &port) == KERN_SUCCESS else { return nil }
        defer { mach_port_deallocate(mach_task_self_, port) }
        var token = audit_token_t()
        var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size)
        let read = withUnsafeMutablePointer(to: &token) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(port, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count) }
        }
        return read == KERN_SUCCESS ? token : nil
    }

    private static func same(_ a: audit_token_t, _ b: audit_token_t) -> Bool {
        withUnsafeBytes(of: a) { a in withUnsafeBytes(of: b) { a.elementsEqual($0) } }
    }

    private static func path(of pid: Int32) -> String? {
        var bytes = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &bytes, UInt32(bytes.count)) > 0 ? String(cString: bytes) : nil
    }

    private static func folder(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static func launch(of pid: Int32) -> ScriptHost.Launch? {
        var name = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0 else { return nil }
        return ScriptHost.Launch(bytes: Array(bytes.prefix(size)))
    }

    private static func realFile(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        var info = stat()
        guard stat(real, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return String(cString: real)
    }
}
