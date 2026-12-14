import Foundation

/// A build environment belongs to the app, not to an engine checkout, a game or the inspector.
/// Never move a venv: console scripts contain absolute paths. Publish a small pointer only
/// after all imports work. Interrupted or failed installs cannot replace a working selection.
enum BuildPython {
    static var directory: URL { Paths.localSupport.appendingPathComponent("build-python", isDirectory: true) }

    static func selectedBin(in root: URL) -> String? {
        let marker = root.appendingPathComponent("current")
        guard let value = try? String(contentsOf: marker, encoding: .utf8),
              UUID(uuidString: value)?.uuidString == value else { return nil }
        let bin = root.appendingPathComponent(value).appendingPathComponent("bin")
        guard bin.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().appendingPathComponent(value + "/bin").path,
              FileManager.default.isExecutableFile(atPath: bin.appendingPathComponent("python3").path)
        else { return nil }
        return bin.path
    }

    /// Prefer 3.14 for the available arm64 wheels. Do not select Python from a game
    /// directory or a checkout for installing packages.
    static var bases: [String] {
        let versions = ["3.14", "3.13", "3.12", "3.15"]
        var result: [String] = []
        for version in versions {
            let folders = ["/opt/homebrew/bin", "/opt/homebrew/opt/python@\(version)/bin",
                           "/Library/Frameworks/Python.framework/Versions/\(version)/bin", "/usr/local/bin"]
            result += folders.map { $0 + "/python" + version }
        }
        return result + PythonEnv.dirs.map { $0 + "/python3" }
    }

    static let requirements = ["lz4>=4,<5", "capstone>=5,<6", "fonttools>=4,<5", "zbic>=1,<2",
                               "nsz>=5,<6", "backports.zstd; python_version < '3.14'"]

    /// The caller explicitly requested a download. Leave the user's other environments alone.
    static func install(in root: URL = directory, interpreters: [String] = bases) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        guard (try root.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else {
            throw BuildError.message(L.t("Choose a local build environment folder.", "Выберите локальную папку для окружения сборки."))
        }
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw BuildError.message(L.t("Build modules are already being installed.", "Установка модулей сборки уже идёт."))
        }
        if let bin = selectedBin(in: root),
           Sh.ok([bin + "/python3", "-IB", "-c", "import lz4.block, capstone, fontTools, zbic, sys; from nsz import main; import " +
                   "importlib; importlib.import_module('compression.zstd' if sys.version_info >= (3, 14) else 'backports.zstd'); " +
                   "sys.exit(0 if capstone.cs_version()[0] == 5 else 1)"]) {
            return
        }
        let id = UUID().uuidString
        let dest = root.appendingPathComponent(id, isDirectory: true)
        try fm.createDirectory(at: dest, withIntermediateDirectories: false)
        var published = false
        defer { if !published { try? fm.removeItem(at: dest) } }
        let setup = dest.appendingPathComponent("setup", isDirectory: true)
        try fm.createDirectory(at: setup, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: setup) }
        let env = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                   "HOME": setup.path, "TMPDIR": setup.path + "/", "PIP_CONFIG_FILE": "/dev/null",
                   "PYTHONNOUSERSITE": "1", "PYTHONDONTWRITEBYTECODE": "1"]
        let suitable = "import sys, venv, ensurepip, platform; sys.exit(0 if sys.version_info >= (3,12) and platform.machine() == 'arm64' else 1)"
        guard let base = interpreters.first(where: { py in
            fm.isExecutableFile(atPath: py) && Sh.run([py, "-IB", "-c", suitable], env: env, cwd: setup.path) == 0
        }) else {
            throw BuildError.message(L.t("Install Python 3.14 for Apple Silicon and try again. Python 3.12 or later is required.",
                                         "Установите Python 3.14 для Apple Silicon и повторите попытку. Требуется Python 3.12 или новее."))
        }
        guard Sh.run([base, "-IBm", "venv", dest.path], env: env, cwd: setup.path) == 0 else {
            throw BuildError.message(L.t("Could not create an isolated build environment.", "Не удалось создать отдельное окружение сборки."))
        }
        let py = dest.appendingPathComponent("bin/python3").path
        let pip = [py, "-IBm", "pip", "--isolated", "--no-input", "--disable-pip-version-check", "--no-cache-dir",
                   "install", "--index-url", "https://pypi.org/simple", "--timeout", "20", "--retries", "1",
                   "--prefer-binary"]
        guard Sh.run(pip + requirements, env: env, cwd: setup.path) == 0 else {
            throw BuildError.message(L.t("Could not install build modules from PyPI. Check your connection and try Python 3.14.",
                                         "Не удалось установить модули с PyPI. Проверьте соединение и попробуйте Python 3.14."))
        }
        guard PythonEnv.buildRequirements(python: py, engine: setup, env: env, needsNSZ: true) == [],
              Sh.run([py, "-IB", "-c", "from nsz import main; import lz4.block, capstone, fontTools, zbic"], env: env, cwd: setup.path) == 0 else {
            throw BuildError.message(L.t("Build modules failed verification. The previous environment is unchanged.",
                                         "Модули не прошли проверку. Предыдущее окружение сохранено."))
        }
        try Data(id.utf8).write(to: root.appendingPathComponent("current"), options: .atomic)
        published = true
    }
}
