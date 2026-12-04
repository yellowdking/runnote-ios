import Darwin
import Foundation
import Network

/// iOS/macOS sandbox-compatible LAN subnet discovery, `IP_BOUND_IF` non-blocking TCP/ICMP/NetBIOS
/// probing, `NWBrowser` Bonjour/mDNS discovery, VPN Fake-IP filtering, and topology graph builder.
public enum LanScanner {
    public struct LanSubnetInfo: Codable, Sendable, Equatable {
        public let localIp: String
        public let gatewayIp: String
        public let cidr: String
        public let prefixIp: String
        public let prefixLen: Int
        public let ifaceName: String

        public init(localIp: String, gatewayIp: String, cidr: String, prefixIp: String, prefixLen: Int, ifaceName: String) {
            self.localIp = localIp
            self.gatewayIp = gatewayIp
            self.cidr = cidr
            self.prefixIp = prefixIp
            self.prefixLen = prefixLen
            self.ifaceName = ifaceName
        }
    }

    public struct LanDevice: Codable, Sendable, Equatable, Identifiable {
        public var id: String { ip }
        public let ip: String
        public let name: String
        public let deviceType: String
        public let role: String
        public let openPorts: [Int]
        public let latencyMs: Int
        public let isGateway: Bool
        public let isSelf: Bool
        public let hostname: String
        public let mac: String
        public let vendor: String
        public let services: [String]

        public init(
            ip: String,
            name: String,
            deviceType: String,
            role: String,
            openPorts: [Int],
            latencyMs: Int,
            isGateway: Bool,
            isSelf: Bool,
            hostname: String = "",
            mac: String = "",
            vendor: String = "",
            services: [String] = []
        ) {
            self.ip = ip
            self.name = name
            self.deviceType = deviceType
            self.role = role
            self.openPorts = openPorts
            self.latencyMs = latencyMs
            self.isGateway = isGateway
            self.isSelf = isSelf
            self.hostname = hostname
            self.mac = mac
            self.vendor = vendor
            self.services = services
        }
    }

    public struct LanScanOutcome: Codable, Sendable, Equatable {
        public let ok: Bool
        public let subnet: LanSubnetInfo?
        public let devices: [LanDevice]
        public let topologyContent: [String: JSONValue]
        public let warning: String
        public let error: String

        public init(
            ok: Bool,
            subnet: LanSubnetInfo? = nil,
            devices: [LanDevice] = [],
            topologyContent: [String: JSONValue] = [:],
            warning: String = "",
            error: String = ""
        ) {
            self.ok = ok
            self.subnet = subnet
            self.devices = devices
            self.topologyContent = topologyContent
            self.warning = warning
            self.error = error
        }
    }

    public struct ProbeResult: Codable, Sendable, Equatable {
        public let ip: String
        public let online: Bool
        public let latencyMs: Int
        public let openPorts: [Int]
        public let method: String

        public init(ip: String, online: Bool, latencyMs: Int, openPorts: [Int] = [], method: String = "") {
            self.ip = ip
            self.online = online
            self.latencyMs = latencyMs
            self.openPorts = openPorts
            self.method = method
        }
    }

    public static let sweepProbePorts: [Int] = [80, 443, 22, 445, 62078, 5000, 8080, 9100]
    public static let detailProbePorts: [Int] = [
        22, 53, 80, 139, 443, 445, 515, 548, 554, 631,
        1883, 3306, 3389, 5000, 5001, 6379, 8006, 8080, 8123, 8443, 9000, 9100, 62078
    ]

    private static let bonjourServiceTypes: [String] = [
        "_airplay._tcp",
        "_companion-link._tcp",
        "_ipp._tcp",
        "_smb._tcp",
        "_ssh._tcp",
        "_http._tcp",
        "_hap._tcp",
        "_googlecast._tcp"
    ]

    private static let roleLabels: [String: String] = [
        "router": "核心网关",
        "switch": "交换机",
        "firewall": "防火墙",
        "ap": "无线接入点",
        "server": "服务器",
        "nas": "存储节点",
        "db": "数据库",
        "pc": "工作站",
        "laptop": "笔记本",
        "phone": "移动终端",
        "printer": "网络打印",
        "iot": "智能设备",
        "cloud": "云端服务"
    ]

    private static let deviceColors: [String: String] = [
        "router": "#4B8B78",
        "switch": "#3E7B9E",
        "firewall": "#C46851",
        "ap": "#5C8F7E",
        "server": "#4D6F9A",
        "nas": "#5C6BC0",
        "db": "#7E659E",
        "pc": "#5B7A72",
        "laptop": "#5B7A72",
        "phone": "#6E8E7F",
        "printer": "#8C7A5B",
        "iot": "#7A8F6B",
        "cloud": "#5A7D9A"
    ]

    // MARK: - Interface & Virtual IP Filtering (`utun*` / `198.18.0.0/15` / `100.64.0.0/10`)

    public static func isIgnoredVirtualInterface(_ name: String) -> Bool {
        let low = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if low.isEmpty { return true }
        let blockedPrefixes = [
            "lo", "utun", "ipsec", "ppp", "tun", "tap", "wg",
            "pdp_ip", "awdl", "llw", "gif", "stf", "anpi", "ap", "bridge", "vmnet", "vboxnet"
        ]
        return blockedPrefixes.contains { low.hasPrefix($0) }
    }

    public static func ipv4ToUInt32(_ ip: String) -> UInt32? {
        var addr = in_addr()
        guard ip.trimmingCharacters(in: .whitespacesAndNewlines).withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else {
            return nil
        }
        return UInt32(bigEndian: addr.s_addr)
    }

    public static func uint32ToIPv4(_ val: UInt32) -> String {
        "\((val >> 24) & 0xFF).\((val >> 16) & 0xFF).\((val >> 8) & 0xFF).\(val & 0xFF)"
    }

    public static func isPrivateRFC1918IPv4(_ ipVal: UInt32) -> Bool {
        // 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16
        if (ipVal >> 24) == 10 { return true }
        if (ipVal & 0xFFF0_0000) == 0xAC10_0000 { return true }
        if (ipVal & 0xFFFF_0000) == 0xC0A8_0000 { return true }
        return false
    }

    public static func isIgnoredVirtualIPv4(_ ipVal: UInt32) -> Bool {
        if ipVal == 0 || ipVal == 0xFFFF_FFFF { return true }
        // 127.0.0.0/8 loopback
        if (ipVal >> 24) == 127 { return true }
        // 169.254.0.0/16 link-local
        if (ipVal & 0xFFFF_0000) == 0xA9FE_0000 { return true }
        // 198.18.0.0/15 Clash / Shadowrocket / Surge Fake-IP benchmark range
        if (ipVal & 0xFFFE_0000) == 0xC612_0000 { return true }
        // 100.64.0.0/10 Tailscale / CGNAT virtual range
        if (ipVal & 0xFFC0_0000) == 0x6440_0000 { return true }
        // 224.0.0.0/4 multicast & reserved
        if (ipVal >> 28) >= 14 { return true }
        return false
    }

    public static func isLikelyProxyHijack(aliveCount: Int, identicalZeroLatencyCount: Int, subnetHostCount: Int) -> Bool {
        guard subnetHostCount >= 64 else { return false }
        if identicalZeroLatencyCount >= 40 { return true }
        if aliveCount >= 220 && Double(aliveCount) / Double(subnetHostCount) > 0.88 && identicalZeroLatencyCount >= 24 {
            return true
        }
        return false
    }

    // MARK: - Physical Wi-Fi / Ethernet Subnet Detection (`getifaddrs`)

    public static func detectLocalSubnet() -> LanSubnetInfo? {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return nil
        }
        defer { freeifaddrs(firstAddr) }

        var bestScore = Int.min
        var bestInfo: LanSubnetInfo?

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let cur = ptr?.pointee {
            defer { ptr = cur.ifa_next }
            let flags = Int32(cur.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  (flags & IFF_POINTOPOINT) == 0,
                  let addr = cur.ifa_addr,
                  addr.pointee.sa_family == sa_family_t(AF_INET),
                  let maskAddr = cur.ifa_netmask else {
                continue
            }

            let ifName = String(cString: cur.ifa_name)
            if isIgnoredVirtualInterface(ifName) { continue }

            let sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            let maskSin = maskAddr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            let ipVal = UInt32(bigEndian: sin.sin_addr.s_addr)
            let rawMask = UInt32(bigEndian: maskSin.sin_addr.s_addr)

            if isIgnoredVirtualIPv4(ipVal) || !isPrivateRFC1918IPv4(ipVal) { continue }

            let rawPrefixLen = rawMask == 0 ? 24 : max(8, min(30, 32 - rawMask.trailingZeroBitCount))
            // Clamp huge /8 or /16 enterprise Wi-Fi subnets to /24 around `localIp` for responsive mobile sweeps
            let effPrefixLen = max(24, min(28, rawPrefixLen))
            let effMask: UInt32 = effPrefixLen == 0 ? 0 : (0xFFFF_FFFF << (32 - effPrefixLen))
            let netVal = ipVal & effMask
            let prefixIp = uint32ToIPv4(netVal)
            let localIp = uint32ToIPv4(ipVal)
            let gatewayIp = uint32ToIPv4(netVal | 1)
            let cidr = "\(prefixIp)/\(effPrefixLen)"

            var score = 0
            if ifName == "en0" { score += 200 }
            else if ifName == "en1" { score += 180 }
            else if ifName.hasPrefix("en") { score += 140 }
            else { score += 40 }

            if (flags & IFF_RUNNING) != 0 { score += 50 }
            if (ipVal & 0xFFFF_0000) == 0xC0A8_0000 || (ipVal >> 24) == 10 { score += 30 }
            if (16...24).contains(rawPrefixLen) { score += 25 }

            if score > bestScore {
                bestScore = score
                bestInfo = LanSubnetInfo(
                    localIp: localIp,
                    gatewayIp: gatewayIp,
                    cidr: cidr,
                    prefixIp: prefixIp,
                    prefixLen: effPrefixLen,
                    ifaceName: ifName
                )
            }
        }
        return bestInfo
    }

    public static func parseManualSubnet(_ input: String) -> LanSubnetInfo? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let detected = detectLocalSubnet()

        let ipPart: String
        let prefixLen: Int
        if let slash = trimmed.firstIndex(of: "/") {
            ipPart = String(trimmed[..<slash]).trimmingCharacters(in: .whitespaces)
            guard let p = Int(trimmed[trimmed.index(after: slash)...].trimmingCharacters(in: .whitespaces)),
                  (20...30).contains(p) else {
                return nil
            }
            prefixLen = max(22, p)
        } else {
            ipPart = trimmed
            prefixLen = 24
        }

        guard let ipVal = ipv4ToUInt32(ipPart), !isIgnoredVirtualIPv4(ipVal), isPrivateRFC1918IPv4(ipVal) else {
            return nil
        }
        let mask: UInt32 = 0xFFFF_FFFF << (32 - prefixLen)
        let netVal = ipVal & mask
        let prefixIp = uint32ToIPv4(netVal)
        let gwVal = netVal | 1
        let localIp: String
        if let det = detected, let detVal = ipv4ToUInt32(det.localIp), (detVal & mask) == netVal {
            localIp = det.localIp
        } else {
            localIp = detected?.localIp ?? ""
        }
        return LanSubnetInfo(
            localIp: localIp,
            gatewayIp: uint32ToIPv4(gwVal),
            cidr: "\(prefixIp)/\(prefixLen)",
            prefixIp: prefixIp,
            prefixLen: prefixLen,
            ifaceName: detected?.ifaceName ?? "en0"
        )
    }

    // MARK: - Low-Level `IP_BOUND_IF` BSD Socket Probes (TCP SYN/RST, ICMP DGRAM, NetBIOS UDP 137)

    private enum TcpProbeStatus {
        case open(latencyMs: Int)
        case closedResetAlive(latencyMs: Int)
        case unreachable
    }

    private static func bindSocketToInterface(_ fd: Int32, ifIndex: UInt32) {
        guard ifIndex > 0 else { return }
        var idx = ifIndex
        _ = Darwin.setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &idx, socklen_t(MemoryLayout<UInt32>.size))
    }

    private static func probeTcpPortSync(ip: String, port: Int, ifIndex: UInt32, timeoutMs: Int) -> TcpProbeStatus {
        guard let ipVal = ipv4ToUInt32(ip), (1...65535).contains(port) else { return .unreachable }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return .unreachable }
        defer { _ = Darwin.close(fd) }

        var one: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        bindSocketToInterface(fd, ifIndex: ifIndex)

        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr = in_addr(s_addr: ipVal.bigEndian)

        let startNs = DispatchTime.now().uptimeNanoseconds
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc == 0 {
            let ms = max(1, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
            return .open(latencyMs: ms)
        }
        let initialErr = errno
        if initialErr == ECONNREFUSED {
            let ms = max(1, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
            return .closedResetAlive(latencyMs: ms)
        }
        guard initialErr == EINPROGRESS else {
            return .unreachable
        }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT | POLLERR | POLLHUP), revents: 0)
        let pollRc = Darwin.poll(&pfd, 1, Int32(max(40, timeoutMs)))
        guard pollRc > 0 else { return .unreachable }

        var soError: Int32 = 0
        var optLen = socklen_t(MemoryLayout<Int32>.size)
        guard Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &optLen) == 0 else {
            return .unreachable
        }
        let elapsedMs = max(1, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
        if soError == 0 {
            return .open(latencyMs: elapsedMs)
        }
        if soError == ECONNREFUSED {
            return .closedResetAlive(latencyMs: elapsedMs)
        }
        return .unreachable
    }

    private static func icmpChecksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < bytes.count {
            sum &+= (UInt32(bytes[i]) << 8) | UInt32(bytes[i + 1])
            i += 2
        }
        if i < bytes.count {
            sum &+= UInt32(bytes[i]) << 8
        }
        while (sum >> 16) != 0 {
            sum = (sum & 0xFFFF) &+ (sum >> 16)
        }
        return ~UInt16(sum & 0xFFFF)
    }

    private static func probeIcmpEchoSync(ip: String, ifIndex: UInt32, timeoutMs: Int) -> Int? {
        guard let ipVal = ipv4ToUInt32(ip) else { return nil }
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard fd >= 0 else { return nil }
        defer { _ = Darwin.close(fd) }

        bindSocketToInterface(fd, ifIndex: ifIndex)
        let ident = UInt16(truncatingIfNeeded: ipVal ^ 0x524E)
        var pkt: [UInt8] = [
            8, 0, 0, 0,
            UInt8(ident >> 8), UInt8(ident & 0xFF),
            0, 1,
            0x52, 0x75, 0x6E, 0x4E, 0x6F, 0x74, 0x65, 0x21
        ]
        let csum = icmpChecksum(pkt)
        pkt[2] = UInt8(csum >> 8)
        pkt[3] = UInt8(csum & 0xFF)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr = in_addr(s_addr: ipVal.bigEndian)

        let startNs = DispatchTime.now().uptimeNanoseconds
        let sent = pkt.withUnsafeBytes { buf -> Int in
            guard let base = buf.baseAddress else { return -1 }
            return withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    Darwin.sendto(fd, base, buf.count, 0, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent == pkt.count else { return nil }

        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard Darwin.poll(&pfd, 1, Int32(max(40, timeoutMs))) > 0 else { return nil }

        var recvBuf = [UInt8](repeating: 0, count: 128)
        var fromAddr = sockaddr_in()
        var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let n = recvBuf.withUnsafeMutableBytes { buf -> Int in
            guard let base = buf.baseAddress else { return -1 }
            return withUnsafeMutablePointer(to: &fromAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    Darwin.recvfrom(fd, base, buf.count, 0, saPtr, &fromLen)
                }
            }
        }
        guard n >= 8 else { return nil }
        let fromIp = UInt32(bigEndian: fromAddr.sin_addr.s_addr)
        guard fromIp == ipVal else { return nil }
        // DGRAM ICMP on Darwin may include IPv4 header (0x45...) or start directly at ICMP Echo Reply (type 0)
        let icmpOffset = ((recvBuf[0] >> 4) == 4) ? Int((recvBuf[0] & 0x0F) * 4) : 0
        guard icmpOffset + 8 <= n, recvBuf[icmpOffset] == 0 else { return nil }
        return max(1, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
    }

    private static func queryNetBiosNameSync(ip: String, ifIndex: UInt32, timeoutMs: Int = 180) -> String {
        guard let ipVal = ipv4ToUInt32(ip) else { return "" }
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return "" }
        defer { _ = Darwin.close(fd) }
        bindSocketToInterface(fd, ifIndex: ifIndex)

        // Standard RFC 1002 NBSTAT wildcard query (`*` padded with 15 spaces)
        var req: [UInt8] = [
            0x52, 0x4E, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x20, 0x43, 0x4B
        ]
        req.append(contentsOf: [UInt8](repeating: 0x41, count: 30))
        req.append(contentsOf: [0x00, 0x00, 0x21, 0x00, 0x01])

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(137).bigEndian
        addr.sin_addr = in_addr(s_addr: ipVal.bigEndian)

        let sent = req.withUnsafeBytes { buf -> Int in
            guard let base = buf.baseAddress else { return -1 }
            return withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    Darwin.sendto(fd, base, buf.count, 0, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent == req.count else { return "" }

        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard Darwin.poll(&pfd, 1, Int32(timeoutMs)) > 0 else { return "" }

        var resp = [UInt8](repeating: 0, count: 512)
        let n = resp.withUnsafeMutableBytes { buf -> Int in
            guard let base = buf.baseAddress else { return -1 }
            return Darwin.recv(fd, base, buf.count, 0)
        }
        guard n > 57 else { return "" }
        let nameCount = Int(resp[56])
        guard nameCount > 0 else { return "" }
        var offset = 57
        for _ in 0..<nameCount {
            guard offset + 18 <= n else { break }
            let suffix = resp[offset + 15]
            let flags = (UInt16(resp[offset + 16]) << 8) | UInt16(resp[offset + 17])
            let isGroup = (flags & 0x8000) != 0
            if !isGroup && (suffix == 0x00 || suffix == 0x20) {
                let rawSlice = Array(resp[offset..<(offset + 15)]).filter { $0 >= 0x20 && $0 < 0x7F }
                let candidate = String(decoding: rawSlice, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty { return candidate }
            }
            offset += 18
        }
        return ""
    }

    private static func reverseDnsSync(ip: String) -> String {
        guard let ipVal = ipv4ToUInt32(ip) else { return "" }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr = in_addr(s_addr: ipVal.bigEndian)

        var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.getnameinfo(saPtr, socklen_t(MemoryLayout<sockaddr_in>.size), &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NAMEREQD)
            }
        }
        guard rc == 0 else { return "" }
        let full = String(cString: hostBuf).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !full.isEmpty && full != ip else { return "" }
        return full.split(separator: ".").first.map(String.init) ?? full
    }

    private static func probeHttpBannerSync(ip: String, port: Int, ifIndex: UInt32) -> (title: String, vendor: String) {
        guard let ipVal = ipv4ToUInt32(ip) else { return ("", "") }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return ("", "") }
        defer { _ = Darwin.close(fd) }
        var one: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        bindSocketToInterface(fd, ifIndex: ifIndex)

        var tv = timeval(tv_sec: 0, tv_usec: 350_000)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr = in_addr(s_addr: ipVal.bigEndian)

        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 {
            guard errno == EINPROGRESS else { return ("", "") }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard Darwin.poll(&pfd, 1, 260) > 0 else { return ("", "") }
            var soErr: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            guard Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len) == 0 && soErr == 0 else { return ("", "") }
        }
        _ = Darwin.fcntl(fd, F_SETFL, flags)

        let req = "GET / HTTP/1.0\r\nHost: \(ip)\r\nUser-Agent: RunNote/1.4\r\nConnection: close\r\n\r\n"
        _ = req.withCString { Darwin.send(fd, $0, strlen($0), 0) }
        var buf = [UInt8](repeating: 0, count: 2048)
        let n = Darwin.recv(fd, &buf, buf.count, 0)
        guard n > 0 else { return ("", "") }
        let raw = String(decoding: buf[0..<n], as: UTF8.self)
        return parseHttpBanner(raw)
    }

    internal static func parseHttpBanner(_ raw: String) -> (title: String, vendor: String) {
        let low = raw.lowercased()

        var vendor = ""
        if low.contains("synology") || low.contains("diskstation") { vendor = "Synology" }
        else if low.contains("qnap") { vendor = "QNAP" }
        else if low.contains("openwrt") || low.contains("luci") { vendor = "OpenWrt" }
        else if low.contains("tp-link") { vendor = "TP-Link" }
        else if low.contains("asus") { vendor = "ASUS" }
        else if low.contains("xiaomi") || low.contains("miwifi") { vendor = "Xiaomi" }
        else if low.contains("huawei") { vendor = "Huawei" }
        else if low.contains("proxmox") { vendor = "Proxmox" }
        else if low.contains("home assistant") { vendor = "Home Assistant" }

        var title = ""
        if let tStart = raw.range(of: "<title[^>]*>", options: [.regularExpression, .caseInsensitive]),
           let tEnd = raw.range(of: "</title>", options: .caseInsensitive, range: tStart.upperBound..<raw.endIndex) {
            let rawTitle = String(raw[tStart.upperBound..<tEnd.lowerBound])
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let lowTitle = rawTitle.lowercased()
            if !rawTitle.isEmpty && rawTitle.count <= 32 && !lowTitle.contains("redirect") && !rawTitle.contains("301") && !rawTitle.contains("403") {
                title = rawTitle
            }
        }
        return (title, vendor)
    }

    // MARK: - Bonjour / mDNS Discovery (`NWBrowser`)

    private final class BonjourCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        private var seenEndpoints: Set<String> = []
        private var activeConns: [NWConnection] = []
        private var byIp: [String: (name: String, services: Set<String>)] = [:]

        func claimEndpointIfActive(_ key: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !stopped else { return false }
            return seenEndpoints.insert(key).inserted
        }

        func trackAndStart(_ conn: NWConnection, on queue: DispatchQueue) {
            lock.lock()
            if stopped {
                lock.unlock()
                conn.cancel()
                return
            }
            activeConns.append(conn)
            lock.unlock()
            conn.start(queue: queue)
        }

        func untrack(_ conn: NWConnection) {
            lock.lock()
            activeConns.removeAll { $0 === conn }
            lock.unlock()
        }

        func stopAndCancelAll() {
            lock.lock()
            stopped = true
            let conns = activeConns
            activeConns.removeAll()
            lock.unlock()
            for c in conns {
                c.cancel()
            }
        }

        func record(ip: String, name: String, service: String) {
            lock.lock()
            var entry = byIp[ip] ?? (name: "", services: [])
            if entry.name.isEmpty && !name.isEmpty { entry.name = name }
            if !service.isEmpty { entry.services.insert(service) }
            byIp[ip] = entry
            lock.unlock()
        }

        func snapshot() -> [String: (name: String, services: [String])] {
            lock.lock()
            defer { lock.unlock() }
            return byIp.mapValues { (name: $0.name, services: $0.services.sorted()) }
        }
    }

    private static func discoverBonjourPeers(durationSec: TimeInterval = 0.85) async -> [String: (name: String, services: [String])] {
        let collector = BonjourCollector()
        let queue = DispatchQueue(label: "com.yellowdking.runnote.bonjour", attributes: .concurrent)
        var browsers: [NWBrowser] = []

        for svcType in bonjourServiceTypes {
            let params = NWParameters()
            params.includePeerToPeer = false
            let browser = NWBrowser(for: .bonjour(type: svcType, domain: "local."), using: params)
            browser.browseResultsChangedHandler = { results, _ in
                for res in results {
                    guard case let .service(name, type, domain, _) = res.endpoint else { continue }
                    let dedupKey = "\(name)|\(type)|\(domain)"
                    guard collector.claimEndpointIfActive(dedupKey) else { continue }
                    let conn = NWConnection(to: res.endpoint, using: .tcp)
                    conn.stateUpdateHandler = { st in
                        switch st {
                        case .ready:
                            if let remote = conn.currentPath?.remoteEndpoint,
                               case let .hostPort(host, _) = remote {
                                let rawHost = "\(host)".split(separator: "%").first.map(String.init) ?? "\(host)"
                                if ipv4ToUInt32(rawHost) != nil {
                                    collector.record(ip: rawHost, name: name, service: type)
                                }
                            }
                            collector.untrack(conn)
                            conn.cancel()
                        case .failed, .cancelled:
                            collector.untrack(conn)
                            conn.cancel()
                        default:
                            break
                        }
                    }
                    collector.trackAndStart(conn, on: queue)
                }
            }
            browser.start(queue: queue)
            browsers.append(browser)
        }

        try? await Task.sleep(nanoseconds: UInt64(max(0.25, durationSec) * 1_000_000_000))
        for b in browsers { b.cancel() }
        collector.stopAndCancelAll()
        return collector.snapshot()
    }

    // MARK: - Device Classification & Topology Graph Builder

    public static func classifyDevice(
        ip: String,
        hostname: String,
        openPorts: [Int],
        vendor: String,
        services: [String],
        isGateway: Bool,
        isSelf: Bool
    ) -> String {
        if isGateway { return "router" }
        if isSelf {
            #if os(iOS)
            return "phone"
            #else
            return "laptop"
            #endif
        }
        let portSet = Set(openPorts)
        let svcJoined = services.joined(separator: " ").lowercased()
        let lowName = "\(hostname) \(vendor)".lowercased()

        if portSet.contains(9100) || portSet.contains(631) || portSet.contains(515) || svcJoined.contains("_ipp.") || lowName.contains("printer") || lowName.contains("epson") || lowName.contains("canon") || lowName.contains("brother") {
            return "printer"
        }
        if portSet.contains(5000) || portSet.contains(5001) || lowName.contains("synology") || lowName.contains("qnap") || lowName.contains("nas") || lowName.contains("diskstation") {
            return "nas"
        }
        if portSet.contains(3306) || portSet.contains(6379) || portSet.contains(5432) {
            return "db"
        }
        if portSet.contains(8006) || (portSet.contains(22) && (portSet.contains(80) || portSet.contains(443)) && !svcJoined.contains("companion-link")) {
            return "server"
        }
        if portSet.contains(62078) || lowName.contains("iphone") || lowName.contains("ipad") || lowName.contains("android") || lowName.contains("pixel") || lowName.contains("galaxy") {
            return "phone"
        }
        if lowName.contains("macbook") {
            return "laptop"
        }
        if portSet.contains(445) || portSet.contains(139) || portSet.contains(3389) || portSet.contains(548) || svcJoined.contains("_smb.") || lowName.contains("imac") || lowName.contains("mac-mini") || lowName.contains("desktop") || lowName.contains("win") {
            return "pc"
        }
        if portSet.contains(1883) || portSet.contains(554) || portSet.contains(8123) || svcJoined.contains("_hap.") || svcJoined.contains("_googlecast.") || svcJoined.contains("_airplay.") {
            return "iot"
        }
        if portSet.contains(53) {
            return "router"
        }
        return "pc"
    }

    private static func formatDeviceName(_ dev: LanDevice) -> String {
        if dev.isSelf {
            return dev.hostname.isEmpty ? "本机 iOS" : dev.hostname
        }
        if dev.isGateway && dev.hostname.isEmpty && dev.vendor.isEmpty {
            return "默认网关"
        }
        if !dev.hostname.isEmpty {
            return String(dev.hostname.prefix(28))
        }
        if !dev.vendor.isEmpty {
            return "\(dev.vendor) \(roleLabels[dev.deviceType] ?? "设备")"
        }
        let lastOctet = dev.ip.split(separator: ".").last.map(String.init) ?? dev.ip
        return "\(roleLabels[dev.deviceType] ?? "终端") .\(lastOctet)"
    }

    private static func snap16(_ v: Double) -> Int {
        Int((v / 16.0).rounded()) * 16
    }

    public static func buildTopologyContent(cidr: String, devices: [LanDevice], gatewayIp: String) -> [String: JSONValue] {
        let typePriority: [String: Int] = [
            "phone": 1, "laptop": 2, "pc": 3, "server": 4, "nas": 5,
            "db": 6, "printer": 7, "ap": 8, "switch": 9, "iot": 10, "router": 11
        ]

        var gwDev: LanDevice?
        var others: [LanDevice] = []
        for d in devices {
            if (d.isGateway || (!gatewayIp.isEmpty && d.ip == gatewayIp)) && gwDev == nil {
                gwDev = d
            } else {
                others.append(d)
            }
        }

        others.sort { a, b in
            if a.isSelf != b.isSelf { return a.isSelf }
            let pa = typePriority[a.deviceType] ?? 9
            let pb = typePriority[b.deviceType] ?? 9
            if pa != pb { return pa < pb }
            return (ipv4ToUInt32(a.ip) ?? .max) < (ipv4ToUInt32(b.ip) ?? .max)
        }

        let nodeW = 160.0
        let nodeH = 64.0
        let colStep = 208.0
        let rowStep = 128.0
        let padX = 48.0
        let padTop = 64.0
        let padBottom = 48.0
        let groupX = 48.0
        let groupY = 48.0

        var maxCols = others.count >= 4 ? 4 : max(1, others.count)
        if others.count > 12 { maxCols = 5 }
        let contentW = Double(maxCols) * nodeW + Double(maxCols - 1) * (colStep - nodeW)
        let groupW = Double(snap16(max(416.0, contentW + padX * 2.0)))

        func makeNode(_ d: LanDevice, nodeId: String, x: Double, y: Double) -> JSONValue {
            var notesParts: [String] = []
            if !d.vendor.isEmpty { notesParts.append(d.vendor) }
            if !d.openPorts.isEmpty {
                let topPorts = d.openPorts.prefix(6).map(String.init).joined(separator: ",")
                notesParts.append("端口 \(topPorts)")
            }
            let role = d.isSelf ? "本机终端" : (d.role.isEmpty ? (roleLabels[d.deviceType] ?? "设备") : d.role)
            let color = deviceColors[d.deviceType] ?? "#4B8B78"
            return .object([
                "id": .string(nodeId),
                "deviceType": .string(d.deviceType),
                "name": .string(d.name),
                "ip": .string(d.ip),
                "mac": .string(d.mac),
                "role": .string(role),
                "status": .string("online"),
                "notes": .string(notesParts.joined(separator: " · ")),
                "x": .int(Int64(snap16(x))),
                "y": .int(Int64(snap16(y))),
                "color": .string(color)
            ])
        }

        var nodes: [JSONValue] = []
        var links: [JSONValue] = []
        var gwNodeId = ""
        var startRowY = groupY + padTop

        if let gw = gwDev {
            gwNodeId = "dev-lan-gw"
            let gwX = Double(snap16(groupX + (groupW - nodeW) / 2.0))
            let gwY = Double(snap16(startRowY))
            nodes.append(makeNode(gw, nodeId: gwNodeId, x: gwX, y: gwY))
            startRowY = gwY + rowStep
        }

        let numRows = others.isEmpty ? 0 : ((others.count + maxCols - 1) / maxCols)
        for (idx, dev) in others.enumerated() {
            let row = idx / maxCols
            let col = idx % maxCols
            let itemsInRow = min(maxCols, others.count - row * maxCols)
            let rowWidth = Double(itemsInRow) * nodeW + Double(itemsInRow - 1) * (colStep - nodeW)
            let rowLeft = groupX + (groupW - rowWidth) / 2.0
            let x = Double(snap16(rowLeft + Double(col) * colStep))
            let y = Double(snap16(startRowY + Double(row) * rowStep))
            let nid = "dev-lan-\(idx + 1)"
            nodes.append(makeNode(dev, nodeId: nid, x: x, y: y))

            if !gwNodeId.isEmpty {
                let color = deviceColors[dev.deviceType] ?? "#4B8B78"
                links.append(.object([
                    "id": .string("lnk-lan-\(idx + 1)"),
                    "from": .string(gwNodeId),
                    "fromPort": .string("bottom"),
                    "to": .string(nid),
                    "toPort": .string("top"),
                    "style": .string("orthogonal"),
                    "label": .string(""),
                    "vlan": .string(""),
                    "bandwidth": .string(""),
                    "dashed": .bool(dev.deviceType == "iot"),
                    "color": .string(color)
                ]))
            }
        }

        let lastY = others.isEmpty ? (startRowY + nodeH) : (startRowY + Double(max(0, numRows - 1)) * rowStep + nodeH)
        let groupH = snap16(max(208.0, (lastY - groupY) + padBottom))

        let groups: [JSONValue] = [
            .object([
                "id": .string("grp-lan-1"),
                "title": .string("局域网 \(cidr)"),
                "subnet": .string(cidr),
                "x": .int(Int64(groupX)),
                "y": .int(Int64(groupY)),
                "w": .int(Int64(groupW)),
                "h": .int(Int64(groupH)),
                "color": .string("#4B8B78")
            ])
        ]

        return [
            "gridSnap": .bool(true),
            "viewport": .object(["x": .int(32), "y": .int(24), "zoom": .double(0.92)]),
            "groups": .array(groups),
            "nodes": .array(nodes),
            "links": .array(links)
        ]
    }

    // MARK: - Public Async Subnet Sweep & Live Device Probing

    public static func scanSubnet(
        manualCidr: String? = nil,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> LanScanOutcome {
        let subnetInfo: LanSubnetInfo?
        if let rawManual = manualCidr?.trimmingCharacters(in: .whitespacesAndNewlines), !rawManual.isEmpty {
            guard let parsed = parseManualSubnet(rawManual) else {
                return LanScanOutcome(ok: false, error: "网段格式无效（仅支持私有局域网段）")
            }
            subnetInfo = parsed
        } else {
            subnetInfo = detectLocalSubnet()
        }

        guard let subnet = subnetInfo,
              let netStart = ipv4ToUInt32(subnet.prefixIp) else {
            return LanScanOutcome(ok: false, error: "未检测到局域网 Wi-Fi 连接")
        }

        let hostTotal = max(0, (1 << (32 - subnet.prefixLen)) - 2)
        guard hostTotal > 0 && hostTotal <= 1024 else {
            return LanScanOutcome(ok: false, error: "扫描网段过大，请使用 /24 网段")
        }

        let ifIndex = Darwin.if_nametoindex(subnet.ifaceName)
        var targetIps: [String] = []
        targetIps.reserveCapacity(hostTotal)
        for offset in 1...UInt32(hostTotal) {
            targetIps.append(uint32ToIPv4(netStart &+ offset))
        }

        onProgress?(0, targetIps.count)

        async let bonjourTask = discoverBonjourPeers(durationSec: 0.85)

        struct HostSweepHit: Sendable {
            let ip: String
            let latencyMs: Int
            let initialOpenPorts: [Int]
        }

        var sweepHits: [String: HostSweepHit] = [:]
        var zeroLatencyHits = 0
        let batchSize = 32
        var completed = 0

        for batchStart in stride(from: 0, to: targetIps.count, by: batchSize) {
            if Task.isCancelled { break }
            let slice = Array(targetIps[batchStart..<min(batchStart + batchSize, targetIps.count)])
            let batchResults = await withTaskGroup(of: HostSweepHit?.self, returning: [HostSweepHit].self) { group in
                for ip in slice {
                    group.addTask {
                        await Task.detached(priority: .utility) { () -> HostSweepHit? in
                            var openPorts: [Int] = []
                            var bestMs: Int?
                            for p in sweepProbePorts.prefix(4) {
                                switch probeTcpPortSync(ip: ip, port: p, ifIndex: ifIndex, timeoutMs: 170) {
                                case .open(let ms):
                                    openPorts.append(p)
                                    bestMs = min(bestMs ?? ms, ms)
                                case .closedResetAlive(let ms):
                                    bestMs = min(bestMs ?? ms, ms)
                                case .unreachable:
                                    break
                                }
                            }
                            if bestMs == nil {
                                if let icmpMs = probeIcmpEchoSync(ip: ip, ifIndex: ifIndex, timeoutMs: 160) {
                                    bestMs = icmpMs
                                }
                            }
                            guard let latency = bestMs else { return nil }
                            return HostSweepHit(ip: ip, latencyMs: latency, initialOpenPorts: openPorts)
                        }.value
                    }
                }
                var collected: [HostSweepHit] = []
                for await item in group {
                    if let hit = item { collected.append(hit) }
                }
                return collected
            }
            for hit in batchResults {
                sweepHits[hit.ip] = hit
                if hit.latencyMs <= 2 && hit.initialOpenPorts.count >= 3 {
                    zeroLatencyHits += 1
                }
            }
            completed += slice.count
            onProgress?(completed, targetIps.count)
        }

        let bonjourMap = await bonjourTask
        for (ip, _) in bonjourMap where sweepHits[ip] == nil {
            if let ipVal = ipv4ToUInt32(ip), (ipVal & (0xFFFF_FFFF << (32 - subnet.prefixLen))) == netStart {
                sweepHits[ip] = HostSweepHit(ip: ip, latencyMs: 5, initialOpenPorts: [])
            }
        }

        if !subnet.localIp.isEmpty {
            sweepHits[subnet.localIp] = HostSweepHit(ip: subnet.localIp, latencyMs: 1, initialOpenPorts: sweepHits[subnet.localIp]?.initialOpenPorts ?? [])
        }
        if !subnet.gatewayIp.isEmpty && sweepHits[subnet.gatewayIp] == nil {
            if let gwMs = probeIcmpEchoSync(ip: subnet.gatewayIp, ifIndex: ifIndex, timeoutMs: 250) {
                sweepHits[subnet.gatewayIp] = HostSweepHit(ip: subnet.gatewayIp, latencyMs: gwMs, initialOpenPorts: [])
            }
        }

        var warningMsg = ""
        if isLikelyProxyHijack(aliveCount: sweepHits.count, identicalZeroLatencyCount: zeroLatencyHits, subnetHostCount: targetIps.count) {
            warningMsg = "检测到代理软件可能劫持局域网探测，已过滤异常节点"
            sweepHits = sweepHits.filter { (ip, hit) in
                ip == subnet.localIp || ip == subnet.gatewayIp || bonjourMap[ip] != nil || hit.latencyMs > 2
            }
        }

        let liveList = sweepHits.values.sorted { (ipv4ToUInt32($0.ip) ?? 0) < (ipv4ToUInt32($1.ip) ?? 0) }
        let localDeviceName = ProcessInfo.processInfo.hostName.split(separator: ".").first.map(String.init) ?? "iPhone"

        let enrichedDevices = await withTaskGroup(of: LanDevice.self, returning: [LanDevice].self) { group in
            for hit in liveList {
                let bj = bonjourMap[hit.ip]
                group.addTask {
                    await Task.detached(priority: .utility) { () -> LanDevice in
                        let isSelf = (!subnet.localIp.isEmpty && hit.ip == subnet.localIp)
                        let isGw = (!subnet.gatewayIp.isEmpty && hit.ip == subnet.gatewayIp)
                        var openSet = Set(hit.initialOpenPorts)
                        for p in detailProbePorts where !openSet.contains(p) {
                            if case .open = probeTcpPortSync(ip: hit.ip, port: p, ifIndex: ifIndex, timeoutMs: 180) {
                                openSet.insert(p)
                            }
                        }
                        let openPorts = openSet.sorted()
                        var hostname = isSelf ? localDeviceName : (bj?.name ?? "")
                        if hostname.isEmpty && (openSet.contains(445) || openSet.contains(139)) {
                            hostname = queryNetBiosNameSync(ip: hit.ip, ifIndex: ifIndex)
                        }
                        if hostname.isEmpty && !isSelf {
                            hostname = reverseDnsSync(ip: hit.ip)
                        }

                        var vendor = isSelf ? "Apple" : ""
                        let services = bj?.services ?? []
                        if vendor.isEmpty && (openSet.contains(62078) || services.contains(where: { $0.contains("companion-link") || $0.contains("airplay") })) {
                            vendor = "Apple"
                        }
                        if let httpPort = [80, 8080, 5000, 8123].first(where: { openSet.contains($0) }) {
                            let banner = probeHttpBannerSync(ip: hit.ip, port: httpPort, ifIndex: ifIndex)
                            if vendor.isEmpty && !banner.vendor.isEmpty { vendor = banner.vendor }
                            if hostname.isEmpty && !banner.title.isEmpty { hostname = banner.title }
                        }

                        let dtype = classifyDevice(
                            ip: hit.ip,
                            hostname: hostname,
                            openPorts: openPorts,
                            vendor: vendor,
                            services: services,
                            isGateway: isGw,
                            isSelf: isSelf
                        )
                        let role = isSelf ? "本机终端" : (roleLabels[dtype] ?? "设备")
                        let draft = LanDevice(
                            ip: hit.ip,
                            name: "",
                            deviceType: dtype,
                            role: role,
                            openPorts: openPorts,
                            latencyMs: hit.latencyMs,
                            isGateway: isGw,
                            isSelf: isSelf,
                            hostname: hostname,
                            mac: "",
                            vendor: vendor,
                            services: services
                        )
                        return LanDevice(
                            ip: draft.ip,
                            name: formatDeviceName(draft),
                            deviceType: draft.deviceType,
                            role: draft.role,
                            openPorts: draft.openPorts,
                            latencyMs: draft.latencyMs,
                            isGateway: draft.isGateway,
                            isSelf: draft.isSelf,
                            hostname: draft.hostname,
                            mac: draft.mac,
                            vendor: draft.vendor,
                            services: draft.services
                        )
                    }.value
                }
            }
            var out: [LanDevice] = []
            for await d in group { out.append(d) }
            return out.sorted { (ipv4ToUInt32($0.ip) ?? 0) < (ipv4ToUInt32($1.ip) ?? 0) }
        }

        let effectiveGw = enrichedDevices.contains(where: { $0.ip == subnet.gatewayIp }) ? subnet.gatewayIp : (enrichedDevices.first(where: { $0.isGateway })?.ip ?? "")
        let topo = buildTopologyContent(cidr: subnet.cidr, devices: enrichedDevices, gatewayIp: effectiveGw)
        return LanScanOutcome(
            ok: true,
            subnet: subnet,
            devices: enrichedDevices,
            topologyContent: topo,
            warning: warningMsg,
            error: ""
        )
    }

    public static func scanLanTopologyJSON(
        cidr: String? = nil,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> [String: JSONValue] {
        let outcome = await scanSubnet(manualCidr: cidr, onProgress: onProgress)
        guard outcome.ok, let sub = outcome.subnet else {
            return [
                "ok": .bool(false),
                "error": .string(outcome.error.isEmpty ? "局域网扫描失败" : outcome.error)
            ]
        }
        let devJson: [JSONValue] = outcome.devices.map { d in
            .object([
                "ip": .string(d.ip),
                "name": .string(d.name),
                "deviceType": .string(d.deviceType),
                "role": .string(d.role),
                "openPorts": .array(d.openPorts.map { .int(Int64($0)) }),
                "latencyMs": .int(Int64(d.latencyMs)),
                "isGateway": .bool(d.isGateway),
                "isLocal": .bool(d.isSelf),
                "hostname": .string(d.hostname),
                "mac": .string(d.mac),
                "vendor": .string(d.vendor)
            ])
        }
        var out: [String: JSONValue] = [
            "ok": .bool(true),
            "cidr": .string(sub.cidr),
            "localIp": .string(sub.localIp),
            "gateway": .string(sub.gatewayIp),
            "count": .int(Int64(outcome.devices.count)),
            "deviceCount": .int(Int64(outcome.devices.count)),
            "devices": .array(devJson),
            "topology": .object(outcome.topologyContent)
        ]
        if !outcome.warning.isEmpty {
            out["warning"] = .string(outcome.warning)
        }
        return out
    }

    public static func probeDevices(
        ips: [String],
        extraPortsByIp: [String: [Int]] = [:]
    ) async -> [String: ProbeResult] {
        let detected = detectLocalSubnet()
        let ifIndex = Darwin.if_nametoindex(detected?.ifaceName ?? "en0")
        let localIp = detected?.localIp ?? ""
        let uniqueIps = Array(Set(ips.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { ipv4ToUInt32($0) != nil }))
        guard !uniqueIps.isEmpty else { return [:] }

        return await withTaskGroup(of: ProbeResult.self, returning: [String: ProbeResult].self) { group in
            for ip in uniqueIps {
                let extra = extraPortsByIp[ip] ?? []
                group.addTask {
                    await Task.detached(priority: .utility) { () -> ProbeResult in
                        if !localIp.isEmpty && ip == localIp {
                            return ProbeResult(ip: ip, online: true, latencyMs: 1, openPorts: [], method: "self")
                        }
                        let candidatePorts = Array(Set(extra + sweepProbePorts.prefix(5))).sorted()
                        var openPorts: [Int] = []
                        var bestMs: Int?
                        var method = ""
                        for p in candidatePorts {
                            switch probeTcpPortSync(ip: ip, port: p, ifIndex: ifIndex, timeoutMs: 260) {
                            case .open(let ms):
                                openPorts.append(p)
                                bestMs = min(bestMs ?? ms, ms)
                                if method.isEmpty { method = "tcp" }
                            case .closedResetAlive(let ms):
                                bestMs = min(bestMs ?? ms, ms)
                                if method.isEmpty { method = "rst" }
                            case .unreachable:
                                break
                            }
                        }
                        if bestMs == nil, let icmpMs = probeIcmpEchoSync(ip: ip, ifIndex: ifIndex, timeoutMs: 260) {
                            bestMs = icmpMs
                            method = "icmp"
                        }
                        if let ms = bestMs {
                            return ProbeResult(ip: ip, online: true, latencyMs: ms, openPorts: openPorts, method: method)
                        }
                        return ProbeResult(ip: ip, online: false, latencyMs: 0, openPorts: [], method: "timeout")
                    }.value
                }
            }
            var map: [String: ProbeResult] = [:]
            for await res in group { map[res.ip] = res }
            return map
        }
    }
}
