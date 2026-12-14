import Foundation

// Pure: Foundation only. The caller reads the services from IOKit and runs the tool.

/// Writing `UserKeyMapping` through `/usr/bin/hidutil`. From macOS 27 an app can't set it
/// itself (`IOHIDServiceClientSetProperty` needs the private `com.apple.private.hid.client.admin`
/// entitlement and quietly does nothing without it); hidutil carries Apple's own entitlement.
/// Reading it is still allowed, so the lists are read through IOKit and only written here.
public enum HIDUtil {
    public static let path = "/usr/bin/hidutil"

    /// The properties of one HID service that `hidutil property --matching` understands, as
    /// the service reports them. One it doesn't report is left out. Its own primary usage
    /// keeps a keyboard's siblings on the same device (the trackpad, the consumer keys) out.
    public struct Match: Hashable, Sendable, Encodable {
        public var vendorID: Int?
        public var productID: Int?
        public var locationID: Int?
        public var transport: String?
        public var primaryUsagePage: Int?
        public var primaryUsage: Int?

        public init(vendorID: Int? = nil, productID: Int? = nil, locationID: Int? = nil, transport: String? = nil,
                    primaryUsagePage: Int? = nil, primaryUsage: Int? = nil)
        {
            self.vendorID = vendorID
            self.productID = productID
            self.locationID = locationID
            self.transport = transport
            self.primaryUsagePage = primaryUsagePage
            self.primaryUsage = primaryUsage
        }

        enum CodingKeys: String, CodingKey {
            case vendorID = "VendorID", productID = "ProductID", locationID = "LocationID", transport = "Transport"
            case primaryUsagePage = "PrimaryUsagePage", primaryUsage = "PrimaryUsage"
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(vendorID, forKey: .vendorID)
            try c.encodeIfPresent(productID, forKey: .productID)
            try c.encodeIfPresent(locationID, forKey: .locationID)
            try c.encodeIfPresent(transport, forKey: .transport)
            try c.encodeIfPresent(primaryUsagePage, forKey: .primaryUsagePage)
            try c.encodeIfPresent(primaryUsage, forKey: .primaryUsage)
        }

        /// Without a primary usage it would pick every service with the rest (an empty match
        /// picks them all), so it isn't used.
        public var isUsable: Bool { primaryUsagePage != nil && primaryUsage != nil }

        /// hidutil, given this match, would also pick a service with `other`'s properties:
        /// every property set here has the same value there.
        public func covers(_ other: Match) -> Bool {
            func same<T: Equatable>(_ a: T?, _ b: T?) -> Bool { a == nil || a == b }
            return same(vendorID, other.vendorID) && same(productID, other.productID)
                && same(locationID, other.locationID) && same(transport, other.transport)
                && same(primaryUsagePage, other.primaryUsagePage) && same(primaryUsage, other.primaryUsage)
        }

        /// For `--matching`: sorted keys, decimal numbers.
        public var json: String? { HIDUtil.json(self) }
    }

    /// For `--set`: the whole list, which replaces the service's.
    public static func mappingJSON(_ list: [UserKeyMapping.Entry]) -> String? {
        json(["UserKeyMapping": list.map(MappingItem.init)])
    }

    /// `hidutil` arguments that set `list` as the `UserKeyMapping` of the services `match`
    /// picks. Nil if either can't be encoded (never expected), rather than a match that picks
    /// every service.
    public static func setArguments(matching match: Match, list: [UserKeyMapping.Entry]) -> [String]? {
        guard match.isUsable, let m = match.json, let l = mappingJSON(list) else { return nil }
        return ["property", "--matching", m, "--set", l]
    }

    /// One hidutil call: `list` on every service `match` picks, which are `services`.
    public struct Write: Equatable, Sendable {
        public var match: Match
        public var list: [UserKeyMapping.Entry]
        public var services: [UInt64]

        public init(match: Match, list: [UserKeyMapping.Entry], services: [UInt64]) {
            self.match = match
            self.list = list
            self.services = services
        }
    }

    /// The calls that make `changes` (from `KeyMappingPlan`), one per distinct match. A
    /// keyboard's match also picks every keyboard it covers, so a call is only made when all
    /// of those end up with the same list (identical keyboards on one match share a call).
    /// The keyboards that can't be written that way, or have no usable match, are returned
    /// as `unmatched` and left alone.
    public static func plan(_ changes: [UInt64: [UserKeyMapping.Entry]],
                            keyboards: [UInt64: (match: Match, list: [UserKeyMapping.Entry])])
        -> (writes: [Write], unmatched: [UInt64])
    {
        var writes: [Write] = []
        var unmatched: [UInt64] = []
        for id in changes.keys.sorted() {
            guard let list = changes[id], let match = keyboards[id]?.match, match.isUsable else {
                unmatched.append(id)
                continue
            }
            if writes.contains(where: { $0.services.contains(id) }) { continue }
            let picked = keyboards.filter { match.covers($0.value.match) }.keys.sorted()
            if picked.allSatisfy({ (changes[$0] ?? keyboards[$0]?.list) == list }) {
                writes.append(Write(match: match, list: list, services: picked))
            } else {
                unmatched.append(id)
            }
        }
        return (writes, unmatched)
    }

    private struct MappingItem: Encodable {
        let src: UInt64
        let dst: UInt64
        init(_ e: UserKeyMapping.Entry) {
            src = e.src
            dst = e.dst
        }

        enum CodingKeys: String, CodingKey {
            case src = "HIDKeyboardModifierMappingSrc", dst = "HIDKeyboardModifierMappingDst"
        }
    }

    private static func json(_ value: some Encodable) -> String? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? enc.encode(value)).flatMap { String(data: $0, encoding: .utf8) }
    }
}
