import Foundation

/// What the iPhone device page shows about a paired device, read through lockdown GetValue:
/// the root domain (DeviceName, ProductType, ProductVersion), `com.apple.disk_usage`, and
/// `com.apple.mobile.battery`. Every field is optional because lockdown withholds domains
/// from an unpaired or locked device and the page must still render what it has.
public struct IOSDeviceInfo: Sendable, Equatable, Codable {
    public var name: String?
    public var productType: String?
    public var productVersion: String?
    public var capacityBytes: Int64?
    public var freeBytes: Int64?
    public var batteryPercent: Int?
    public var isCharging: Bool?

    public init(
        name: String? = nil, productType: String? = nil, productVersion: String? = nil,
        capacityBytes: Int64? = nil, freeBytes: Int64? = nil, batteryPercent: Int? = nil,
        isCharging: Bool? = nil
    ) {
        self.name = name
        self.productType = productType
        self.productVersion = productVersion
        self.capacityBytes = capacityBytes
        self.freeBytes = freeBytes
        self.batteryPercent = batteryPercent
        self.isCharging = isCharging
    }

    /// The marketing model ("iPhone 15 Pro"), or nil for a ProductType we don't know.
    public var marketingName: String? { productType.flatMap(IOSProductCatalog.marketingName) }

    /// Build the info from the three lockdown value dictionaries (each may be empty).
    public static func parse(
        root: [String: Any], disk: [String: Any], battery: [String: Any]
    ) -> IOSDeviceInfo {
        var info = IOSDeviceInfo()
        info.name = nonEmpty(root["DeviceName"])
        info.productType = nonEmpty(root["ProductType"])
        info.productVersion = nonEmpty(root["ProductVersion"])
        // TotalDiskCapacity is the whole flash; TotalDataCapacity is only the user partition.
        info.capacityBytes = int64(disk["TotalDiskCapacity"]) ?? int64(disk["TotalDataCapacity"])
        info.freeBytes = int64(disk["AmountDataAvailable"]) ?? int64(disk["TotalDataAvailable"])
        if let level = int64(battery["BatteryCurrentCapacity"]) {
            info.batteryPercent = Int(min(max(level, 0), 100))
        }
        if let charging = bool(battery["BatteryIsCharging"]) { info.isCharging = charging }
        return info
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return text
    }

    private static func int64(_ value: Any?) -> Int64? {
        if let number = value as? Int64 { return number }
        if let number = value as? Int { return Int64(number) }
        if let number = value as? UInt64 { return Int64(exactly: number) }
        if let number = value as? NSNumber, !(value is Bool) { return number.int64Value }
        return nil
    }

    private static func bool(_ value: Any?) -> Bool? {
        if let flag = value as? Bool { return flag }
        if let number = value as? Int { return number != 0 }
        return nil
    }
}

/// ProductType identifiers (what lockdown reports) mapped to the names people know.
public enum IOSProductCatalog {
    public static func marketingName(_ productType: String) -> String? { table[productType] }

    static let table: [String: String] = [
        "iPhone8,1": "iPhone 6s", "iPhone8,2": "iPhone 6s Plus", "iPhone8,4": "iPhone SE",
        "iPhone9,1": "iPhone 7", "iPhone9,3": "iPhone 7", "iPhone9,2": "iPhone 7 Plus",
        "iPhone9,4": "iPhone 7 Plus", "iPhone10,1": "iPhone 8", "iPhone10,4": "iPhone 8",
        "iPhone10,2": "iPhone 8 Plus", "iPhone10,5": "iPhone 8 Plus", "iPhone10,3": "iPhone X",
        "iPhone10,6": "iPhone X", "iPhone11,2": "iPhone XS", "iPhone11,4": "iPhone XS Max",
        "iPhone11,6": "iPhone XS Max", "iPhone11,8": "iPhone XR", "iPhone12,1": "iPhone 11",
        "iPhone12,3": "iPhone 11 Pro", "iPhone12,5": "iPhone 11 Pro Max",
        "iPhone12,8": "iPhone SE (2nd generation)", "iPhone13,1": "iPhone 12 mini",
        "iPhone13,2": "iPhone 12", "iPhone13,3": "iPhone 12 Pro",
        "iPhone13,4": "iPhone 12 Pro Max", "iPhone14,4": "iPhone 13 mini",
        "iPhone14,5": "iPhone 13", "iPhone14,2": "iPhone 13 Pro",
        "iPhone14,3": "iPhone 13 Pro Max", "iPhone14,6": "iPhone SE (3rd generation)",
        "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus", "iPhone15,2": "iPhone 14 Pro",
        "iPhone15,3": "iPhone 14 Pro Max", "iPhone15,4": "iPhone 15",
        "iPhone15,5": "iPhone 15 Plus",
        "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
        "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus", "iPhone17,1": "iPhone 16 Pro",
        "iPhone17,2": "iPhone 16 Pro Max", "iPhone17,5": "iPhone 16e",
        "iPhone18,1": "iPhone 17 Pro", "iPhone18,2": "iPhone 17 Pro Max",
        "iPhone18,3": "iPhone 17", "iPhone18,4": "iPhone Air",
        "iPad7,5": "iPad (6th generation)", "iPad7,6": "iPad (6th generation)",
        "iPad7,11": "iPad (7th generation)", "iPad7,12": "iPad (7th generation)",
        "iPad11,6": "iPad (8th generation)", "iPad11,7": "iPad (8th generation)",
        "iPad12,1": "iPad (9th generation)", "iPad12,2": "iPad (9th generation)",
        "iPad13,18": "iPad (10th generation)", "iPad13,19": "iPad (10th generation)",
        "iPad11,1": "iPad mini (5th generation)", "iPad11,2": "iPad mini (5th generation)",
        "iPad14,1": "iPad mini (6th generation)", "iPad14,2": "iPad mini (6th generation)",
        "iPad13,1": "iPad Air (4th generation)", "iPad13,2": "iPad Air (4th generation)",
        "iPad13,16": "iPad Air (5th generation)", "iPad13,17": "iPad Air (5th generation)",
    ]
}
