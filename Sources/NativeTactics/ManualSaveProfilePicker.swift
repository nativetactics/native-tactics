import AppKit

private final class SavePlayerPopup: NSPopUpButton {
    weak var proceed: NSButton?
    @objc func changed() { proceed?.isEnabled = indexOfSelectedItem > 0 }
}

extension ManualSaveProfiles {
    /// A launcher preference only highlights the suggested player. The import
    /// confirmation always shows the actual chosen folder before staging starts.
    func choose(for entry: LibraryEntry) -> Slot? {
        if slots.count == 1, preferred != nil { return slots.first }
        let alert = NSAlert()
        alert.messageText = L.t("Choose a player for “\(entry.title)”", "Выберите игрока для «\(entry.title)»")
        alert.informativeText = preferred == nil
            ? L.t("The active player is uncertain. Choose a registered profile to continue.",
                  "Не удалось определить активного игрока. Выберите зарегистрированный профиль.")
            : L.t("This choice only applies to this operation. It won't change the active player in the game.",
                  "Выбор действует только для этой операции. Активный игрок в игре не изменится.")
        let picker = SavePlayerPopup(frame: NSRect(x: 0, y: 0, width: 340, height: 28), pullsDown: false)
        picker.addItem(withTitle: L.t("Choose a profile…", "Выберите профиль…"))
        for slot in slots {
            picker.addItem(withTitle: slot.label)
            if slot.number == preferred { picker.selectItem(at: picker.numberOfItems - 1) }
        }
        alert.accessoryView = picker
        let proceed = alert.addButton(withTitle: L.t("Continue", "Продолжить"))
        alert.addButton(withTitle: L.t("Cancel", "Отмена"))
        picker.proceed = proceed
        picker.target = picker
        picker.action = #selector(SavePlayerPopup.changed)
        picker.changed()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let index = picker.indexOfSelectedItem - 1
        return slots.indices.contains(index) ? slots[index] : nil
    }

    func confirmImport(from source: URL, for entry: LibraryEntry, into slot: Slot) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L.t("Replace the save for “\(entry.title)”?", "Заменить сохранение «\(entry.title)»?")
        alert.informativeText = L.t(
            "From \(source.lastPathComponent)\n\n\(slot.label)\n\(slot.directory.path)\n\nThe current save will be backed up first.",
            "Источник — \(source.lastPathComponent)\n\n\(slot.label)\n\(slot.directory.path)\n\nСначала мастер создаст резервную копию текущего сохранения.")
        alert.addButton(withTitle: L.t("Cancel", "Отмена"))
        alert.addButton(withTitle: L.t("Import", "Импортировать"))
        return alert.runModal() == .alertSecondButtonReturn
    }
}
