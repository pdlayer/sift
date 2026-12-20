import Darwin
import Foundation

struct GeoLocation: Equatable {
    let lat: Double
    let lon: Double
    let countryCode: String
    let country: String
    let city: String

    var flag: String {
        guard countryCode.count == 2 else { return "🌐" }
        let base: UInt32 = 127397
        return countryCode
            .uppercased()
            .unicodeScalars
            .compactMap { UnicodeScalar(base + $0.value) }
            .map(String.init)
            .joined()
    }

    var shortLabel: String {
        if !city.isEmpty && !countryCode.isEmpty {
            return "\(city), \(countryCode)"
        }
        return !country.isEmpty ? country : countryCode
    }
}

/// 100% offline IPv4 + IPv6-to-country lookup backed by bundled `ip-country.bin` and `ip-country-v6.bin`.
/// Never sends peer IPs or user IP to any external service.
@MainActor
final class GeoIPService: ObservableObject {
    static let shared = GeoIPService()

    @Published private(set) var locations: [String: GeoLocation] = [:]
    @Published private(set) var selfLocation: GeoLocation?

    private let tableV4: Data
    private let countV4: Int
    private let sizeV4 = 10

    private let tableV6: Data
    private let countV6: Int
    private let sizeV6 = 18

    private init() {
        if let url = Bundle.main.url(forResource: "ip-country", withExtension: "bin"),
           let data = try? Data(contentsOf: url) {
            self.tableV4 = data
            self.countV4 = data.count / 10
        } else {
            self.tableV4 = Data()
            self.countV4 = 0
        }

        if let url = Bundle.main.url(forResource: "ip-country-v6", withExtension: "bin"),
           let data = try? Data(contentsOf: url) {
            self.tableV6 = data
            self.countV6 = data.count / 18
        } else {
            self.tableV6 = Data()
            self.countV6 = 0
        }
    }

    func resolveSelfIfNeeded() {
        // Offline only: no external requests.
    }

    func resolve(ips: [String]) {
        guard countV4 > 0 || countV6 > 0 else { return }
        var updated = locations
        var changed = false

        for ip in ips where updated[ip] == nil {
            let code: String?
            if ip.contains(":") {
                if let prefix64 = parseIPv6Prefix64(ip) {
                    code = lookupCountryV6(prefix64)
                } else {
                    code = nil
                }
            } else if let ipv4 = parseIPv4(ip) {
                code = lookupCountryV4(ipv4)
            } else {
                code = nil
            }
            guard let code, let info = Self.countryCoords[code] else {
                continue
            }
            updated[ip] = GeoLocation(
                lat: info.0,
                lon: info.1,
                countryCode: code,
                country: info.2,
                city: ""
            )
            changed = true
        }

        if changed {
            locations = updated
        }
    }

    private func parseIPv4(_ ip: String) -> UInt32? {
        let parts = ip.split(separator: ".")
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for part in parts {
            guard let octet = UInt32(part), octet <= 255 else { return nil }
            value = (value << 8) | octet
        }
        return value
    }

    private func parseIPv6Prefix64(_ ip: String) -> UInt64? {
        var addr = in6_addr()
        let ok = ip.withCString { cstr in
            inet_pton(AF_INET6, cstr, &addr)
        }
        guard ok == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { raw in
            var value: UInt64 = 0
            for i in 0..<8 {
                value = (value << 8) | UInt64(raw[i])
            }
            return value
        }
    }

    private func lookupCountryV4(_ ip: UInt32) -> String? {
        var low = 0
        var high = countV4 - 1
        return tableV4.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return nil
            }
            while low <= high {
                let mid = (low + high) >> 1
                let off = mid * sizeV4
                let start = (UInt32(ptr[off]) << 24)
                    | (UInt32(ptr[off + 1]) << 16)
                    | (UInt32(ptr[off + 2]) << 8)
                    | UInt32(ptr[off + 3])
                let end = (UInt32(ptr[off + 4]) << 24)
                    | (UInt32(ptr[off + 5]) << 16)
                    | (UInt32(ptr[off + 6]) << 8)
                    | UInt32(ptr[off + 7])

                if ip < start {
                    if mid == 0 { break }
                    high = mid - 1
                } else if ip > end {
                    low = mid + 1
                } else {
                    return String(bytes: [ptr[off + 8], ptr[off + 9]], encoding: .ascii)
                }
            }
            return nil
        }
    }

    private func lookupCountryV6(_ ip64: UInt64) -> String? {
        var low = 0
        var high = countV6 - 1
        return tableV6.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return nil
            }
            while low <= high {
                let mid = (low + high) >> 1
                let off = mid * sizeV6
                var start: UInt64 = 0
                var end: UInt64 = 0
                for i in 0..<8 {
                    start = (start << 8) | UInt64(ptr[off + i])
                    end = (end << 8) | UInt64(ptr[off + 8 + i])
                }

                if ip64 < start {
                    if mid == 0 { break }
                    high = mid - 1
                } else if ip64 > end {
                    low = mid + 1
                } else {
                    return String(bytes: [ptr[off + 16], ptr[off + 17]], encoding: .ascii)
                }
            }
            return nil
        }
    }

    private static let countryCoords: [String: (Double, Double, String)] = [
        "US": (39.8, -98.6, "United States"),
        "CA": (56.1, -106.3, "Canada"),
        "GB": (54.0, -2.0, "United Kingdom"),
        "DE": (51.2, 10.4, "Germany"),
        "NL": (52.1, 5.3, "Netherlands"),
        "FR": (46.2, 2.2, "France"),
        "RU": (61.5, 95.0, "Russia"),
        "UA": (49.0, 31.4, "Ukraine"),
        "PL": (51.9, 19.1, "Poland"),
        "ES": (40.4, -3.7, "Spain"),
        "IT": (42.8, 12.6, "Italy"),
        "PT": (39.4, -8.2, "Portugal"),
        "SE": (62.0, 15.0, "Sweden"),
        "FI": (64.0, 26.0, "Finland"),
        "NO": (62.0, 10.0, "Norway"),
        "DK": (56.2, 9.5, "Denmark"),
        "CH": (46.8, 8.2, "Switzerland"),
        "AT": (47.5, 14.5, "Austria"),
        "BE": (50.5, 4.5, "Belgium"),
        "CZ": (49.8, 15.5, "Czechia"),
        "SK": (48.7, 19.7, "Slovakia"),
        "HU": (47.2, 19.5, "Hungary"),
        "RO": (45.9, 24.9, "Romania"),
        "BG": (42.7, 25.5, "Bulgaria"),
        "GR": (39.1, 21.8, "Greece"),
        "TR": (39.0, 35.2, "Turkey"),
        "IL": (31.0, 34.8, "Israel"),
        "AE": (24.0, 54.0, "UAE"),
        "KZ": (48.0, 67.0, "Kazakhstan"),
        "BY": (53.7, 27.9, "Belarus"),
        "UZ": (41.4, 64.6, "Uzbekistan"),
        "GE": (42.3, 43.4, "Georgia"),
        "JP": (36.2, 138.2, "Japan"),
        "KR": (36.5, 127.8, "South Korea"),
        "CN": (35.9, 104.2, "China"),
        "TW": (23.7, 121.0, "Taiwan"),
        "HK": (22.3, 114.2, "Hong Kong"),
        "SG": (1.35, 103.8, "Singapore"),
        "IN": (21.0, 78.0, "India"),
        "ID": (-2.5, 118.0, "Indonesia"),
        "TH": (15.8, 100.9, "Thailand"),
        "VN": (14.1, 108.3, "Vietnam"),
        "MY": (4.2, 101.9, "Malaysia"),
        "PH": (12.9, 121.8, "Philippines"),
        "AU": (-25.3, 133.8, "Australia"),
        "NZ": (-41.5, 172.5, "New Zealand"),
        "BR": (-14.2, -51.9, "Brazil"),
        "AR": (-38.4, -63.6, "Argentina"),
        "MX": (23.6, -102.5, "Mexico"),
        "CL": (-35.7, -71.5, "Chile"),
        "CO": (4.6, -74.3, "Colombia"),
        "ZA": (-30.6, 22.9, "South Africa"),
        "EG": (26.8, 30.8, "Egypt"),
        "IE": (53.4, -8.2, "Ireland"),
        "LT": (55.2, 23.9, "Lithuania"),
        "LV": (56.9, 24.6, "Latvia"),
        "EE": (58.6, 25.0, "Estonia"),
        "HR": (45.1, 15.2, "Croatia"),
        "RS": (44.0, 21.0, "Serbia"),
        "SI": (46.1, 14.9, "Slovenia"),
        "MD": (47.4, 28.4, "Moldova"),
    ]
}
