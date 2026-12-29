import CryptoKit
import Foundation

/// A signed engine release is independent of the appcast. Only the publisher can select
/// the upstream revision, the nt-host recipe, and the matching shader translator together.
struct EngineKit: Decodable, Equatable, Sendable {
    let scope: String
    let sequence: Int
    let minimumLauncher: String
    let notes: String
    let upstream: String
    let patchCount: Int
    let patchRecipe: String
    let chain: String
    let upstreamTranslatorSHA256: String
    let translatorSHA256: String
    let archiveBytes: Int
    let archiveSHA256: String
    let inventorySHA256: String

    static let feed = URL(string: "https://nativetactics.github.io/native-tactics/engine/stable.json")!
    static let maxFeedSize = 32 * 1024
    static let maxArchiveSize = 512 * 1024 * 1024
    static let translator = "dm/gfx/tools/dmsh_xlate_bin/dmsh_xlate"
    static let bundled = "bundled"

    var archiveURL: URL {
        URL(string: "https://github.com/nativetactics/native-tactics/releases/download/engine-\(sequence)/engine-\(sequence).zip")!
    }

    enum Failure: LocalizedError, Equatable {
        case noKey, noRelease, network, invalidSignature, invalidManifest, incompatible(String)
        case olderRelease, archive, sources, layer, chain, state, busy, custom, noRollback, changed

        var errorDescription: String? {
            switch self {
            case .noKey:
                return L.t("This launcher has no engine verification key.", "В этой сборке лаунчера нет ключа проверки движка.")
            case .noRelease:
                return L.t("No separate engine release has been published yet.", "Отдельный выпуск движка ещё не опубликован.")
            case .network:
                return L.t("Could not download the engine update.", "Не удалось скачать обновление движка.")
            case .invalidSignature:
                return L.t("The engine release signature is invalid.", "Подпись выпуска движка не прошла проверку.")
            case .invalidManifest:
                return L.t("The engine release description is invalid.", "Описание выпуска движка повреждено.")
            case .incompatible(let version):
                return L.t("Update Native Tactics to \(version) or later first.", "Сначала обновите Native Tactics до \(version) или новее.")
            case .olderRelease:
                return L.t("Outdated or conflicting engine release. Use Roll Back to return to a previous version.",
                           "Выпуск устарел или имеет повторный номер. Чтобы вернуть прежний движок, используйте откат.")
            case .archive:
                return L.t("The engine archive is incomplete or damaged.", "Архив движка неполный или повреждён.")
            case .sources:
                return L.t("The engine sources do not match the approved revision.", "Исходники движка не совпали с проверенной ревизией.")
            case .layer:
                return L.t("The engine patches failed verification.", "Патчи движка не прошли проверку.")
            case .chain:
                return L.t("The shader translator does not match this engine.", "Переводчик шейдеров не соответствует движку.")
            case .state:
                return L.t("The saved engine selection is damaged.", "Сохранённые данные о выборе движка повреждены.")
            case .busy:
                return L.t("The engine is busy with a build or update.", "Движок занят сборкой или обновлением.")
            case .custom:
                return L.t("A custom engine folder is selected. Choose the managed engine to use signed updates.",
                           "Выбрана своя папка движка. Для подписанных обновлений выберите управляемый движок.")
            case .noRollback:
                return L.t("The previous engine is unavailable. The active engine was kept.",
                           "Прежний движок недоступен. Активный движок сохранён.")
            case .changed:
                return L.t("The engine selection changed. Check for updates again.", "Выбран другой движок. Проверьте обновления ещё раз.")
            }
        }
    }

    struct Signed: Equatable, Sendable {
        let kit: EngineKit
        let envelope: Data
        let id: String
    }

    struct Trust: Sendable {
        let publicKey: Data
        let launcherVersion: String

        static var application: Trust {
            let raw = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
            return Trust(publicKey: Data(base64Encoded: raw) ?? Data(), launcherVersion: AppUpdater.currentVersion)
        }

        private struct Envelope: Decodable {
            let payload: Data
            let signature: Data
        }

        func verify(_ data: Data) throws -> Signed {
            guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { throw Failure.noKey }
            guard data.count <= EngineKit.maxFeedSize,
                  let wrapper = try? JSONDecoder().decode(Envelope.self, from: data),
                  key.isValidSignature(wrapper.signature, for: wrapper.payload) else { throw Failure.invalidSignature }
            guard let kit = try? JSONDecoder().decode(EngineKit.self, from: wrapper.payload),
                  kit.scope == "org.nativetactics.engine.stable.v1",
                  (1..<1_000_000_000_000).contains(kit.sequence),
                  (1...EngineKit.maxArchiveSize).contains(kit.archiveBytes),
                  (1...10_000).contains(kit.patchCount),
                  (1...600).contains(kit.notes.count),
                  EngineKit.isHex(kit.upstream, 40), EngineKit.isHex(kit.chain, 12),
                  [kit.patchRecipe, kit.translatorSHA256, kit.upstreamTranslatorSHA256, kit.archiveSHA256,
                   kit.inventorySHA256]
                    .allSatisfy({ EngineKit.isHex($0, 64) }) else { throw Failure.invalidManifest }
            let format = #"^[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}\z"#
            guard kit.minimumLauncher.range(of: format, options: .regularExpression) != nil else { throw Failure.invalidManifest }
            guard launcherVersion.range(of: format, options: .regularExpression) != nil,
                  launcherVersion.compare(kit.minimumLauncher, options: .numeric) != .orderedAscending else {
                throw Failure.incompatible(kit.minimumLauncher)
            }
            return Signed(kit: kit, envelope: data, id: EngineKit.hex(SHA256.hash(data: wrapper.payload)))
        }
    }

    static func isHex(_ value: String, _ count: Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    static func fingerprint(_ url: URL, size: Int? = nil) throws -> String {
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, size == nil || info.fileSize == size else {
            throw Failure.archive
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        // The surrounding task may not drain its pool until the entire engine has been verified.
        while true {
            let more = try autoreleasepool { () throws -> Bool in
                guard let block = try file.read(upToCount: 1 << 20), !block.isEmpty else { return false }
                hash.update(data: block)
                return true
            }
            if !more { break }
        }
        return hex(hash.finalize())
    }

    static func readSmall(_ file: URL) throws -> Data {
        guard let input = try? FileHandle(forReadingFrom: file) else { throw Failure.state }
        defer { try? input.close() }
        guard let bytes = try input.read(upToCount: maxFeedSize + 1), bytes.count <= maxFeedSize else {
            throw Failure.state
        }
        return bytes
    }

    static func checkResponse(_ response: URLResponse, feed: Bool) throws {
        guard let http = response as? HTTPURLResponse, http.url?.scheme == "https",
              let host = http.url?.host?.lowercased(),
              feed ? host == EngineKit.feed.host : (host == "github.com" || host.hasSuffix(".githubusercontent.com")) else {
            throw Failure.network
        }
        if feed && http.statusCode == 404 { throw Failure.noRelease }
        guard http.statusCode == 200 else { throw Failure.network }
    }

    static func fetch(trust: Trust, session: URLSession = .shared) async throws -> Signed {
        guard !trust.publicKey.isEmpty else { throw Failure.noKey }
        let request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        let (temp, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: temp) }
        try checkResponse(response, feed: true)
        return try trust.verify(readSmall(temp))
    }
}
