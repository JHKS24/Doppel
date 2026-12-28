import Darwin
import Foundation

public struct PhoneHotspotRoutePolicy: Sendable {
    public struct LinkSnapshot: Sendable {
        public let matching: Set<String>
        public let networks: [String: Set<String>]
        public init(matching: Set<String>, networks: [String: Set<String>]) {
            self.matching = matching
            self.networks = networks
        }
    }
    private var addresses: [String] = []
    private var matchedNetworks: [String: Set<String>] = [:]
    public private(set) var onPhoneHotspot = false
    public init() {}

    public mutating func observe(
        _ reported: [String]?, gateways: (Set<String>) -> [[UInt8]] = { _ in [] },
        inspect: ([String]) -> LinkSnapshot?
    ) {
        guard let reported, reported.count <= 16, reported.allSatisfy(Self.validAddress) else { return }
        let next = Array(Set(reported)).sorted()
        guard next != addresses else { return }
        addresses = next
        networkChanged(gateways: gateways, inspect: inspect)
    }
    public mutating func networkChanged(
        gateways: (Set<String>) -> [[UInt8]] = { _ in [] }, inspect: ([String]) -> LinkSnapshot?
    ) {
        if addresses.isEmpty {
            onPhoneHotspot = false
            matchedNetworks = [:]
            return
        }
        guard let link = inspect(addresses) else { return }
        if !link.matching.isEmpty {
            let targets = addresses.map(Self.addressBytes)
            let routers = gateways(link.matching).filter { router in targets.contains { $0.count == router.count } }
            onPhoneHotspot = routers.isEmpty || routers.contains(where: targets.contains)
            matchedNetworks =
                onPhoneHotspot
                ? Dictionary(uniqueKeysWithValues: link.matching.map { ($0, link.networks[$0] ?? []) }) : [:]
        } else if matchedNetworks.isEmpty || movedToAnotherNetwork(link)
            || matchedNetworks.contains(where: { name, previous in
                guard let current = link.networks[name], !current.isEmpty, !previous.isEmpty else { return false }
                return previous.isDisjoint(with: current)
                    || [false, true].contains { ipv6 in
                        let before = previous.filter { $0.contains(":") == ipv6 }
                        let after = current.filter { $0.contains(":") == ipv6 }
                        return !before.isEmpty && !after.isEmpty && before.isDisjoint(with: after)
                    }
            })
        {
            matchedNetworks = [:]
            onPhoneHotspot = false
        }
    }
    private func movedToAnotherNetwork(_ link: LinkSnapshot) -> Bool {
        matchedNetworks.keys.allSatisfy { link.networks[$0]?.isEmpty != false }
            && link.networks.contains { matchedNetworks[$0.key] == nil && !$0.value.isEmpty }
    }
    public func allowedKinds(automatic: Bool, mobileData: Bool) -> Set<PathManager.Kind> {
        if automatic { return Set(PathManager.Kind.allCases) }
        if mobileData { return [.relayDirect, .relayWSS] }
        return [.usb, .lan, .wirelessADB]
    }
    private static func validAddress(_ value: String) -> Bool {
        guard value.utf8.count <= 80, !value.contains("%") else { return false }
        var v4 = in_addr()
        var v6 = in6_addr()
        if inet_pton(AF_INET, value, &v4) == 1 {
            let bytes = withUnsafeBytes(of: &v4) { Array($0) }
            return (1..<224).contains(bytes[0]) && bytes[0] != 127
        }
        guard inet_pton(AF_INET6, value, &v6) == 1 else { return false }
        let bytes = withUnsafeBytes(of: &v6) { Array($0) }
        return bytes[0] & 0xe0 == 0x20 || bytes[0] & 0xfe == 0xfc
    }
    private static func addressBytes(_ address: String) -> [UInt8] {
        var v4 = in_addr()
        var v6 = in6_addr()
        if inet_pton(AF_INET, address, &v4) == 1 { return withUnsafeBytes(of: &v4) { Array($0) } }
        _ = inet_pton(AF_INET6, address, &v6)
        return withUnsafeBytes(of: &v6) { Array($0) }
    }
    public static func inspect(_ addresses: [String]) -> LinkSnapshot? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var cursor = list
        var networks: [String: Set<String>] = [:]
        var matching = Set<String>()
        let targets = addresses.filter(validAddress).map(addressBytes)
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = entry.pointee.ifa_flags
            let name = String(cString: entry.pointee.ifa_name)
            guard flags & UInt32(IFF_UP) != 0, flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0,
                !["utun", "tun", "ppp", "ipsec", "awdl", "llw"].contains(where: name.hasPrefix),
                let address = entry.pointee.ifa_addr, let mask = entry.pointee.ifa_netmask
            else { continue }
            let local: [UInt8]
            let bits: [UInt8]
            let separator: String
            if address.pointee.sa_family == AF_INET {
                var value = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                var netmask = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                local = withUnsafeBytes(of: &value) { Array($0) }
                bits = withUnsafeBytes(of: &netmask) { Array($0) }
                guard (1..<224).contains(local[0]), local[0] != 127, !(local[0] == 169 && local[1] == 254) else {
                    continue
                }
                separator = "."
            } else if address.pointee.sa_family == AF_INET6 {
                var value = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                var netmask = mask.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                local = withUnsafeBytes(of: &value) { Array($0) }
                bits = withUnsafeBytes(of: &netmask) { Array($0) }
                guard local[0] & 0xe0 == 0x20 || local[0] & 0xfe == 0xfc else { continue }
                separator = ":"
            } else {
                continue
            }
            guard bits.contains(where: { $0 != 0 }) else { continue }
            let subnet = zip(local, bits).map { $0 & $1 }
            let fingerprint =
                subnet.map { String($0) }.joined(separator: separator) + "/"
                + bits.map { String($0) }.joined(separator: separator)
            networks[name, default: []].insert(fingerprint)
            if targets.contains(where: { target in
                target.count == local.count && zip(target, bits).map { $0 & $1 } == subnet
            }) {
                matching.insert(name)
            }
        }
        return LinkSnapshot(matching: matching, networks: networks)
    }
}
