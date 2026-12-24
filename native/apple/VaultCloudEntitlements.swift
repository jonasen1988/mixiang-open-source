import Foundation
import Security
#if os(iOS)
import MachO
#endif

/// Inspect the entitlements of this running app without consulting the Apple
/// account. A signed capability and the availability of iCloud are distinct.
enum VaultCloudEntitlements {
    static let containerID: String = {
        let containers = Bundle.main.object(forInfoDictionaryKey: "NSUbiquitousContainers") as? [String: Any]
        return containers?.keys.sorted().first ?? "iCloud." + (Bundle.main.bundleIdentifier ?? "")
    }()

    static let capabilities: [String: Bool] = {
        let services = values(for: "com.apple.developer.icloud-services")
        return [
            "cloudKit": services.contains("CloudKit") &&
                values(for: "com.apple.developer.icloud-container-identifiers").contains(containerID),
            "documents": services.contains("CloudDocuments") &&
                values(for: "com.apple.developer.ubiquity-container-identifiers").contains(containerID)
        ]
    }()

    private static func values(for key: String) -> [String] {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              let values = SecTaskCopyValueForEntitlement(task, key as CFString, nil) as? [String] else { return [] }
        return values
        #else
        return signature[key] as? [String] ?? []
        #endif
    }

    #if os(iOS)
    // SecTask's entitlement API is macOS-only. Read the entitlement slot of
    // the executable whose code signature iOS already validated on launch.
    // Provisioning profiles can allow more than the binary actually requested.
    private static let signature: [String: Any] = {
        guard let url = Bundle.main.executableURL,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let runtimeHeader = _dyld_get_image_header(0) else { return [:] }
        func word(_ offset: Int, big: Bool = false) -> UInt32? {
            guard offset >= 0, offset <= data.count - 4 else { return nil }
            return data.withUnsafeBytes {
                let value = $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                return big ? UInt32(bigEndian: value) : UInt32(littleEndian: value)
            }
        }
        var base = 0
        let magic = word(0, big: true)
        if magic == FAT_MAGIC || magic == FAT_MAGIC_64 {
            let fat64 = magic == FAT_MAGIC_64
            guard let count = word(4, big: true), count <= 32 else { return [:] }
            var selected: Int?
            for index in 0..<Int(count) {
                let entry = 8 + index * (fat64 ? 32 : 20)
                guard word(entry, big: true) == UInt32(bitPattern: runtimeHeader.pointee.cputype),
                      word(entry + 4, big: true).map({ $0 & 0x00ff_ffff }) ==
                        UInt32(bitPattern: runtimeHeader.pointee.cpusubtype) & 0x00ff_ffff,
                      let lower = word(entry + (fat64 ? 12 : 8), big: true),
                      !fat64 || word(entry + 8, big: true) == 0 else { continue }
                selected = Int(lower)
                break
            }
            guard let selected = selected else { return [:] }
            base = selected
        }
        guard word(base) == MH_MAGIC_64, let commands = word(base + 16), commands <= 4096 else { return [:] }
        var cursor = base + MemoryLayout<mach_header_64>.size
        for _ in 0..<Int(commands) {
            guard let command = word(cursor), let length = word(cursor + 4), length >= 8 else { return [:] }
            if command == LC_CODE_SIGNATURE {
                guard length >= 16, let offset = word(cursor + 8), let size = word(cursor + 12) else { return [:] }
                let start = base + Int(offset), end = start + Int(size)
                guard end <= data.count, word(start, big: true) == 0xfade0cc0,
                      let slots = word(start + 8, big: true), slots <= 64,
                      start + 12 + Int(slots) * 8 <= end else { return [:] }
                for index in 0..<Int(slots) {
                    let entry = start + 12 + index * 8
                    guard word(entry, big: true) == 5, let relative = word(entry + 4, big: true) else { continue }
                    let blob = start + Int(relative)
                    guard blob + 8 <= end, word(blob, big: true) == 0xfade7171,
                          let size = word(blob + 4, big: true), size >= 8, blob + Int(size) <= end else { return [:] }
                    let xml = data.subdata(in: (blob + 8)..<(blob + Int(size)))
                    return (try? PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any]) ?? [:]
                }
                return [:]
            }
            cursor += Int(length)
        }
        return [:]
    }()
    #endif
}
