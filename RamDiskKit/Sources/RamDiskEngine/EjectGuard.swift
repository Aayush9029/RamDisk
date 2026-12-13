import DiskArbitration
import Foundation
import Synchronization

final class EjectGuard {
    private static let protected = Mutex<[String: String]>([:])
    private let session = DASessionCreate(nil)

    init() {
        guard let session else { return }
        DARegisterDiskUnmountApprovalCallback(session, nil, { disk, _ in
            guard let name = DADiskGetBSDName(disk),
                  let path = EjectGuard.protected.withLock({ $0["/dev/" + String(cString: name)] }),
                  let description = DADiskCopyDescription(disk) as? [String: Any],
                  let volume = description[kDADiskDescriptionVolumePathKey as String] as? URL,
                  volume.path == path else { return nil }
            let busy = DAReturn(truncatingIfNeeded: kDAReturnBusy)
            return .passRetained(DADissenterCreate(nil, busy, "Eject in RamDisk to save your files." as CFString))
        }, nil)
        DASessionSetDispatchQueue(session, DispatchQueue(label: "RamDisk.approvals"))
    }

    func protect(_ volumes: [String: String]) {
        Self.protected.withLock { $0 = volumes }
    }

    static func unmount(_ device: String, path: String) throws {
        protected.withLock { $0[device] = nil }
        let result = Shell.run("/usr/sbin/diskutil", ["unmount", path])
        guard result.succeeded else {
            protected.withLock { $0[device] = path }
            throw DiskError.ejectFailed(result.message)
        }
    }
}
