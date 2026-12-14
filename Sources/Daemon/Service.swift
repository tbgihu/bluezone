import Foundation
@preconcurrency import XPC

/// The controller's Mach service (`Wire`). A client is answered only if it meets the code requirement the installer
/// wrote (the installed app's cdhash), checked by libxpc for every message; a request that changes anything also
/// needs the client to run as a member of the admin group.
@MainActor
final class Service {
    private let listener: xpc_connection_t
    private unowned let daemon: Daemon

    init(daemon: Daemon) {
        self.daemon = daemon
        listener = xpc_connection_create_mach_service(Wire.service, .main, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER))
        xpc_connection_set_event_handler(listener) { [weak self] peer in
            MainActor.assumeIsolated { self?.accept(peer) }
        }
        xpc_connection_resume(listener)
    }

    private func accept(_ peer: xpc_object_t) {
        guard xpc_get_type(peer) == XPC_TYPE_CONNECTION else {
            if xpc_get_type(peer) == XPC_TYPE_ERROR { log.error("the service's listener failed") }
            return
        }
        // Read for each connection, so a new install's requirement needs no restart. No requirement: no client.
        guard let requirement = try? String(contentsOf: Paths.requirement, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !requirement.isEmpty,
            xpc_connection_set_peer_code_signing_requirement(peer, requirement) == 0 else {
            log.error("refused a client: no valid code requirement in \(Paths.requirement.path, privacy: .public)")
            xpc_connection_cancel(peer)
            return
        }
        // A peer's messages arrive on a queue of its own unless told otherwise; the controller is all on main.
        xpc_connection_set_target_queue(peer, .main)
        xpc_connection_set_event_handler(peer) { [weak self] message in
            MainActor.assumeIsolated { self?.receive(message, from: peer) }
        }
        xpc_connection_resume(peer)
    }

    private func receive(_ message: xpc_object_t, from peer: xpc_connection_t) {
        guard xpc_get_type(message) == XPC_TYPE_DICTIONARY else {
            daemon.unsubscribe(peer)                                     // the connection closed or was refused
            return
        }
        guard let reply = xpc_dictionary_create_reply(message) else { return }
        let answer: Reply
        var length = 0
        if xpc_dictionary_get_int64(message, Wire.versionKey) != Wire.version {
            answer = Reply(error: "The app and its controller are different versions. Run make install again.")
        } else if let bytes = xpc_dictionary_get_data(message, Wire.bodyKey, &length),
                  let request = Wire.decode(Request.self, from: Data(bytes: bytes, count: length)) {
            if request.mutates && !Self.isAdmin(xpc_connection_get_euid(peer)) {
                answer = Reply(error: "Only an administrator can change this.")
            } else {
                if request == .subscribe { daemon.subscribe(peer) }
                answer = daemon.handle(request)
            }
        } else {
            answer = Reply(error: "The controller couldn’t read the request.")
        }
        Self.fill(reply, with: answer)
        xpc_connection_send_message(peer, reply)
    }

    /// A message carrying `reply`, for a status event.
    static func message(_ reply: Reply) -> xpc_object_t {
        let message = xpc_dictionary_create(nil, nil, 0)
        fill(message, with: reply)
        return message
    }

    private static func fill(_ message: xpc_object_t, with reply: Reply) {
        xpc_dictionary_set_int64(message, Wire.versionKey, Wire.version)
        let body = Wire.encode(reply)
        body.withUnsafeBytes { xpc_dictionary_set_data(message, Wire.bodyKey, $0.baseAddress!, body.count) }
    }

    /// Whether `uid` is in the admin group, directly or through its groups.
    static func isAdmin(_ uid: uid_t) -> Bool {
        guard let user = getpwuid(uid), let admin = getgrnam("admin") else { return false }
        var count: Int32 = 256
        var groups = [Int32](repeating: 0, count: Int(count))
        guard getgrouplist(user.pointee.pw_name, Int32(bitPattern: user.pointee.pw_gid), &groups, &count) != -1 else {
            return false
        }
        return groups.prefix(Int(count)).contains(Int32(bitPattern: admin.pointee.gr_gid))
    }
}
