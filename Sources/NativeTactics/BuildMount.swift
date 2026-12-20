import Foundation

/// Capture a mounted destination before a long build. An ordinary directory left
/// under /Volumes after disconnection must never substitute for the chosen drive.
struct BuildMount {
    struct Identity: Equatable {
        let volume: NSObject
        let uuid: String?
    }

    private let root: URL
    private let expected: Identity
    private let lookup: (URL) -> Identity?

    static func mounted(_ root: URL) -> Identity? {
        // Fresh URL on every read so resource values cannot be reused after a remount.
        let url = URL(fileURLWithPath: root.path, isDirectory: true)
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isVolumeKey,
                                                               .volumeIdentifierKey, .volumeUUIDStringKey]),
              values.isDirectory == true, values.isVolume == true,
              let id = values.volumeIdentifier as? NSObject else { return nil }
        return Identity(volume: id, uuid: values.volumeUUIDString)
    }

    private static var unavailable: BuildError {
        .message(L.build("The selected drive is missing or has changed. Reconnect it or choose another folder.",
                         "Выбранный диск отключён или заменён. Подключите его снова или выберите другую папку."))
    }

    static func capture(_ directory: URL,
                        lookup: @escaping (URL) -> Identity? = mounted) throws -> BuildMount? {
        let parts = directory.standardizedFileURL.pathComponents
        guard parts.count > 1, parts[1].caseInsensitiveCompare("Volumes") == .orderedSame else { return nil }
        guard parts.count > 2 else { throw unavailable }
        let root = URL(fileURLWithPath: "/Volumes", isDirectory: true)
            .appendingPathComponent(parts[2], isDirectory: true)
        guard let expected = lookup(root) else { throw unavailable }
        return BuildMount(root: root, expected: expected, lookup: lookup)
    }

    func recheck() throws {
        guard lookup(root) == expected else { throw Self.unavailable }
    }
}
