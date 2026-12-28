import AndroidRelayCore
import CoreWLAN
import Darwin
import Foundation

enum LocalADBRoute {
    static func isPrivateAddress(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { UInt8($0) }
        var candidate = in_addr()
        return parts.count == 4 && inet_pton(AF_INET, host, &candidate) == 1
            && (parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1]))
                || (parts[0] == 192 && parts[1] == 168))
    }
    static func isUnicastAddress(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { UInt8($0) }
        var candidate = in_addr()
        return parts.count == 4 && inet_pton(AF_INET, host, &candidate) == 1
            && parts[0] > 0 && parts[0] < 224 && parts[0] != 127
    }
    static func permits(_ endpoint: NetworkEndpoint) -> Bool {
        endpoint.port == 5555 ? isPrivateAddress(endpoint.host) : isUnicastAddress(endpoint.host)
    }
    static func isOnAttachedLAN(_ endpoint: NetworkEndpoint) -> Bool {
        isOnAttachedLAN(endpoint, interfaceNames: nil)
    }

    static func isOnAttachedWiFi(_ endpoint: NetworkEndpoint) -> Bool {
        let client = CWWiFiClient.shared()
        let names = Set(
            (client.interfaceNames() ?? []).filter {
                client.interface(withName: $0)?.powerOn() == true
            })
        return !names.isEmpty && isOnAttachedLAN(endpoint, interfaceNames: names)
    }

    private static func isOnAttachedLAN(_ endpoint: NetworkEndpoint, interfaceNames: Set<String>?) -> Bool {
        guard permits(endpoint) else { return false }
        var candidate = in_addr()
        guard inet_pton(AF_INET, endpoint.host, &candidate) == 1 else { return false }
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0 else { return false }
        defer { freeifaddrs(interfaces) }
        var current = interfaces
        while let item = current {
            defer { current = item.pointee.ifa_next }
            let info = item.pointee
            if let interfaceNames, !interfaceNames.contains(String(cString: info.ifa_name)) { continue }
            guard info.ifa_flags & UInt32(IFF_UP) != 0,
                info.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0,
                let address = info.ifa_addr, address.pointee.sa_family == AF_INET,
                let mask = info.ifa_netmask
            else { continue }
            let local = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr
            let subnet = UnsafeRawPointer(mask).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr
            if subnet != 0, candidate.s_addr != local,
                candidate.s_addr & subnet == local & subnet
            {
                return true
            }
        }
        return false
    }
}
