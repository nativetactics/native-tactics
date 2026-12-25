import SwiftUI

struct BuildProgressDetails: View {
    let progress: BuildProgress

    private var title: String {
        var parts = [String]()
        if progress.stopped { parts.append(L.t("Last reported step", "Последний этап сборки")) }
        if progress.stopped, let phase = progress.preparation {
            switch phase {
            case .inputs: parts.append(L.t("Checking inputs", "Проверка исходных данных"))
            case .folders: parts.append(L.t("Checking build folders", "Проверка папок сборки"))
            case .engine: parts.append(L.t("Engine", "Движок"))
            case .profile: parts.append(L.t("Preparing game profile", "Подготовка профиля игры"))
            case .python: parts.append(L.t("Checking build Python…", "Проверяем Python для сборки…"))
            case .command: parts.append(L.t("Preparing build command", "Подготовка команды сборки"))
            case .launch: parts.append(L.t("Starting build process", "Запуск процесса сборки"))
            }
        }
        if let k = progress.number {
            parts.append(progress.stages.map { "\(k)/\($0)" } ?? L.t("Stage \(k)", "Этап \(k)"))
        }
        switch progress.stage {
        case "address regions": parts.append(L.t("Checking memory address ranges", "Проверка областей памяти"))
        case "heap check": parts.append(L.t("Checking game heap", "Проверка размера памяти игры"))
        case "Mac shaders": parts.append(L.t("Mac shaders", "Шейдеры Mac"))
        case "shader split": parts.append(L.t("Extracting shaders", "Извлечение шейдеров"))
        case "Mac host": parts.append(L.t("Building Mac runtime", "Сборка игрового модуля Mac"))
        case "Mac app": parts.append(L.t("Packaging Mac app", "Упаковка приложения Mac"))
        case "Pipeline archive": parts.append(L.t("Pipeline archive", "Архив конвейеров"))
        case "Pipeline prebuild": parts.append(L.t("Preparing pipelines", "Подготовка конвейеров"))
        case "rewrite": parts.append(L.t("Preparing game code", "Подготовка кода игры"))
        case "": break
        default: parts.append(progress.stage)
        }
        let step = progress.step
        if progress.isPrewarm {
            parts.append(L.t("Pipeline prewarm", "Прогрев конвейеров"))
        } else if step == "compiling" || step.hasSuffix(": compiling") {
            parts.append(L.t("Compiling", "Компиляция"))
        } else if step == "cache check" {
            parts.append(L.t("Checking cache", "Проверка кэша"))
        } else if step == "checking the inputs" {
            parts.append(L.t("Checking inputs", "Проверка исходных данных"))
        } else if step == "building the Mac host" {
            parts.append(L.t("Building Mac runtime", "Сборка игрового модуля Mac"))
        } else if step == "booting the game" {
            parts.append(L.t("Starting the game", "Запуск игры"))
        } else if step == "writing the library image" {
            parts.append(L.t("Writing shader library", "Запись библиотеки шейдеров"))
        } else if !step.isEmpty && step != "building" && step != "starting" {
            parts.append(step)
        }
        return parts.joined(separator: " · ")
    }

    private var detail: String {
        guard let count = progress.count else { return "" }
        let amount: (Int) -> String = { value in
            count.unit == "B" ? ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .file) : value.formatted()
        }
        var label = amount(count.done)
        if let total = count.total, count.done <= total {
            label += " / " + (count.estimated ? "≈" : "") + amount(total)
        }
        if count.unit == "shaders" { label = L.t("Shaders ", "Шейдеры ") + label }
        if count.unit == "batches" { label = L.t("Batches ", "Пакеты ") + label }
        if count.unit == "files" { label = L.t("Files ", "Файлы ") + label }
        if !progress.stopped, let remaining = count.remaining {
            label += L.t(" · \(remaining.formatted()) left", " · осталось \(remaining.formatted())")
        }
        if let seconds = progress.eta {
            let duration = String(format: "%d:%02d", Int32(clamping: seconds / 60), Int32(seconds % 60))
            label += L.t(" · Step ETA ≈ \(duration)", " · до конца шага ≈ \(duration)")
        }
        return label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !title.isEmpty { Text(title).font(.callout).lineLimit(2) }
            if !detail.isEmpty { Text(detail).monospacedDigit().foregroundStyle(.secondary) }
            if let change = progress.cacheChange {
                Label(change == .chain
                      ? L.t("The shader compiler changed. This build will refresh the shader cache.",
                            "Изменился компилятор шейдеров. Текущая сборка обновит кэш.")
                      : L.t("The game's shader inputs changed. This build will refresh the shader cache.",
                            "Изменились данные шейдеров игры. Текущая сборка обновит кэш."),
                      systemImage: "arrow.triangle.2.circlepath")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption)
    }
}
