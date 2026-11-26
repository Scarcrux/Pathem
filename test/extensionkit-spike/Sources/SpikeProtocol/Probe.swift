import Darwin
import Foundation

public let pointID = "com.scarcrux.pathem.extensionkit-spike.probe"
public let extensionID = "com.scarcrux.pathem.extensionkit-spike-companion.fixture"

@objc(PathemSpikeProbe) public protocol Probe: NSObjectProtocol {
    func probe(
        _ challenge: String, fixture: String, reply: @escaping (String, Int32, Int32, Int32) -> Void
    )
}

public func openStatus(_ path: String) -> Int32 {
    let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return errno }
    Darwin.close(fd)
    return 0
}
