import Foundation
import CryptoKit
import Darwin

enum Stage4Tests {
    private static func diagnostics(tmp: URL, check: (String, Bool) -> Void) {
        let cmd = Builder.commandForLog(["make", "-C", "folder name", "O'Neil", "a$b", "", "a;b"])
        check("Build log keeps argument boundaries and embedded quotes",
              cmd == #"make -C 'folder name' 'O'\''Neil' 'a$b' '' 'a;b'"#)
        var digestReads = 0
        func readDigest() -> String? { digestReads += 1; return "old" }
        let rc = FastHostUpdater.profileIssue(exit: 23, expected: "old", generated: readDigest())
        let missing = FastHostUpdater.profileIssue(exit: 0, expected: "old", generated: nil)
        let mismatch = FastHostUpdater.profileIssue(exit: 0, expected: "old", generated: "new")
        check("Fast update reports make failure without inspecting a stale profile",
              rc?.contains("23") == true && rc?.contains("game_profile.h") == true && digestReads == 0)
        check("Fast update distinguishes absent and different profiles",
              missing?.contains("game_profile.h") == true && mismatch != nil && missing != mismatch && missing != rc)
        check("Fast update accepts matching generated profile",
              FastHostUpdater.profileIssue(exit: 0, expected: "old", generated: readDigest()) == nil && digestReads == 1)

        // A descendant keeps stdout open. The primary command has already failed.
        let release = tmp.appendingPathComponent("finish-output-holder")
        let script = """
        (
            n=0
            while [ ! -f "$1" ] && [ "$n" -lt 50 ]; do
                /bin/sleep 0.1
                n=$((n + 1))
            done
            [ -f "$1" ] || printf 'unexpected-timeout'
        ) &
        printf 'profile\\nfinal detail' >&2
        exit 23
        """
        var lines: [String] = []
        let status = Sh.run(["/bin/sh", "-c", script, "output-probe", release.path]) { lines.append($0) }
        try? Data().write(to: release)
        check("Build helper drains the failing command without waiting for its descendant",
              status == 23 && lines == ["profile", "final detail"])

        let staging = tmp.appendingPathComponent("Synthetic game.app").path
        let identity = "Synthetic Signing Identity"
        let process = Process()
        do {
            try SigningDiagnostics.check(process, staging: staging, identity: identity) {
                guard let out = process.standardError as? FileHandle else { return 66 }
                try out.write(contentsOf: Data(repeating: 65, count: 1024 * 1024))
                try out.write(contentsOf: Data("incomplete\n\(staging) \(identity) seal invalid\n".utf8))
                return 23
            }
            check("Signing failure is reported", false)
        } catch {
            let text = error.localizedDescription
            check("Signing error includes the exit code and a bounded reason",
                  text.contains("codesign") && text.contains("23") && text.contains("seal invalid") && text.count < 1200)
            check("Signing error omits personal paths, identity and partial lines",
                  !text.contains("incomplete") && !text.contains("Synthetic") && !text.contains(staging))
        }
        do {
            try SigningDiagnostics.check(Process(), staging: staging, identity: nil) {
                throw BuildError.message(staging + " could not start")
            }
            check("Signing launch failure is reported", false)
        } catch {
            let text = error.localizedDescription
            check("Signing launch failure names the tool and preserves the cause",
                  text.contains("codesign") && text.contains("could not start") && !text.contains("Synthetic"))
        }
        do {
            try SigningDiagnostics.check(Process(), staging: staging, identity: nil) { 0 }
            check("Successful signing needs no output", true)
        } catch { check("Successful signing needs no output", false) }
    }

    static func run(tmp: URL, check: (String, Bool) -> Void) {
        diagnostics(tmp: tmp, check: check)
        let fm = FileManager.default, id = "010067300059A000", uid = String(repeating: "a", count: 32)
        func save(_ text: String) -> Data { try! CloudSync.json(["myElements": [["myNamespace": "Synthetic", "myData": ["value": text]]]]) }
        let savedEnvKeys = [
            "NATIVETACTICS_SUPPORT", "SWITCHTOMAC_SUPPORT",
            "NATIVETACTICS_CLOUD_DIR", "SWITCHTOMAC_CLOUD_DIR",
            "NATIVETACTICS_CLOUDSTORAGE_DIR", "SWITCHTOMAC_CLOUDSTORAGE_DIR",
            "NATIVETACTICS_TEST_RUNNING_GAME", "SWITCHTOMAC_TEST_RUNNING_GAME",
            "NATIVETACTICS_TEST_FAIL_AFTER_STAGE", "SWITCHTOMAC_TEST_FAIL_AFTER_STAGE",
            "NATIVETACTICS_TEST_EXIT_AFTER_STAGE", "SWITCHTOMAC_TEST_EXIT_AFTER_STAGE",
            "NATIVETACTICS_TEST_FORCE_RENAME_FALLBACK", "SWITCHTOMAC_TEST_FORCE_RENAME_FALLBACK",
            "NATIVETACTICS_TEST_FAIL_SECOND_RENAME", "SWITCHTOMAC_TEST_FAIL_SECOND_RENAME",
            "NATIVETACTICS_TEST_FAIL_POST_SWAP_VERIFY", "SWITCHTOMAC_TEST_FAIL_POST_SWAP_VERIFY",
            "NATIVETACTICS_TEST_FAIL_DISPLACED_VERIFY", "NATIVETACTICS_TEST_NO_RENAME_EXCL",
            "NATIVETACTICS_TEST_SIMULATE_CONCURRENT_ROLLBACK_SWAP",
            "NATIVETACTICS_TEST_SIMULATE_CONCURRENT_EDIT", "NATIVETACTICS_TEST_SIMULATE_MID_SWAP_EDIT",
            "NATIVETACTICS_TEST_KEYCHAIN", "SWITCHTOMAC_TEST_KEYCHAIN",
        ]
        let savedEnv = Dictionary(uniqueKeysWithValues: savedEnvKeys.map { ($0, ProcessInfo.processInfo.environment[$0]) })
        for k in savedEnvKeys where k != "NATIVETACTICS_CLOUD_DIR" && k != "NATIVETACTICS_SUPPORT" { unsetenv(k) }
        defer {
            for (k, v) in savedEnv {
                if let v { setenv(k, v, 1) } else { unsetenv(k) }
            }
        }
        do {
            let encrypted = tmp.appendingPathComponent("sealed/test.keys.enc"), data = Data("synthetic-private-test".utf8)
            try SecureStore.store(data, at: encrypted)
            check("secure AES-GCM round trip", try SecureStore.read(encrypted) == data)
            check("secure ciphertext differs", try Data(contentsOf: encrypted) != data)
            let plainTarget = tmp.appendingPathComponent("plain-target.keys"), falseEncrypted = tmp.appendingPathComponent("false.keys.enc")
            try SecureStore.atomic(data, to: plainTarget); try fm.createSymbolicLink(at: falseEncrypted, withDestinationURL: plainTarget)
            check("secure encrypted suffix cannot bypass authentication via symlink", (try? SecureStore.read(falseEncrypted)) == nil)
            var clearPath = ""
            try SecureStore.withPlaintext([encrypted.path]) { plain in
                clearPath = plain[0]
                check("secure scope plaintext + 0600", try Data(contentsOf: URL(fileURLWithPath: clearPath)) == data && (fm.attributesOfItem(atPath: clearPath)[.posixPermissions] as? Int) == 0o600)
            }
            check("secure scoped temp removed", !fm.fileExists(atPath: clearPath))
            var tampered = try Data(contentsOf: encrypted); tampered[tampered.count-1] ^= 1
            try SecureStore.atomic(tampered, to: encrypted)
            check("secure GCM tamper rejected", (try? SecureStore.read(encrypted)) == nil)
            let wrong = try AES.GCM.seal(data, using: SymmetricKey(size: .bits256), authenticating: SecureStore.header)
            try SecureStore.atomic(SecureStore.header + wrong.combined!, to: encrypted)
            check("secure wrong key rejected", (try? SecureStore.read(encrypted)) == nil)
            // Independent sandbox for migration, with structurally valid synthetic keys and firmware.
            let migration = tmp.appendingPathComponent("migration"); setenv("NATIVETACTICS_SUPPORT", migration.path, 1)
            let text = "header_key = " + String(repeating: "01", count: 32) + "\nmaster_key_00 = " + String(repeating: "02", count: 16) + "\ntitlekek_00 = " + String(repeating: "03", count: 16) + "\nkey_area_key_application_00 = " + String(repeating: "04", count: 16) + "\n"
            let legacy = Paths.sub("keys").appendingPathComponent("prod.keys")
            try SecureStore.atomic(Data(text.utf8), to: legacy)
            try SecureStore.atomic(Data([7,8,9]), to: Paths.sub("firmware").appendingPathComponent("a.nca"))
            var setup = SetupState(); setup.keysFingerprint = Setup.fingerprint(legacy.path); setup.firmwareVersion = "synthetic"; setup.firmwareFiles = ["a.nca":3]; Setup.save(setup)
            try SecureStore.atomic(Data("synthetic-title-data".utf8), to: Paths.sub("keys").appendingPathComponent("title.keys"))
            SecureStore.launch()
            let rollback = try fm.contentsOfDirectory(at: Paths.support, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("keys.migrating-") }
            check("secure migration verified before plaintext moved", !fm.fileExists(atPath: legacy.path) && Setup.keysProblem() == nil && Setup.firmwareProblem() == nil && rollback.count == 1)
            let titleSource = tmp.appendingPathComponent("chosen-title.keys")
            let titleData = Data("synthetic-title-data".utf8)
            try SecureStore.atomic(titleData, to: titleSource)
            func waitUntil(_ condition: () -> Bool) -> Bool {
                let deadline = Date().addingTimeInterval(10)
                while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
                return condition()
            }
            let model = WizardModel()
            var setupReady = false
            model.accepted = true
            model.revalidate { setupReady = true }
            _ = waitUntil { setupReady && model.keysPath == Setup.keysPath }
            model.setTitleKeys(titleSource.path)
            _ = waitUntil { !model.busy && model.titleKeysPath == Setup.titleKeysPath }
            check("secure Keys UI encrypts title.keys", try SecureStore.read(URL(fileURLWithPath: Setup.titleKeysPath)) == titleData && Data(contentsOf: URL(fileURLWithPath: Setup.titleKeysPath)).starts(with: SecureStore.header))
            check("secure model paths point to encrypted copies", model.keysPath == Setup.keysPath && model.titleKeysPath == Setup.titleKeysPath && model.keys?.ok == true)
            let stored = URL(fileURLWithPath: Setup.keysPath)
            check("secure Keys.parse uses decrypted scope", Keys.parse(stored.path).ok)
            var report = Keys.parse(stored.path); Keys.verify(&report, against: nil)
            check("secure Keys.verify accepts encrypted report", report.ok)
            check("secure rollback root is 0700", try fm.attributesOfItem(atPath: rollback[0].path)[.posixPermissions] as? Int == 0o700)
            SecureStore.launch()
            check("secure same-process launch retains rollback", fm.fileExists(atPath: rollback[0].path))
            let titleURL = URL(fileURLWithPath: Setup.titleKeysPath), titleCipher = try Data(contentsOf: titleURL)
            var corruptTitle = titleCipher; corruptTitle[corruptTitle.count - 1] ^= 1
            try SecureStore.atomic(corruptTitle, to: titleURL)
            SecureStore.launch(invocation: "later-invalid-title")
            check("secure rollback retained if title authentication fails", fm.fileExists(atPath: rollback[0].path))
            try SecureStore.atomic(titleCipher, to: titleURL)
            SecureStore.launch(invocation: "next-verified-launch")
            check("secure rollback removed on next validated launch", rollback.allSatisfy { !fm.fileExists(atPath: $0.path) })
            let mixed = Setup.firmwareDir.appendingPathComponent("b.nca")
            try SecureStore.atomic(Data([4,5,6]), to: mixed)
            try SecureStore.withPlaintext([Setup.firmwareDir.path]) { paths in
                check("secure mixed firmware materializes both inputs", fm.fileExists(atPath: paths[0] + "/a.nca") && fm.fileExists(atPath: paths[0] + "/b.nca"))
            }
            try fm.removeItem(at: mixed)
            // Exercise the actual build subprocess, intentionally returning a failure after consuming inputs.
            let engineDir = tmp.appendingPathComponent("fake-engine"), marker = tmp.appendingPathComponent("build-input-paths")
            let script = """
            #!/bin/sh
            test -f "$1" && test -f "$2/a.nca" && test ! -e "$2/a.nca.enc" && test -f "$NT_TEST_TITLE" || exit 90
            test "$(stat -f %Lp "$1")" = 600 && test "$(stat -f %Lp "$2/a.nca")" = 600 && test "$(stat -f %Lp "$2")" = 700 || exit 91
            printf '%s\n' "$1" "$2" "$NT_TEST_TITLE" > '\(marker.path)'
            printf '%s' 'synthetic-engine-output'
            exit 17
            """
            try SecureStore.atomic(Data(script.utf8), to: engineDir.appendingPathComponent("probe.sh"))
            let manifest: [String: Any] = ["id":"secure-probe", "name":"Probe", "default_path":engineDir.path, "check_file":"probe.sh", "command":["/bin/sh", "{engine}/probe.sh"], "options":["keys":["{keys}"], "firmware":["{firmware}"], "out":["{out}"]], "titles":[], "title_keys_env":"NT_TEST_TITLE"]
            let engine = try JSONDecoder().decode(EngineManifest.self, from: CloudSync.json(manifest))
            let request = BuildRequest(keys: Setup.keysPath, titleKeys: Setup.titleKeysPath, firmware: Setup.firmwareDir.path, base: "synthetic", outDir: tmp.appendingPathComponent("build-output").path, appName: "Probe", work: tmp.appendingPathComponent("build-work").path, compat: .experimental(engine))
            var preflight = request; preflight.keys = ""
            let early = Builder()
            var earlyLines: [String] = []
            let earlyResult = early.run(preflight) { line, _ in earlyLines.append(line) }
            let earlyLog = early.lastLogURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            check("build log preserves preflight failure before invoking an engine",
                  earlyResult == 2 && !fm.fileExists(atPath: marker.path)
                  && earlyLines.last?.contains("prod.keys") == true && earlyLog == earlyLines.joined(separator: "\n") + "\n")
            let builder = Builder()
            var buildLines: [String] = []
            let buildResult = builder.run(request) { line, _ in buildLines.append(line) }
            let buildLog = builder.lastLogURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            check("build log preserves the final engine fragment and wrapper failure",
                  buildLines.suffix(2).first == "synthetic-engine-output" && buildLines.last?.contains("17)") == true
                  && buildLog == buildLines.joined(separator: "\n") + "\n")
            check("build attempts keep independent log files",
                  early.lastLogURL != nil && builder.lastLogURL != nil && early.lastLogURL != builder.lastLogURL)
            check("secure build consumes decrypted keys title and firmware", buildResult == 17 && fm.fileExists(atPath: marker.path))
            let consumed = try String(contentsOf: marker).split(separator: "\n").map(String.init)
            check("secure build failure cleans decrypted inputs", consumed.count == 3 && consumed.allSatisfy { !fm.fileExists(atPath: $0) })
            do {
                let pipeTest = tmp.appendingPathComponent("cancel-build-pipe")
                try fm.createDirectory(at: pipeTest, withIntermediateDirectories: true)
                let exitEngine = pipeTest.appendingPathComponent("exit-engine")
                let releaseHelper = pipeTest.appendingPathComponent("release-helper")
                let statusFile = pipeTest.appendingPathComponent("status")
                let stagingFile = pipeTest.appendingPathComponent("staging-path")
                let inheritedPipe = """
                #!/bin/sh
                wait_for() {
                    ticks=0
                    while [ ! -f "$1" ] && [ "$ticks" -lt 100 ]; do
                        /bin/sleep 0.1
                        ticks=$((ticks + 1))
                    done
                }
                /bin/mkdir -p "$3" || exit 92
                wait_for '\(releaseHelper.path)' &
                printf '%s' terminal-fragment
                printf '%s' "$3" > '\(stagingFile.path)'
                wait_for '\(exitEngine.path)'
                exit 0
                """
                try SecureStore.atomic(Data(inheritedPipe.utf8), to: engineDir.appendingPathComponent("probe.sh"))
                let cancelledBuild = Builder()
                let finished = DispatchSemaphore(value: 0)
                DispatchQueue.global().async {
                    let status = cancelledBuild.run(request) { _, _ in }
                    try? String(status).write(to: statusFile, atomically: true, encoding: .utf8)
                    finished.signal()
                }
                let started = waitUntil { cancelledBuild.process != nil && fm.fileExists(atPath: stagingFile.path) }
                try SecureStore.atomic(Data(), to: exitEngine)
                let engineExited = started && waitUntil { cancelledBuild.process == nil }
                cancelledBuild.cancel()
                let prompt = finished.wait(timeout: .now() + 2) == .success
                try SecureStore.atomic(Data(), to: releaseHelper)
                if !prompt { _ = finished.wait(timeout: .now() + 2) }
                let status = try? String(contentsOf: statusFile, encoding: .utf8)
                let staging = try? String(contentsOf: stagingFile, encoding: .utf8)
                let log = cancelledBuild.lastLogURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
                check("build cancellation frees the wizard while a helper still owns its pipe",
                      engineExited && prompt && status == "15"
                      && log?.hasSuffix("terminal-fragment\n" + L.t("Cancelled", "Отменено") + "\n") == true
                      && staging.map { !$0.isEmpty && !fm.fileExists(atPath: $0) } == true && !fm.fileExists(atPath: request.outApp))
            }
            // A failed driver can leave an idle child holding the output pipe.
            // Save its unterminated final line and propagate the original exit status.
            do {
                let fixture = tmp.appendingPathComponent("failed-engine-pipe")
                try fm.createDirectory(at: fixture, withIntermediateDirectories: true)
                let release = fixture.appendingPathComponent("release")
                let statusFile = fixture.appendingPathComponent("status")
                let script = """
                #!/bin/sh
                (
                    ticks=0
                    while [ ! -f '\(release.path)' ] && [ "$ticks" -lt 100 ]; do
                        /bin/sleep 0.1
                        ticks=$((ticks + 1))
                    done
                ) &
                printf '%s' engine-final-error
                exit 23
                """
                try SecureStore.atomic(Data(script.utf8), to: engineDir.appendingPathComponent("probe.sh"))
                let failed = Builder()
                let finished = DispatchSemaphore(value: 0)
                DispatchQueue.global().async {
                    let code = failed.run(request) { _, _ in }
                    try? String(code).write(to: statusFile, atomically: true, encoding: .utf8)
                    finished.signal()
                }
                let prompt = finished.wait(timeout: .now() + 3) == .success
                try SecureStore.atomic(Data(), to: release)
                if !prompt { _ = finished.wait(timeout: .now() + 2) }
                let code = try? String(contentsOf: statusFile, encoding: .utf8)
                let log = failed.lastLogURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
                check("failed build returns its original status despite an inherited pipe",
                      prompt && code == "23" && log?.contains("engine-final-error\n") == true
                      && !fm.fileExists(atPath: request.outApp))
            }
            // The first regression cancels after the driver exits. Here the driver is still preparing shaders.
            // Its helper has inherited stdout and can only exit through TERM or a bounded failure timeout.
            do {
                let shaderTest = engineDir.appendingPathComponent("cancel-shader-test")
                try fm.createDirectory(at: shaderTest, withIntermediateDirectories: true)
                let startedFile = shaderTest.appendingPathComponent("started")
                let readyFile = shaderTest.appendingPathComponent("ready")
                let helperStopped = shaderTest.appendingPathComponent("helper-stopped")
                let helperExpired = shaderTest.appendingPathComponent("helper-expired")
                let statusFile = shaderTest.appendingPathComponent("status")
                let script = """
                #!/bin/sh
                fixture="$(/usr/bin/dirname "$0")/cancel-shader-test"
                /bin/mkdir -p "$3" "$3.partial" || exit 92
                printf '%s\\n' '{"ev":"stage","k":3,"n":5,"name":"Mac shaders"}'
                (
                    trap 'echo stopped > "$fixture/helper-stopped"; exit 0' TERM
                    printf '%s\\n' helper-ready
                    printf '%s' terminal-fragment
                    echo ready > "$fixture/ready"
                    ticks=0
                    while [ "$ticks" -lt 50 ]; do
                        /bin/sleep 0.1
                        ticks=$((ticks + 1))
                    done
                    echo expired > "$fixture/helper-expired"
                ) 2>"$fixture/helper.stderr" &
                printf '%s\\n%s\\n' "$!" "$3" > "$fixture/started"
                wait
                """
                try SecureStore.atomic(Data(script.utf8), to: engineDir.appendingPathComponent("probe.sh"))
                let cancelledBuild = Builder()
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.global().async {
                    let status = cancelledBuild.run(request) { _, _ in }
                    try? String(status).write(to: statusFile, atomically: true, encoding: .utf8)
                    done.signal()
                }
                let ready = waitUntil {
                    cancelledBuild.process != nil && fm.fileExists(atPath: readyFile.path) &&
                        ((try? String(contentsOf: startedFile, encoding: .utf8))?.split(separator: "\n").count == 2)
                }
                let data = (try? String(contentsOf: startedFile, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
                let helper = data.first.flatMap { Int32($0) } ?? 0
                let leader = cancelledBuild.process?.processIdentifier ?? 0
                let isolated = leader > 1 && helper > 1 && getpgid(leader) == leader && getpgid(helper) == leader && getpgrp() != leader
                cancelledBuild.cancel()
                let prompt = done.wait(timeout: .now() + 2) == .success
                // Signal zero only queries the process, never sends a signal.
                let terminated = waitUntil {
                    fm.fileExists(atPath: helperStopped.path) && helper > 1 && kill(helper, 0) < 0 && errno == ESRCH
                }
                let status = try? String(contentsOf: statusFile, encoding: .utf8)
                let log = cancelledBuild.lastLogURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
                check("cancel during shader work terminates the child holding stdout",
                      ready && isolated && prompt && terminated && !fm.fileExists(atPath: helperExpired.path) && status == "15"
                      && log?.contains("Mac shaders") == true && log?.hasSuffix("helper-ready\nterminal-fragment\n" + L.t("Cancelled", "Отменено") + "\n") == true
                      && data.count == 2 && !fm.fileExists(atPath: data[1]) && !fm.fileExists(atPath: data[1] + ".partial")
                      && !fm.fileExists(atPath: request.outApp))
                let retryScript = """
                #!/bin/sh
                /bin/mkdir -p "$3" || exit 92
                printf '%s' retried > "$3/retry" || exit 93
                printf '%s' retry-completed
                """
                try SecureStore.atomic(Data(retryScript.utf8), to: engineDir.appendingPathComponent("probe.sh"))
                let retry = Builder()
                let result = retry.run(request) { _, _ in }
                let output = try? String(contentsOfFile: request.outApp + "/retry", encoding: .utf8)
                check("shader build retries successfully after cancellation",
                      result == 0 && output == "retried" && retry.lastLogURL != nil && retry.lastLogURL != cancelledBuild.lastLogURL)
            }
            do {
                var finalizingRequest = request
                finalizingRequest.titleID = "010000000000AAAA"
                try SecureStore.atomic(Data("{}".utf8), to: Achievements.userRulesURL(finalizingRequest.titleID))
                let existingApp = URL(fileURLWithPath: finalizingRequest.outApp)
                try fm.createDirectory(at: existingApp, withIntermediateDirectories: true)
                let marker = existingApp.appendingPathComponent("._keep-existing-app")
                let stagingRecord = tmp.appendingPathComponent("cancel-finalization-staging")
                try Data().write(to: marker)
                let createStaging = """
                #!/bin/sh
                /bin/mkdir -p "$3/Contents" "$3.partial" || exit 92
                printf '%s' "$3" > '\(stagingRecord.path)' || exit 93
                /usr/bin/touch "$3/Contents/._test"
                """
                try SecureStore.atomic(Data(createStaging.utf8), to: engineDir.appendingPathComponent("probe.sh"))
                let finalizingBuild = Builder()
                let phase = L.t("Finalizing the app", "Завершение сборки приложения")
                var finalizationLines: [String] = []
                let result = finalizingBuild.run(finalizingRequest) { line, _ in
                    finalizationLines.append(line)
                    if line == phase { finalizingBuild.cancel() }
                }
                let staging = try String(contentsOf: stagingRecord, encoding: .utf8)
                check("build cancellation during finalization preserves the existing app and drops staging",
                      result == 15 && finalizationLines.suffix(2).elementsEqual([phase, L.t("Cancelled", "Отменено")])
                      && staging.hasSuffix(".building.app") && !fm.fileExists(atPath: staging)
                      && !fm.fileExists(atPath: staging + ".partial")
                      && fm.fileExists(atPath: marker.path))
            }
            check("secure missing item deleted", SecureStore.deleteKey())
            check("secure missing key reports choose again", Setup.keysProblem() != nil && fm.fileExists(atPath: stored.path))
            check("secure missing key never regenerated", (try? SecureStore.key(create: true)) == nil)
            Setup.reset()
            check("secure reset removes encrypted files", !fm.fileExists(atPath: stored.path))

            let cloud = tmp.appendingPathComponent("cloud"), a = tmp.appendingPathComponent("mac-A"), b = tmp.appendingPathComponent("mac-B")
            try SecureStore.privateDir(cloud); setenv("NATIVETACTICS_CLOUD_DIR", cloud.path, 1); setenv("NATIVETACTICS_SUPPORT", a.path, 1)
            check("cloud opt-in off by default", !CloudSync.status().enabled)
            let good = "saves/\(id)/profile/save/\(uid)/user/ok.SAVE"
            check("cloud legitimate save allowlist", CloudGate.allowed(good) && CloudGate.allowed("saves/\(id)/profile/account.uid"))
            for bad in ["saves/\(id)/profile/save/\(uid)/user/PROD.KEYS.SAVE", "saves/\(id)/profile/romfs/a.SAVE", "saves/\(id)/profile/exefs/a.SAVE", "x.NSZ", "x.XCZ", "x.NCA", "prod.keys", "title.keys", "foo.keys", "firmware/a.nca", "game.nsp", "game.xci", "a.enc", "../library.json", "saves/\(id)/profile/keys/ok.SAVE", "saves/\(id)/profile/save/\(uid).work/user/ok.SAVE"] {
                check("cloud blocks name " + bad, !CloudGate.allowed(bad))
            }
            check("cloud disguised key content rejected", !CloudGate.sniff(Data(("header_key = " + String(repeating: "00", count: 32)).utf8)))
            let target = a.appendingPathComponent("games/\(id)/profile/save/\(uid)/user/ok.SAVE")
            try SecureStore.atomic(save("version-one"), to: target)
            let symlink = target.deletingLastPathComponent().appendingPathComponent("link.SAVE")
            try fm.createSymbolicLink(at: symlink, withDestinationURL: encrypted)
            check("cloud symlink to keys rejected", (try? CloudGate.read(symlink)) == nil)
            try fm.removeItem(at: symlink)
            let hardlink = target.deletingLastPathComponent().appendingPathComponent("hard.SAVE")
            try fm.linkItem(at: target, to: hardlink)
            check("cloud hardlinked source rejected", (try? CloudGate.read(hardlink)) == nil)
            try fm.removeItem(at: hardlink)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
            check("cloud executable SAVE rejected", (try? CloudGate.read(target)) == nil)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            check("cloud renamed binary payload rejected", !CloudGate.payload(Data([0xcf,0xfa,0xed,0xfe]), relative: good))
            check("cloud renamed NCA/NSP payload rejected", !CloudGate.payload(Data("PFS0".utf8), relative: good) && !CloudGate.payload(Data(repeating: 0xa1, count: 4096), relative: good))
            check("cloud oversized account payload rejected", !CloudGate.payload(Data(repeating: 0, count: 32), relative: "saves/\(id)/profile/account.uid"))
            try SecureStore.atomic(Data(repeating: 1, count: 16), to: a.appendingPathComponent("games/\(id)/profile/account.uid"))
            try LibraryIndex.save([LibraryEntry(path: "/Users/foreign/Downloads/Game.app", title: "Game", bundleID: "local.nativetactics.game.demo", titleID: id, lastPlayed: Date(timeIntervalSince1970: 100), hidden: true)])
            let state: [String:Any] = ["schema":1,"titleId":id,"unlocked":["first":"2020-01-01T00:00:00Z"],"progress":["step":["current":2,"target":10]]]
            try SecureStore.atomic(CloudSync.json(state), to: Achievements.stateURL(id))
            try CloudSync.sync(direction: "push", explicit: true)
            check("cloud portable library excludes foreign absolute path", !(try String(contentsOf: cloud.appendingPathComponent("library.json"))).contains("/Users/foreign"))
            setenv("NATIVETACTICS_SUPPORT", b.path, 1); try CloudSync.sync(direction: "pull", explicit: true)
            let pulled = b.appendingPathComponent("games/\(id)/profile/save/\(uid)/user/ok.SAVE")
            check("cloud A push B pull byte equal", try Data(contentsOf: target) == Data(contentsOf: pulled))
            check("cloud library union and hidden conservative", try LibraryIndex.load().count == 1 && LibraryIndex.load()[0].hidden)
            try SecureStore.atomic(save("version-two"), to: pulled)
            let newerState: [String:Any] = ["schema":1,"titleId":id,"unlocked":["first":"2021-01-01T00:00:00Z","second":"2022-01-01T00:00:00Z"],"progress":["step":["current":6,"target":10]]]
            try SecureStore.atomic(CloudSync.json(newerState), to: Achievements.stateURL(id)); try CloudSync.sync(direction: "push", explicit: true)
            setenv("NATIVETACTICS_SUPPORT", a.path, 1); try CloudSync.sync(direction: "pull", explicit: true)
            check("cloud B edit push A pull byte equal", try Data(contentsOf: target) == Data(contentsOf: pulled))
            let merged = try Achievements.state(id)
            check("cloud achievements additive earliest date and max progress", (merged["unlocked"] as? [String:String])?.count == 2 && (merged["unlocked"] as? [String:String])?["first"] == "2020-01-01T00:00:00Z" && ((merged["progress"] as? [String:[String:Int]])?["step"]?["current"]) == 6)
            // Divergent full sets: each contains a unique file and a competing shared file.
            try SecureStore.atomic(save("local-newest"), to: target)
            let uniqueA = target.deletingLastPathComponent().appendingPathComponent("A.SAVE"); try SecureStore.atomic(save("A-only"), to: uniqueA)
            setenv("NATIVETACTICS_SUPPORT", b.path, 1)
            try SecureStore.atomic(save("cloud-loser"), to: pulled)
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(20)], ofItemAtPath: pulled.path)
            let uniqueB = pulled.deletingLastPathComponent().appendingPathComponent("B.SAVE"); try SecureStore.atomic(save("B-only"), to: uniqueB)
            try CloudSync.sync(direction: "push", explicit: true)
            let cloudBeforePush = try CloudSync.cloudSnapshot(id)
            setenv("NATIVETACTICS_SUPPORT", a.path, 1)
            try CloudSync.sync(direction: "push", explicit: true)
            let cloudAfterPush = try CloudSync.cloudSnapshot(id)
            check("legacy push preserves both divergent sets with the newest save in cloud",
                  try Data(contentsOf: target) == save("local-newest") &&
                  !fm.fileExists(atPath: target.deletingLastPathComponent().appendingPathComponent("B.SAVE").path) &&
                  cloudBeforePush.0.newest > CloudSync.snapshot(CloudSync.titleRoot(id)).0.newest &&
                  cloudBeforePush.0.same(cloudAfterPush.0))
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(40)], ofItemAtPath: target.path)
            let count = try CloudSync.sync(explicit: true)
            check("cloud conflict selects newest set", try count == 1 && Data(contentsOf: target) == save("local-newest"))
            let copies = fm.enumerator(at: cloud.appendingPathComponent("conflicts/\(id)"), includingPropertiesForKeys: nil)?.allObjects.compactMap { $0 as? URL } ?? []
            check("cloud losing file retained in conflict copy", copies.contains { $0.lastPathComponent == "ok.SAVE" && (try? Data(contentsOf: $0)) == save("cloud-loser") })
            check("cloud no deletion propagation unique files reachable", fm.fileExists(atPath: uniqueA.path) && fm.fileExists(atPath: target.deletingLastPathComponent().appendingPathComponent("B.SAVE").path))
            check("cloud pull backup exists", fm.fileExists(atPath: a.appendingPathComponent("cloud-backups/\(id)").path))
            let localOnlyRemoved = target.deletingLastPathComponent().appendingPathComponent("B.SAVE")
            try fm.removeItem(at: localOnlyRemoved)
            try CloudSync.sync(direction: "push", explicit: true)
            check("legacy push preserves cloud-only file without restoring it locally",
                  try !fm.fileExists(atPath: localOnlyRemoved.path) &&
                  CloudSync.cloudSnapshot(id).1["profile/save/\(uid)/user/B.SAVE"] == save("B-only"))
            let before = try CloudSync.cloudSnapshot(id)
            try SecureStore.atomic(save("staged-only"), to: target)
            setenv("SWITCHTOMAC_TEST_FAIL_AFTER_STAGE", "1", 1)
            check("cloud injected failure after staging", (try? CloudSync.sync(direction: "push", explicit: true)) == nil)
            unsetenv("SWITCHTOMAC_TEST_FAIL_AFTER_STAGE")
            check("cloud atomic destination remains old complete set", try CloudSync.cloudSnapshot(id).0.same(before.0))
            setenv("SWITCHTOMAC_TEST_RUNNING_GAME", "1", 1)
            check("cloud running game guard", (try? CloudSync.sync(explicit: true)) == nil); unsetenv("SWITCHTOMAC_TEST_RUNNING_GAME")
            let placeholder = cloud.appendingPathComponent("saves/\(id)/profile/.account.uid.icloud")
            try SecureStore.atomic(Data(), to: placeholder)
            check("cloud placeholder skips without deletion", (try? CloudSync.sync(explicit: true)) == nil && fm.fileExists(atPath: placeholder.path))
            try fm.removeItem(at: placeholder)
            let orphan = cloud.appendingPathComponent("saves/.stm-stage-\(id)-\(UUID().uuidString)")
            try SecureStore.atomic(save("recovered"), to: orphan.appendingPathComponent("profile/save/\(uid)/user/recovered.SAVE"))
            try CloudSync.recoverStages()
            check("cloud crash staging recovered to conflict", !fm.fileExists(atPath: orphan.path) && (fm.enumerator(at: cloud.appendingPathComponent("conflicts/\(id)"), includingPropertiesForKeys: nil)?.allObjects.compactMap { $0 as? URL }.contains { $0.lastPathComponent == "recovered.SAVE" && (try? Data(contentsOf: $0)) == save("recovered") } ?? false))
            let conflictDir = a.appendingPathComponent("cloud-backups/\(id)/000-conflict")
            try SecureStore.atomic(save("retained"), to: conflictDir.appendingPathComponent("retained.SAVE"))
            for _ in 0..<6 { try CloudSync.backup(id, before) }
            check("cloud conflict backups never pruned", fm.fileExists(atPath: conflictDir.path))
            try CloudGate.scan(cloud); check("cloud post-sync scan passed", true)
            try SecureStore.atomic(Data("blocked".utf8), to: cloud.appendingPathComponent("prod.keys"))
            check("cloud final scan fails loudly for forbidden file", (try? CloudGate.scan(cloud)) == nil)
            try fm.removeItem(at: cloud.appendingPathComponent("prod.keys"))
            setenv("NATIVETACTICS_CLOUD_DIR", tmp.appendingPathComponent("missing-cloud").path, 1)
            CloudSync.enable(true); check("cloud missing Drive cannot enable", !CloudSync.available && !CloudSync.status().enabled)

            // Google Drive for Desktop + R28/R29 security checks (all sandboxed under tmp)
            unsetenv("NATIVETACTICS_CLOUD_DIR")
            let cs = tmp.appendingPathComponent("CloudStorage")
            let gdEn = cs.appendingPathComponent("GoogleDrive-one@example.com/My Drive")
            let gdRu = cs.appendingPathComponent("GoogleDrive-two@example.com/Мой диск")
            let gdUnknown = cs.appendingPathComponent("GoogleDrive-weird@example.com/RandomFolder")
            try SecureStore.privateDir(gdEn); try SecureStore.privateDir(gdRu); try SecureStore.privateDir(gdUnknown)
            setenv("NATIVETACTICS_CLOUDSTORAGE_DIR", cs.path, 1)
            setenv("NATIVETACTICS_SUPPORT", a.path, 1)
            let accounts = CloudSync.googleDriveAccounts()
            check("gdrive discovers known My Drive/Мой диск and ignores arbitrary folders", accounts.count == 2 && accounts[0].displayLabel == "one@example.com" && accounts[1].displayLabel == "two@example.com")
            CloudSync.setProvider(.googleDrive, googleAccount: "GoogleDrive-one@example.com")
            check("gdrive provider switch disables sync until explicit opt-in", CloudSync.status().provider == .googleDrive && !CloudSync.status().enabled && CloudSync.available && CloudSync.root.resolvingSymlinksInPath() == gdEn.appendingPathComponent("Native Tactics").resolvingSymlinksInPath())
            // CLI --cloud-provider + --cloud-sync must refuse without --cloud-enable
            check("cli provider switch + sync without enable refused", CloudSync.cli(["--cloud-provider", "gdrive", "--cloud-account", "GoogleDrive-one@example.com", "--cloud-sync"]) != 0)
            CloudSync.enable(true)
            check("gdrive enables on valid account and pins root", CloudSync.status().enabled && CloudSync.status().pinnedRoot == CloudSync.root.standardizedFileURL.path)
            try CloudSync.sync(direction: "push", explicit: true)
            let gdRoot = CloudSync.root
            check("gdrive push populates Native Tactics subfolder", fm.fileExists(atPath: gdRoot.appendingPathComponent("library.json").path) && fm.fileExists(atPath: gdRoot.appendingPathComponent("saves/\(id)/manifest.json").path))
            let scopeOne = CloudSync.scopeKey(gdRoot, CloudSync.status())
            check("gdrive creates provider-scoped base state", fm.fileExists(atPath: a.appendingPathComponent("cloud-state/\(scopeOne)-\(id).base.json").path))
            // Pinned root mismatch fails closed and disables sync
            var drifted = CloudSync.status(); drifted.pinnedRoot = cs.appendingPathComponent("GoogleDrive-other/My Drive/Native Tactics").path; CloudSync.saveStatus(drifted)
            check("cloud pinned root drift fails closed and disables sync", (try? CloudSync.sync(explicit: true)) == nil && !CloudSync.status().enabled)
            CloudSync.enable(true)
            // Benign .DS_Store tolerated; symlinked .DS_Store, foreign .tmp, and FIFO rejected
            let ds = gdRoot.appendingPathComponent(".DS_Store")
            try SecureStore.atomic(Data([0, 0, 0, 1]), to: ds)
            try CloudGate.scan(gdRoot); check("gdrive benign regular .DS_Store tolerated", true)
            try fm.removeItem(at: ds)
            try fm.createSymbolicLink(at: ds, withDestinationURL: encrypted)
            check("gdrive symlinked .DS_Store rejected", (try? CloudGate.scan(gdRoot)) == nil)
            try fm.removeItem(at: ds)
            let foreignTmp = gdRoot.appendingPathComponent("foreign.tmp")
            try SecureStore.atomic(Data("x".utf8), to: foreignTmp)
            check("gdrive foreign .tmp rejected", (try? CloudGate.scan(gdRoot)) == nil)
            try fm.removeItem(at: foreignTmp)
            let fifo = gdRoot.appendingPathComponent("pipe")
            if mkfifo(fifo.path, 0o600) == 0 {
                check("cloud FIFO rejected by scan", (try? CloudGate.scan(gdRoot)) == nil)
                try? fm.removeItem(at: fifo)
            }
            // Fallback two-step rename swap + second-rename rollback + empty-dest recovery + Phase-1 no-mutation check
            setenv("NATIVETACTICS_CLOUD_DIR", gdRoot.path, 1)
            setenv("SWITCHTOMAC_TEST_FORCE_RENAME_FALLBACK", "1", 1)
            try SecureStore.atomic(save("gdrive-fallback-v2"), to: target)
            try CloudSync.sync(direction: "push", explicit: true)
            check("gdrive two-step rename fallback updates saves cleanly", try Data(contentsOf: gdRoot.appendingPathComponent("saves/\(id)/profile/save/\(uid)/user/ok.SAVE")) == save("gdrive-fallback-v2"))
            // Second-rename failure rolls back to previous complete set byte-for-byte
            try SecureStore.atomic(save("gdrive-second-rename-fail"), to: target)
            setenv("NATIVETACTICS_TEST_FAIL_SECOND_RENAME", "1", 1)
            check("gdrive second-rename failure rolls back without losing previous set", (try? CloudSync.sync(direction: "push", explicit: true)) == nil && (try? Data(contentsOf: gdRoot.appendingPathComponent("saves/\(id)/profile/save/\(uid)/user/ok.SAVE"))) == save("gdrive-fallback-v2"))
            unsetenv("NATIVETACTICS_TEST_FAIL_SECOND_RENAME")
            // Post-second-rename verification failure also rolls back cleanly to previous complete set
            setenv("NATIVETACTICS_TEST_FAIL_POST_SWAP_VERIFY", "1", 1)
            check("gdrive post-swap verify failure rolls back cleanly", (try? CloudSync.sync(direction: "push", explicit: true)) == nil && (try? Data(contentsOf: gdRoot.appendingPathComponent("saves/\(id)/profile/save/\(uid)/user/ok.SAVE"))) == save("gdrive-fallback-v2"))
            unsetenv("NATIVETACTICS_TEST_FAIL_POST_SWAP_VERIFY"); unsetenv("SWITCHTOMAC_TEST_FORCE_RENAME_FALLBACK")
            // Full sync() catches forbidden regular file (proves repeated listDirFD enumerations do not hit shared-offset EOF)
            let forbiddenInSync = gdRoot.appendingPathComponent("unexpected.txt")
            try SecureStore.atomic(Data("nope".utf8), to: forbiddenInSync)
            check("full sync detects forbidden regular file after placeholdersFD", (try? CloudSync.sync(direction: "push", explicit: true)) == nil)
            try fm.removeItem(at: forbiddenInSync)
            // Full sync() automatically recovers an orphan stage inside sync() after placeholdersFD
            let syncOrphan = gdRoot.appendingPathComponent("saves/.stm-stage-\(id)-\(UUID().uuidString)")
            try SecureStore.atomic(save("sync-recovered"), to: syncOrphan.appendingPathComponent("profile/save/\(uid)/user/sync_rec.SAVE"))
            try SecureStore.atomic(save("gdrive-fallback-v2"), to: target)
            _ = try CloudSync.sync(direction: "push", explicit: true)
            check("full sync recovers orphan stage after placeholdersFD", !fm.fileExists(atPath: syncOrphan.path) && (fm.enumerator(at: gdRoot.appendingPathComponent("conflicts/\(id)"), includingPropertiesForKeys: nil)?.allObjects.compactMap { $0 as? URL }.contains { $0.lastPathComponent == "sync_rec.SAVE" && (try? Data(contentsOf: $0)) == save("sync-recovered") } ?? false))
            // Restore target back to v2 for clean recovery tests
            try SecureStore.atomic(save("gdrive-fallback-v2"), to: target)
            // Recovery: missing destination restored from verified .stm-prev-<id>-<UUID> with exact bytes
            let prevDir = gdRoot.appendingPathComponent("saves/.stm-prev-\(id)-\(UUID().uuidString)")
            try fm.moveItem(at: gdRoot.appendingPathComponent("saves/\(id)"), to: prevDir)
            try CloudSync.recoverStages()
            check("gdrive .stm-prev recovery restores missing save set bytes", !fm.fileExists(atPath: prevDir.path) && (try? Data(contentsOf: gdRoot.appendingPathComponent("saves/\(id)/profile/save/\(uid)/user/ok.SAVE"))) == save("gdrive-fallback-v2"))
            // Recovery: empty destination directory without manifest.json must NOT delete .stm-prev; must restore verified prev
            let prevDirEmpty = gdRoot.appendingPathComponent("saves/.stm-prev-\(id)-\(UUID().uuidString)")
            try fm.moveItem(at: gdRoot.appendingPathComponent("saves/\(id)"), to: prevDirEmpty)
            try SecureStore.privateDir(gdRoot.appendingPathComponent("saves/\(id)"))
            try CloudSync.recoverStages()
            check("gdrive recovery restores prev over empty destination without manifest", !fm.fileExists(atPath: prevDirEmpty.path) && (try? Data(contentsOf: gdRoot.appendingPathComponent("saves/\(id)/profile/save/\(uid)/user/ok.SAVE"))) == save("gdrive-fallback-v2"))
            // Recovery Phase-1 validation fails before mutating valid .stm-<UUID>.tmp when a bad non-UUID prev exists
            let scratchTmp = gdRoot.appendingPathComponent(".stm-\(UUID().uuidString).tmp")
            try SecureStore.atomic(Data("scratch".utf8), to: scratchTmp)
            let badPrev = gdRoot.appendingPathComponent("saves/.stm-prev-\(id)-notauuid")
            try SecureStore.privateDir(badPrev)
            check("recovery rejects non-UUID prev before deleting scratch tmp", (try? CloudSync.recoverStages()) == nil && fm.fileExists(atPath: scratchTmp.path))
            try fm.removeItem(at: badPrev)
            // Recovery Phase-1 fails on non-empty corrupt saves/<id> + valid prev BEFORE deleting scratch tmp or prev
            let prevForCorrupt = gdRoot.appendingPathComponent("saves/.stm-prev-\(id)-\(UUID().uuidString)")
            try fm.moveItem(at: gdRoot.appendingPathComponent("saves/\(id)"), to: prevForCorrupt)
            try SecureStore.atomic(save("partial-no-manifest"), to: gdRoot.appendingPathComponent("saves/\(id)/profile/save/\(uid)/user/partial.SAVE"))
            check("recovery phase-1 rejects non-empty corrupt dest before touching tmp or prev", (try? CloudSync.recoverStages()) == nil && fm.fileExists(atPath: scratchTmp.path) && fm.fileExists(atPath: prevForCorrupt.path))
            try fm.removeItem(at: gdRoot.appendingPathComponent("saves/\(id)"))
            try fm.moveItem(at: prevForCorrupt, to: gdRoot.appendingPathComponent("saves/\(id)"))
            // Recovery Phase-1 fails on stage with corrupt manifest BEFORE deleting scratch tmp
            let badStage = gdRoot.appendingPathComponent("saves/.stm-stage-\(id)-\(UUID().uuidString)")
            try SecureStore.atomic(Data(#"{"schema":1,"files":{"profile/account.uid":{"size":16,"mtime":1,"sha256":"00"}},"device":"x","timestamp":"t"}"#.utf8), to: badStage.appendingPathComponent("manifest.json"))
            check("recovery phase-1 rejects stage with mismatched manifest before deleting tmp", (try? CloudSync.recoverStages()) == nil && fm.fileExists(atPath: scratchTmp.path))
            try fm.removeItem(at: badStage)
            // Recovery Phase-1 fails on stage with directory named `manifest.json` BEFORE deleting scratch tmp
            let dirManifestStage = gdRoot.appendingPathComponent("saves/.stm-stage-\(id)-\(UUID().uuidString)")
            try SecureStore.privateDir(dirManifestStage.appendingPathComponent("manifest.json"))
            check("recovery phase-1 rejects stage with manifest.json directory before deleting tmp", (try? CloudSync.recoverStages()) == nil && fm.fileExists(atPath: scratchTmp.path))
            try fm.removeItem(at: dirManifestStage)
            try CloudSync.recoverStages()
            check("recovery cleans valid scratch tmp once tree is valid", !fm.fileExists(atPath: scratchTmp.path))
            // Recovery preserves a valid `.stm-prev-*` whose manifest differs from valid `saves/<id>` into conflicts/
            let divergingPrev = gdRoot.appendingPathComponent("saves/.stm-prev-\(id)-\(UUID().uuidString)")
            try fm.copyItem(at: gdRoot.appendingPathComponent("saves/\(id)"), to: divergingPrev)
            let divSaveData = save("diverging-prev-kept")
            try SecureStore.atomic(divSaveData, to: divergingPrev.appendingPathComponent("profile/save/\(uid)/user/ok.SAVE"))
            var divManifest = try JSONDecoder().decode(CloudManifest.self, from: Data(contentsOf: divergingPrev.appendingPathComponent("manifest.json")))
            divManifest.files["profile/save/\(uid)/user/ok.SAVE"] = CloudFile(size: divSaveData.count, mtime: Date().timeIntervalSince1970, sha256: CloudSync.hash(divSaveData))
            try SecureStore.atomic(JSONEncoder().encode(divManifest), to: divergingPrev.appendingPathComponent("manifest.json"))
            try CloudSync.recoverStages()
            let recPrevCopies = fm.enumerator(at: gdRoot.appendingPathComponent("conflicts/\(id)"), includingPropertiesForKeys: nil)?.allObjects.compactMap { $0 as? URL } ?? []
            check("recovery preserves diverging valid prev as conflict copy instead of deleting", !fm.fileExists(atPath: divergingPrev.path) && recPrevCopies.contains { $0.path.contains("recovered-prev-") && $0.lastPathComponent == "ok.SAVE" && (try? Data(contentsOf: $0)) == divSaveData })
            // Displaced verification failure parks displaced set as `.stm-prev-*` instead of deleting it
            try SecureStore.atomic(save("local-displaced-fail-v2b"), to: target)
            setenv("NATIVETACTICS_TEST_FAIL_DISPLACED_VERIFY", "1", 1)
            let displacedFailResult = try? CloudSync.sync(direction: "push", explicit: true)
            unsetenv("NATIVETACTICS_TEST_FAIL_DISPLACED_VERIFY")
            let parkedPrevs = ((try? fm.contentsOfDirectory(atPath: gdRoot.appendingPathComponent("saves").path)) ?? []).filter { $0.hasPrefix(".stm-prev-\(id)-") }
            check("displaced verification failure preserves displaced set instead of deleting", displacedFailResult == nil && !parkedPrevs.isEmpty)
            try CloudSync.recoverStages()
            // previewSummary reports error (never 0 cloud) when cloud leaf cannot be opened due to permission error
            let lockedParent = tmp.appendingPathComponent("locked-preview-parent")
            try SecureStore.privateDir(lockedParent)
            let lockedLeaf = lockedParent.appendingPathComponent("Native Tactics")
            try SecureStore.privateDir(lockedLeaf)
            try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedLeaf.path)
            setenv("NATIVETACTICS_CLOUD_DIR", lockedLeaf.path, 1)
            let previewErr = CloudSync.previewSummary()
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lockedLeaf.path)
            setenv("NATIVETACTICS_CLOUD_DIR", gdRoot.path, 1)
            check("previewSummary reports error on inaccessible cloud dir instead of 0 cloud", previewErr.contains("unavailable") || previewErr.contains("недоступен"))
            // removeTreeMatchingIdentity refuses to touch a directory whose inode changed (TOCTOU-free rollback check)
            let idTestParent = tmp.appendingPathComponent("identity-remove-test")
            try SecureStore.privateDir(idTestParent)
            let dirA = idTestParent.appendingPathComponent("slot")
            try SecureStore.privateDir(dirA)
            let idA = try RootIdentity.of(dirA)
            try fm.removeItem(at: dirA)
            try SecureStore.privateDir(dirA)
            try SecureStore.atomic(Data("keep-b".utf8), to: dirA.appendingPathComponent("marker.txt"))
            let idParentFD = open(idTestParent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            let removedWrong = (idParentFD >= 0) ? ((try? CloudGate.removeTreeMatchingIdentity(parentFD: idParentFD, name: "slot", expectedIdentity: idA)) ?? true) : true
            if idParentFD >= 0 { close(idParentFD) }
            check("removeTreeMatchingIdentity leaves replaced directory untouched", !removedWrong && fm.fileExists(atPath: dirA.appendingPathComponent("marker.txt").path))
            // Strict RENAME_EXCL unavailable: recovery preserves .stm-prev-* and fails closed instead of clobbering renameat
            let exclPrev = gdRoot.appendingPathComponent("saves/.stm-prev-\(id)-\(UUID().uuidString)")
            try fm.moveItem(at: gdRoot.appendingPathComponent("saves/\(id)"), to: exclPrev)
            setenv("NATIVETACTICS_TEST_NO_RENAME_EXCL", "1", 1)
            check("recovery without RENAME_EXCL preserves prev and fails closed", (try? CloudSync.recoverStages()) == nil && fm.fileExists(atPath: exclPrev.path))
            unsetenv("NATIVETACTICS_TEST_NO_RENAME_EXCL")
            try CloudSync.recoverStages()
            check("recovery with RENAME_EXCL restores prev cleanly", !fm.fileExists(atPath: exclPrev.path) && fm.fileExists(atPath: gdRoot.appendingPathComponent("saves/\(id)/manifest.json").path))
            // Start the next simulated write from a synchronized base after the recovery tests.
            try CloudSync.sync(explicit: true)
            // Post-swap verify failure when another Mac concurrently replaced saves/<id> before rollback:
            // atomic swap restores exact previous saves/<id> bytes AND preserves concurrent "Other-Mac" version in a NEW conflicts/displaced-* dir!
            let preRollbackSaveBytes = try Data(contentsOf: gdRoot.appendingPathComponent("saves/\(id)/profile/save/\(uid)/user/ok.SAVE"))
            let preRollbackDisplaced = Set(((try? fm.contentsOfDirectory(atPath: gdRoot.appendingPathComponent("conflicts/\(id)").path)) ?? []).filter { $0.hasPrefix("displaced-") })
            try SecureStore.atomic(save("local-rollback-race"), to: target)
            setenv("SWITCHTOMAC_TEST_FORCE_RENAME_FALLBACK", "1", 1)
            setenv("NATIVETACTICS_TEST_FAIL_POST_SWAP_VERIFY", "1", 1)
            setenv("NATIVETACTICS_TEST_SIMULATE_CONCURRENT_ROLLBACK_SWAP", "1", 1)
            let rbRaceRes = try? CloudSync.sync(direction: "push", explicit: true)
            unsetenv("NATIVETACTICS_TEST_SIMULATE_CONCURRENT_ROLLBACK_SWAP")
            unsetenv("NATIVETACTICS_TEST_FAIL_POST_SWAP_VERIFY")
            unsetenv("SWITCHTOMAC_TEST_FORCE_RENAME_FALLBACK")
            let postRollbackDisplaced = Set(((try? fm.contentsOfDirectory(atPath: gdRoot.appendingPathComponent("conflicts/\(id)").path)) ?? []).filter { $0.hasPrefix("displaced-") })
            let newDisplacedNames = postRollbackDisplaced.subtracting(preRollbackDisplaced)
            let displacedHasOtherMac = newDisplacedNames.contains { name in
                let mURL = gdRoot.appendingPathComponent("conflicts/\(id)/\(name)/manifest.json")
                return ((try? JSONDecoder().decode(CloudManifest.self, from: Data(contentsOf: mURL)))?.device) == "Other-Mac"
            }
            let restoredSaveMatches = (try? Data(contentsOf: gdRoot.appendingPathComponent("saves/\(id)/profile/save/\(uid)/user/ok.SAVE"))) == preRollbackSaveBytes
            check("atomic rollback swap restores previous save and preserves concurrent Other-Mac replacement", rbRaceRes == nil && restoredSaveMatches && displacedHasOtherMac)
            // First publish failing RENAME_EXCL preserves `.stm-stage-*` on disk instead of deleting it in defer
            let freshCloud = tmp.appendingPathComponent("cloud-no-excl")
            try SecureStore.privateDir(freshCloud)
            setenv("NATIVETACTICS_CLOUD_DIR", freshCloud.path, 1)
            setenv("NATIVETACTICS_TEST_NO_RENAME_EXCL", "1", 1)
            let firstPubFail = try? CloudSync.sync(direction: "push", explicit: true)
            unsetenv("NATIVETACTICS_TEST_NO_RENAME_EXCL")
            let preservedStages = ((try? fm.contentsOfDirectory(atPath: freshCloud.appendingPathComponent("saves").path)) ?? []).filter { $0.hasPrefix(".stm-stage-\(id)-") }
            check("first publish without RENAME_EXCL preserves stage directory on disk", firstPubFail == nil && !preservedStages.isEmpty)
            setenv("NATIVETACTICS_CLOUD_DIR", gdRoot.path, 1)
            // Empty stub recovery: if a file appears AFTER emptiness check and BEFORE non-recursive unlinkat(AT_REMOVEDIR),
            // ENOTEMPTY preserves the file intact in conflicts/<id>/displaced-stub-* with exact bytes, while saves/<id> is recovered!
            let stubRacePrevBytes = try Data(contentsOf: gdRoot.appendingPathComponent("saves/\(id)/profile/save/\(uid)/user/ok.SAVE"))
            let stubRacePrev = gdRoot.appendingPathComponent("saves/.stm-prev-\(id)-\(UUID().uuidString)")
            let preStubDisplaced = Set(((try? fm.contentsOfDirectory(atPath: gdRoot.appendingPathComponent("conflicts/\(id)").path)) ?? []).filter { $0.hasPrefix("displaced-stub-") })
            try fm.moveItem(at: gdRoot.appendingPathComponent("saves/\(id)"), to: stubRacePrev)
            try SecureStore.privateDir(gdRoot.appendingPathComponent("saves/\(id)"))
            let lateStubData = save("late-stub-file-bytes-20261122")
            setenv("NATIVETACTICS_TEST_SIMULATE_STUB_WRITE_BEFORE_RMDIR", String(decoding: lateStubData, as: UTF8.self), 1)
            var stubRaceThrewChanged = false
            do {
                try CloudSync.recoverStages()
            } catch CloudError.changed {
                stubRaceThrewChanged = true
            } catch {}
            unsetenv("NATIVETACTICS_TEST_SIMULATE_STUB_WRITE_BEFORE_RMDIR")
            let postStubDisplaced = Set(((try? fm.contentsOfDirectory(atPath: gdRoot.appendingPathComponent("conflicts/\(id)").path)) ?? []).filter { $0.hasPrefix("displaced-stub-") })
            let newStubDisplaced = postStubDisplaced.subtracting(preStubDisplaced)
            let lateStubBytesPreserved = newStubDisplaced.contains { name in
                let lateURL = gdRoot.appendingPathComponent("conflicts/\(id)/\(name)/profile/save/00112233445566778899aabbccddeeff/user/late.SAVE")
                return (try? Data(contentsOf: lateURL)) == lateStubData
            }
            let stubRecoveredSaveMatches = (try? Data(contentsOf: gdRoot.appendingPathComponent("saves/\(id)/profile/save/\(uid)/user/ok.SAVE"))) == stubRacePrevBytes
            check("empty stub recovery ENOTEMPTY preserves late file bytes in displaced-stub-*", stubRaceThrewChanged && !fm.fileExists(atPath: stubRacePrev.path) && stubRecoveredSaveMatches && lateStubBytesPreserved)
            // A pre-swap race must leave both versions intact until bidirectional sync.
            try SecureStore.atomic(save("local-race-v3"), to: target)
            setenv("NATIVETACTICS_TEST_SIMULATE_CONCURRENT_EDIT", "remote-race-v3", 1)
            try CloudSync.sync(direction: "push", explicit: true)
            let remoteAfterRace = gdRoot.appendingPathComponent("saves/\(id)/profile/save/\(uid)/user/ok.SAVE")
            check("legacy push preserves both versions on a pre-swap race",
                  try Data(contentsOf: target) == save("local-race-v3") &&
                  Data(contentsOf: remoteAfterRace) == save("remote-race-v3"))
            let raceConflicts = try CloudSync.sync(explicit: true)
            let raceCopies = fm.enumerator(at: gdRoot.appendingPathComponent("conflicts/\(id)"), includingPropertiesForKeys: nil)?.allObjects.compactMap { $0 as? URL } ?? []
            check("cloud concurrent second-Mac edit preserved as conflict", raceConflicts >= 1 && raceCopies.contains { $0.lastPathComponent == "ok.SAVE" && ((try? Data(contentsOf: $0)) == save("local-race-v3") || (try? Data(contentsOf: $0)) == save("remote-race-v3")) })
            // Concurrent second-Mac write BETWEEN pre-swap check and swap (atomic RENAME_SWAP) preserves displaced version!
            try SecureStore.atomic(save("local-midswap-v4"), to: target)
            setenv("NATIVETACTICS_TEST_SIMULATE_MID_SWAP_EDIT", "remote-midswap-v4", 1)
            let midSwapConflicts = try CloudSync.sync(direction: "push", explicit: true)
            let midSwapCopies = fm.enumerator(at: gdRoot.appendingPathComponent("conflicts/\(id)"), includingPropertiesForKeys: nil)?.allObjects.compactMap { $0 as? URL } ?? []
            check("cloud mid-swap second-Mac edit (RENAME_SWAP) preserved as displaced conflict", try Data(contentsOf: target) == save("local-midswap-v4") && midSwapConflicts >= 1 && midSwapCopies.contains { $0.path.contains("displaced-") && $0.lastPathComponent == "ok.SAVE" && (try? Data(contentsOf: $0)) == save("remote-midswap-v4") })
            // Same mid-swap race under two-step fallback swap preserves displaced prev!
            try SecureStore.atomic(save("local-midswap-fb-v5"), to: target)
            setenv("SWITCHTOMAC_TEST_FORCE_RENAME_FALLBACK", "1", 1)
            setenv("NATIVETACTICS_TEST_SIMULATE_MID_SWAP_EDIT", "remote-midswap-fb-v5", 1)
            let fbMidSwapConflicts = try CloudSync.sync(direction: "push", explicit: true)
            unsetenv("SWITCHTOMAC_TEST_FORCE_RENAME_FALLBACK")
            let fbMidSwapCopies = fm.enumerator(at: gdRoot.appendingPathComponent("conflicts/\(id)"), includingPropertiesForKeys: nil)?.allObjects.compactMap { $0 as? URL } ?? []
            check("cloud mid-swap second-Mac edit (fallback) preserved as displaced conflict", try Data(contentsOf: target) == save("local-midswap-fb-v5") && fbMidSwapConflicts >= 1 && fbMidSwapCopies.contains { $0.path.contains("displaced-") && $0.lastPathComponent == "ok.SAVE" && (try? Data(contentsOf: $0)) == save("remote-midswap-fb-v5") })
            // CLI --cloud-provider + --cloud-sync without --cloud-enable refused even when already enabled on same provider
            check("cli provider + sync without enable refused even when already enabled", CloudSync.cli(["--cloud-provider", "gdrive", "--cloud-sync"]) != 0)
            // Untrusted cloud library.json path mismatch rejected on sync
            let evilLib = try CloudSync.json([["bundleID": "local.nativetactics.game.010067300059a000", "appFileName": "Game.app", "title": "Game", "path": "~/Applications/Evil.app", "hidden": false, "addedAt": CloudSync.now()]])
            let savedLib = try Data(contentsOf: gdRoot.appendingPathComponent("library.json"))
            try SecureStore.atomic(evilLib, to: gdRoot.appendingPathComponent("library.json"))
            check("cloud rejects library entry whose path mismatches appFileName", (try? CloudSync.sync(direction: "pull", explicit: true)) == nil)
            try SecureStore.atomic(savedLib, to: gdRoot.appendingPathComponent("library.json"))
            unsetenv("NATIVETACTICS_CLOUD_DIR")
            // Switching account isolates base state & disables until re-enabled
            CloudSync.setProvider(.googleDrive, googleAccount: "GoogleDrive-two@example.com")
            let scopeTwo = CloudSync.scopeKey(gdRu.appendingPathComponent("Native Tactics"), CloudSync.status())
            check("gdrive account switch disables sync, switches root and isolates scopeKey", !CloudSync.status().enabled && scopeOne != scopeTwo && CloudSync.root.resolvingSymlinksInPath() == gdRu.appendingPathComponent("Native Tactics").resolvingSymlinksInPath())
            // Missing Google Drive account reports unavailable
            CloudSync.setProvider(.googleDrive, googleAccount: "GoogleDrive-removed@example.com")
            CloudSync.enable(true)
            check("gdrive missing account cannot enable", !CloudSync.available && !CloudSync.status().enabled)
            // Legacy cloud-settings.json without provider decodes as iCloud
            let legacyStatus = try JSONDecoder().decode(CloudStatus.self, from: Data(#"{"enabled":true,"result":"ok","conflicts":0}"#.utf8))
            check("cloud legacy settings json migrates to iCloud provider", legacyStatus.provider == .icloud && legacyStatus.enabled)

            // R29 compatibility & clean-install regressions
            let marioReq = BuildRequest(keys: "", titleKeys: nil, firmware: nil, base: "", update: nil, dlc: [], outDir: tmp.path, appName: "Mario", work: nil, compat: .none, titleID: id)
            check("clean install Mario profile uses active support dir for MACNATIVE_DATA_DIR", marioReq.gameEnv?["MACNATIVE_DATA_DIR"] == "\(Paths.support.lastPathComponent)/games/\(id)")
            var customReq = marioReq; customReq.dataDir = "Custom/games/\(id)"
            check("explicit dataDir override still respected", customReq.gameEnv?["MACNATIVE_DATA_DIR"] == "Custom/games/\(id)")
            // Dual support directory: empty NativeTactics must not hide populated SwitchToMac
            let fakeAppSupport = tmp.appendingPathComponent("AppSupport")
            let legacySup = fakeAppSupport.appendingPathComponent("SwitchToMac")
            let newSup = fakeAppSupport.appendingPathComponent("NativeTactics")
            try SecureStore.privateDir(legacySup); try SecureStore.privateDir(newSup)
            try SecureStore.atomic(Data("{}".utf8), to: legacySup.appendingPathComponent("setup.json"))
            check("empty NativeTactics dir does not shadow populated SwitchToMac dir", Paths.shouldUseLegacySupport(in: fakeAppSupport))
            try SecureStore.atomic(Data("{}".utf8), to: newSup.appendingPathComponent("setup.json"))
            check("populated NativeTactics dir takes precedence over SwitchToMac", !Paths.shouldUseLegacySupport(in: fakeAppSupport))
            // UserDefaults one-time non-destructive migration
            let legacySuite = "local.nativetactics.test-legacy-\(getpid())"
            let newSuite = "local.nativetactics.test-new-\(getpid())"
            let legUD = UserDefaults(suiteName: legacySuite)!, newUD = UserDefaults(suiteName: newSuite)!
            defer { legUD.removePersistentDomain(forName: legacySuite); newUD.removePersistentDomain(forName: newSuite) }
            legUD.set("/old/out", forKey: "outputDir")
            legUD.set("/old/engine", forKey: "engine.hle-native.path")
            newUD.set("/keep/out", forKey: "outputDir")
            Prefs.migrateLegacy(from: legUD, to: newUD)
            check("prefs migrates legacy engine path without overwriting existing outputDir", newUD.string(forKey: "engine.hle-native.path") == "/old/engine" && newUD.string(forKey: "outputDir") == "/keep/out")
            // Invalid NATIVETACTICS_TEST_KEYCHAIN (both outside temp and nonexistent inside temp) fails closed
            setenv("NATIVETACTICS_TEST_KEYCHAIN", "/etc/passwd", 1)
            check("invalid NATIVETACTICS_TEST_KEYCHAIN fails closed", SecureStore.hasTestKeychainEnv && SecureStore.testKeychainPath == nil && !SecureStore.deleteKey())
            setenv("NATIVETACTICS_TEST_KEYCHAIN", tmp.appendingPathComponent("nonexistent.keychain-db").path, 1)
            check("nonexistent syntactic NATIVETACTICS_TEST_KEYCHAIN fails closed", SecureStore.hasTestKeychainEnv && !SecureStore.deleteKey())
            unsetenv("NATIVETACTICS_TEST_KEYCHAIN")
        } catch { print("[stm-cloud] stage-4 test error: " + error.localizedDescription); check("stage-4 tests complete", false) }
    }
}
