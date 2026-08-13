import Darwin
import Foundation

struct NetworkBinding: Equatable, Sendable {
    let interface: String
    let address: String
    let isLocalOnly: Bool

    var displayName: String {
        isLocalOnly ? "仅本机" : "\(interface) · \(address)"
    }
}

enum NetworkAddress {
    static func preferredBinding() -> NetworkBinding {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else {
            return .init(interface: "lo0", address: "127.0.0.1", isLocalOnly: true)
        }
        defer { freeifaddrs(head) }

        var candidates: [(score: Int, binding: NetworkBinding)] = []
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            defer { pointer = current.pointee.ifa_next }
            guard let addressPointer = current.pointee.ifa_addr,
                  addressPointer.pointee.sa_family == UInt8(AF_INET),
                  (current.pointee.ifa_flags & UInt32(IFF_UP)) != 0,
                  (current.pointee.ifa_flags & UInt32(IFF_LOOPBACK)) == 0
            else { continue }

            let name = String(cString: current.pointee.ifa_name)
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                addressPointer,
                socklen_t(addressPointer.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }
            let address = String(cString: hostname)
            guard isPrivateIPv4(address) else { continue }
            let score: Int
            if address.hasPrefix("172.20.10.") { score = 100 }
            else if name == "en0" || name == "en1" { score = 70 }
            else if name.hasPrefix("bridge") { score = 40 }
            else { score = 20 }
            candidates.append((score, .init(interface: name, address: address, isLocalOnly: false)))
        }
        return candidates.max(by: { $0.score < $1.score })?.binding
            ?? .init(interface: "lo0", address: "127.0.0.1", isLocalOnly: true)
    }

    /// Prefer Bonjour's stable `.local` hostname when it resolves to the selected
    /// hotspot interface. The caller falls back to the numeric address otherwise.
    static func advertisedHost(for binding: NetworkBinding) -> String {
        guard !binding.isLocalOnly else { return binding.address }
        let rawName = ProcessInfo.processInfo.hostName
        let candidate = rawName.hasSuffix(".local") ? rawName : "\(rawName).local"
        let resolved = Host(name: candidate).addresses
        return resolved.contains(binding.address) ? candidate : binding.address
    }

    private static func isPrivateIPv4(_ address: String) -> Bool {
        let parts = address.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        if parts[0] == 10 { return true }
        if parts[0] == 192 && parts[1] == 168 { return true }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        return false
    }
}
