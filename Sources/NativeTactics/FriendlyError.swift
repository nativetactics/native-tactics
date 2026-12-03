import Foundation
import Darwin

/// Translates low-level macOS disk I/O, vanished-destination, permission, and network errors
/// into clear user-facing messages (inspired by fxgl/steamac@98951b1, implemented from scratch).
enum FriendlyError {
    static func describe(_ error: Error) -> String {
        // Preserve already-localized Native Tactics domain errors.
        if error is CloudError ||
           error is CloudAppStore.StoreError ||
           error is SaveTransfer.TransferError ||
           error is LibraryError ||
           error is SecureError {
            return error.localizedDescription
        }

        let ns = error as NSError
        var chain = [ns]
        // Keep actionable causes through Foundation wrappers; bound depth and stop on cycles.
        for _ in 0..<7 {
            guard let next = chain.last?.userInfo[NSUnderlyingErrorKey] as? NSError,
                  !chain.contains(where: { $0 === next }) else { break }
            chain.append(next)
        }

        for candidate in Array(chain.dropFirst()) + [ns] where candidate.domain == NSPOSIXErrorDomain {
            if let code = Int32(exactly: candidate.code), let msg = posixMessage(code) { return msg }
        }
        for candidate in chain {
            if candidate.domain == NSCocoaErrorDomain, let msg = cocoaMessage(candidate.code) { return msg }
            if candidate.domain == NSURLErrorDomain, let msg = urlMessage(candidate.code) { return msg }
        }
        return error.localizedDescription
    }

    private static func posixMessage(_ code: Int32) -> String? {
        switch code {
        case ENOSPC, EDQUOT:
            return L.t("Not enough free disk space. Free up a few gigabytes and try again.",
                       "Недостаточно свободного места на диске. Освободите несколько гигабайт и повторите.")
        case EIO, ENXIO:
            return L.t("Disk read/write error. If the folder is on an external drive or cloud mount, check its connection and try again.",
                       "Ошибка чтения или записи диска. Если папка на внешнем диске или в облаке, проверьте подключение и повторите.")
        case EROFS:
            return L.t("The destination volume is read-only. Choose another folder.",
                       "Диск назначения доступен только для чтения. Выберите другую папку.")
        case ENOENT, ENOTDIR:
            return L.t("The destination folder or file no longer exists (the drive may have been disconnected or the folder moved).",
                       "Папка или файл назначения больше не существуют (возможно, диск отключили или папку переместили).")
        case EACCES, EPERM:
            return L.t("macOS denied access to this folder. Check System Settings → Privacy & Security → Files and Folders.",
                       "macOS запретила доступ к этой папке. Проверьте «Системные настройки → Конфиденциальность и безопасность → Файлы и папки».")
        case ECONNREFUSED, EHOSTUNREACH, ENETUNREACH, ETIMEDOUT, ECONNRESET:
            return L.t("Network connection failed. Check Wi-Fi / local network and try again.",
                       "Ошибка сетевого подключения. Проверьте Wi-Fi или локальную сеть и повторите.")
        default:
            return nil
        }
    }

    private static func cocoaMessage(_ code: Int) -> String? {
        switch code {
        case NSFileWriteOutOfSpaceError:
            return posixMessage(ENOSPC)
        case NSFileWriteVolumeReadOnlyError:
            return posixMessage(EROFS)
        case NSFileNoSuchFileError, NSFileReadNoSuchFileError:
            return posixMessage(ENOENT)
        case NSFileReadNoPermissionError, NSFileWriteNoPermissionError:
            return posixMessage(EACCES)
        default:
            return nil
        }
    }

    private static func urlMessage(_ code: Int) -> String? {
        switch code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed:
            return L.t("No internet connection.", "Нет подключения к интернету.")
        case NSURLErrorTimedOut:
            return L.t("Network request timed out. Try again later.", "Превышено время ожидания сети. Повторите позже.")
        case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorDNSLookupFailed:
            return L.t("Could not reach the server. Check your internet connection.", "Не удалось связаться с сервером. Проверьте подключение к интернету.")
        default:
            return nil
        }
    }
}
