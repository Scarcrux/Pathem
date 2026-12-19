import Foundation
import Testing

@testable import PathemEngine

@Suite struct IOSDeviceInfoTests {
    @Test func parsesTheThreeLockdownDomains() {
        let info = IOSDeviceInfo.parse(
            root: [
                "DeviceName": "Sam's iPhone", "ProductType": "iPhone16,1", "ProductVersion": "18.2",
            ],
            disk: [
                "TotalDiskCapacity": Int64(256_000_000_000),
                "TotalDataCapacity": Int64(250_000_000_000),
                "AmountDataAvailable": Int64(100_000_000_000),
            ],
            battery: ["BatteryCurrentCapacity": 87, "BatteryIsCharging": true])
        #expect(info.name == "Sam's iPhone")
        #expect(info.marketingName == "iPhone 15 Pro")
        #expect(info.productVersion == "18.2")
        #expect(info.capacityBytes == 256_000_000_000)
        #expect(info.freeBytes == 100_000_000_000)
        #expect(info.batteryPercent == 87)
        #expect(info.isCharging == true)
    }

    @Test func fallsBackToTheDataPartitionKeysAndAcceptsNumericBooleans() {
        let info = IOSDeviceInfo.parse(
            root: [:], disk: ["TotalDataCapacity": 64, "TotalDataAvailable": 10],
            battery: ["BatteryCurrentCapacity": 250, "BatteryIsCharging": 0])
        #expect(info.capacityBytes == 64)
        #expect(info.freeBytes == 10)
        #expect(info.batteryPercent == 100)  // clamped
        #expect(info.isCharging == false)
    }

    @Test func missingDomainsLeaveFieldsNilInsteadOfInventingThem() {
        let info = IOSDeviceInfo.parse(root: ["DeviceName": ""], disk: [:], battery: [:])
        #expect(info == IOSDeviceInfo())
        #expect(info.marketingName == nil)
    }

    @Test func unknownProductTypeHasNoMarketingNameAndKnownOnesMap() {
        #expect(IOSProductCatalog.marketingName("iPhone99,9") == nil)
        #expect(IOSProductCatalog.marketingName("iPhone14,5") == "iPhone 13")
        #expect(IOSProductCatalog.marketingName("iPhone17,3") == "iPhone 16")
    }

    @Test func infoRoundTripsThroughJSONForTheHelperHandoff() throws {
        let info = IOSDeviceInfo(
            name: "A", productType: "iPhone14,5", batteryPercent: 5, isCharging: false)
        let back = try JSONDecoder().decode(IOSDeviceInfo.self, from: JSONEncoder().encode(info))
        #expect(back == info)
    }
}
