import Foundation

/// Check the selected engine, not the wizard deployment target. Cross-builds
/// can still be useful, so this is a warning before the lengthy compiler step.
enum EngineTarget {
    static func minimum(in makefile: String) -> OperatingSystemVersion? {
        var target: OperatingSystemVersion?
        for line in makefile.split(separator: "\n") {
            let code = String(line.prefix { $0 != "#" }).trimmingCharacters(in: .whitespacesAndNewlines)
            guard code.range(of: #"^MACOS_MIN\b"#, options: .regularExpression) != nil else { continue }
            let fields = code.components(separatedBy: ":=").map { $0.trimmingCharacters(in: .whitespaces) }
            guard target == nil, fields.count == 2, fields[0] == "MACOS_MIN",
                  fields[1].range(of: #"^[1-9][0-9]{0,2}(\.[0-9]{1,3}){0,2}$"#, options: .regularExpression) != nil else { return nil }
            let parts = fields[1].split(separator: ".")
            let numbers = parts.compactMap { Int($0) }
            guard (1...3).contains(parts.count), numbers.count == parts.count,
                  numbers.allSatisfy({ (0...999).contains($0) }), numbers[0] > 0 else { return nil }
            target = OperatingSystemVersion(majorVersion: numbers[0], minorVersion: numbers.count > 1 ? numbers[1] : 0,
                                          patchVersion: numbers.count > 2 ? numbers[2] : 0)
        }
        return target
    }

    static func unsupported(_ system: OperatingSystemVersion, _ target: OperatingSystemVersion) -> Bool {
        (system.majorVersion, system.minorVersion, system.patchVersion) <
        (target.majorVersion, target.minorVersion, target.patchVersion)
    }

    static func warning(_ root: String, developerDir: String? = nil) -> String? {
        let file = URL(fileURLWithPath: root).appendingPathComponent("dm/mac/min_os.mk")
        guard let source = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        guard let target = minimum(in: source) else {
            return L.t("Check the MACOS_MIN assignment in dm/mac/min_os.mk before compiling shaders.",
                       "Перед сборкой шейдеров проверьте значение MACOS_MIN в dm/mac/min_os.mk.")
        }
        let current = ProcessInfo.processInfo.operatingSystemVersion
        func version(_ v: OperatingSystemVersion) -> String {
            "\(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
        }
        let need = version(target), have = version(current)
        var warnings: [String] = []
        if unsupported(current, target) {
            warnings.append(L.t("Games built with this engine require macOS \(need) or later. This Mac runs \(have).",
                                "Играм, собранным этим движком, нужна macOS \(need) или новее. На этом Mac установлена \(have)."))
        }
        // Check the SDK in the developer directory Builder selected, without
        // changing xcode-select. Deployment patch versions apply to the OS.
        if let developerDir {
            let file = URL(fileURLWithPath: developerDir).appendingPathComponent("Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk/SDKSettings.plist")
            if let data = try? Data(contentsOf: file),
               let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let value = plist["Version"] as? String, let sdk = minimum(in: "MACOS_MIN := " + value),
               (sdk.majorVersion, sdk.minorVersion) < (target.majorVersion, target.minorVersion) {
                warnings.append(L.t("The selected macOS SDK \(value) predates the engine target \(need). Check Xcode before compiling shaders.",
                                    "Выбранный SDK macOS \(value) старее цели движка \(need). Проверьте версию Xcode до сборки шейдеров."))
            }
        }
        return warnings.isEmpty ? nil : warnings.joined(separator: "\n")
    }
}
