import Foundation
import AppKit
import SwiftUI
import Combine
#if canImport(FoundationModels)
import FoundationModels
#endif

struct SiriAIMessage: Identifiable, Equatable {
    enum Role: Equatable {
        case user
        case assistant
    }

    let id: UUID
    let role: Role
    var text: String
    var actionBadge: String?
    let timestamp: Date

    init(id: UUID = UUID(), role: Role, text: String, actionBadge: String? = nil, timestamp: Date = Date()) {
        self.id = id
        self.role = role
        self.text = text
        self.actionBadge = actionBadge
        self.timestamp = timestamp
    }
}

struct AILayoutSnapshot: Codable, Equatable {
    enum Entry: Codable, Equatable {
        case app(path: String)
        case folder(id: String, name: String, appPaths: [String])
        case empty(token: String)
    }

    let label: String
    let savedAt: Date
    let entries: [Entry]
}

@MainActor
final class SiriAIManager: ObservableObject {
    static let rememberedLayoutsKey = "aiRememberedLayoutSnapshots"

    @Published var messages: [SiriAIMessage] = []
    @Published var isThinking: Bool = false
    @Published var isChatPresented: Bool = false

    private weak var appStore: AppStore?
    private var activeTask: Task<Void, Never>?
    private var undoStack: [AILayoutSnapshot] = []

    #if canImport(FoundationModels)
    private var session: LanguageModelSession?
    #endif

    init(appStore: AppStore) {
        self.appStore = appStore
    }

    static var isSystemModelAvailable: Bool {
        #if canImport(FoundationModels)
        if case .available = SystemLanguageModel.default.availability {
            return true
        }
        #endif
        return false
    }

    var isOnDeviceIntelligenceAvailable: Bool {
        Self.isSystemModelAvailable
    }

    var unavailabilityReason: String? {
        #if canImport(FoundationModels)
        switch SystemLanguageModel.default.availability {
        case .available:
            return nil
        case .unavailable(.deviceNotEligible):
            return "Apple Intelligence is not supported on this Mac."
        case .unavailable(.appleIntelligenceNotEnabled):
            return "Enable Apple Intelligence in System Settings to use this feature."
        case .unavailable(.modelNotReady):
            return "Apple Intelligence model is not installed yet or is still downloading."
        case .unavailable:
            return "Apple Intelligence is currently unavailable on this Mac."
        }
        #else
        return "Apple Intelligence is not available on this macOS version."
        #endif
    }

    var availabilityLabel: String {
        isOnDeviceIntelligenceAvailable ? "Apple Intelligence Ready" : "Apple Intelligence Not Installed"
    }

    static func looksLikeAIPrompt(_ rawText: String) -> Bool {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()

        if trimmed.contains("?") { return true }

        let commandPrefixes = [
            "open ", "launch ", "start ", "run ",
            "create ", "make ", "new folder", "folder ",
            "add ", "move ", "put ",
            "hide ", "unhide ", "show ", "restore ",
            "list ", "find ", "search ", "tell ", "explain ",
            "what ", "how ", "why ", "who ", "where ", "when ", "which ", "can you",
            "switch ", "turn ", "enable ", "disable ", "set ", "change ",
            "refresh", "organize", "help", "hi", "hello", "hey"
        ]
        if commandPrefixes.contains(where: { lower.hasPrefix($0) || lower == $0.trimmingCharacters(in: .whitespaces) }) {
            return true
        }

        let words = trimmed.split(whereSeparator: { $0.isWhitespace })
        return words.count >= 3
    }

    func clearConversation() {
        activeTask?.cancel()
        activeTask = nil
        isThinking = false
        messages.removeAll()
        #if canImport(FoundationModels)
        session = nil
        #endif
    }

    func send(_ rawPrompt: String) {
        let prompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }

        isChatPresented = true
        messages.append(SiriAIMessage(role: .user, text: prompt))

        let assistantMessageID = UUID()
        messages.append(SiriAIMessage(id: assistantMessageID, role: .assistant, text: ""))
        isThinking = true

        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isThinking = false }

            // Fast-path direct Launchpad management commands work instantly in all modes.
            if let localResult = self.tryExecuteDirectLaunchpadCommand(prompt) {
                self.updateMessage(id: assistantMessageID, text: localResult.reply, actionBadge: localResult.badge)
                return
            }

            #if canImport(FoundationModels)
            if case .available = SystemLanguageModel.default.availability {
                do {
                    let activeSession = self.ensureSession()
                    let stream = activeSession.streamResponse(to: prompt)
                    var latestText = ""
                    for try await partial in stream {
                        if Task.isCancelled { return }
                        latestText = partial.content
                        self.updateMessage(id: assistantMessageID, text: latestText, actionBadge: nil)
                    }
                    if latestText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.updateMessage(id: assistantMessageID, text: "Done.", actionBadge: nil)
                    }
                    return
                } catch {
                    if Task.isCancelled { return }
                    self.updateMessage(
                        id: assistantMessageID,
                        text: "Apple Intelligence ran into an issue: \(error.localizedDescription)",
                        actionBadge: nil
                    )
                    return
                }
            }
            #endif

            // Apple Intelligence model is required
            self.updateMessage(
                id: assistantMessageID,
                text: self.unavailabilityReason ?? "Apple Intelligence is not installed or enabled on this Mac.",
                actionBadge: nil
            )
        }
    }

    private func updateMessage(id: UUID, text: String, actionBadge: String?) {
        guard let idx = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[idx].text = text
        if let actionBadge {
            messages[idx].actionBadge = actionBadge
        }
    }

    // MARK: - AppStore Helpers (shared by local commands & FoundationModels Tools)

    func findBestApp(matching query: String) -> AppInfo? {
        guard let appStore else { return nil }
        let target = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !target.isEmpty else { return nil }

        if let exact = appStore.apps.first(where: { $0.name.lowercased() == target }) {
            return exact
        }
        if let prefix = appStore.apps.first(where: { $0.name.lowercased().hasPrefix(target) }) {
            return prefix
        }
        return appStore.apps.first(where: { $0.name.lowercased().contains(target) })
    }

    func openApp(named name: String) -> (success: Bool, message: String, badge: String?) {
        guard let app = findBestApp(matching: name) else {
            return (false, "I could not find an installed app matching \"\(name)\".", nil)
        }
        AppDelegate.shared?.hideWindow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            _ = NSWorkspace.shared.open(app.url)
        }
        return (true, "Opening \(app.name).", "Opened \(app.name)")
    }

    func createFolder(named folderName: String, appNames: [String]) -> (success: Bool, message: String, badge: String?) {
        guard let appStore else { return (false, "Launchpad store is unavailable.", nil) }
        let matched = appNames.compactMap { findBestApp(matching: $0) }
        var seen = Set<String>()
        let uniqueApps = matched.filter { seen.insert($0.url.path).inserted }
        guard !uniqueApps.isEmpty else {
            return (false, "I could not match any installed apps from: \(appNames.joined(separator: ", ")).", nil)
        }
        let cleanName = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = cleanName.isEmpty ? "Untitled" : cleanName
        pushUndoSnapshot(label: "Before creating \(finalName)")
        _ = appStore.createFolder(with: uniqueApps, name: finalName)
        let namesList = uniqueApps.map(\.name).joined(separator: ", ")
        return (true, "Created folder \"\(finalName)\" with \(namesList).", "Created \(finalName)")
    }

    func addApp(named appName: String, toFolderNamed folderName: String) -> (success: Bool, message: String, badge: String?) {
        guard let appStore else { return (false, "Launchpad store is unavailable.", nil) }
        guard let app = findBestApp(matching: appName) else {
            return (false, "I could not find an app matching \"\(appName)\".", nil)
        }
        let lowerFolder = folderName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let folder = appStore.folders.first(where: { $0.name.lowercased() == lowerFolder })
                ?? appStore.folders.first(where: { $0.name.lowercased().contains(lowerFolder) }) else {
            return (false, "I could not find a folder named \"\(folderName)\".", nil)
        }
        pushUndoSnapshot(label: "Before moving \(app.name) to \(folder.name)")
        appStore.addAppToFolder(app, folder: folder)
        return (true, "Added \(app.name) to \(folder.name).", "Moved to \(folder.name)")
    }

    func removeApp(named appName: String, fromFolderNamed folderName: String) -> (success: Bool, message: String, badge: String?) {
        guard let appStore else { return (false, "Launchpad store is unavailable.", nil) }
        let lowerFolder = folderName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let folder = appStore.folders.first(where: { $0.name.lowercased() == lowerFolder })
                ?? appStore.folders.first(where: { $0.name.lowercased().contains(lowerFolder) }) else {
            return (false, "I could not find a folder named \"\(folderName)\".", nil)
        }
        let lowerApp = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let app = folder.apps.first(where: { $0.name.lowercased() == lowerApp })
                ?? folder.apps.first(where: { $0.name.lowercased().contains(lowerApp) }) else {
            return (false, "I could not find \"\(appName)\" inside \(folder.name).", nil)
        }
        pushUndoSnapshot(label: "Before removing \(app.name) from \(folder.name)")
        appStore.removeAppFromFolder(app, folder: folder)
        return (true, "Removed \(app.name) from \(folder.name).", "Removed \(app.name)")
    }

    func renameFolder(named oldName: String, to newName: String) -> (success: Bool, message: String, badge: String?) {
        guard let appStore else { return (false, "Launchpad store is unavailable.", nil) }
        let lowerOld = oldName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let folder = appStore.folders.first(where: { $0.name.lowercased() == lowerOld })
                ?? appStore.folders.first(where: { $0.name.lowercased().contains(lowerOld) }) else {
            return (false, "I could not find a folder named \"\(oldName)\".", nil)
        }
        let cleanNew = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanNew.isEmpty else {
            return (false, "Please provide a non-empty new folder name.", nil)
        }
        pushUndoSnapshot(label: "Before renaming \(folder.name)")
        appStore.renameFolder(folder, newName: cleanNew)
        return (true, "Renamed folder \"\(folder.name)\" to \"\(cleanNew)\".", "Renamed Folder")
    }

    func dissolveFolder(named folderName: String) -> (success: Bool, message: String, badge: String?) {
        guard let appStore else { return (false, "Launchpad store is unavailable.", nil) }
        let lowerFolder = folderName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let folder = appStore.folders.first(where: { $0.name.lowercased() == lowerFolder })
                ?? appStore.folders.first(where: { $0.name.lowercased().contains(lowerFolder) }) else {
            return (false, "I could not find a folder named \"\(folderName)\".", nil)
        }
        pushUndoSnapshot(label: "Before ungrouping \(folder.name)")
        let ok = appStore.dissolveFolder(folder)
        return ok
            ? (true, "Ungrouped \"\(folder.name)\" and moved its apps back to the grid.", "Ungrouped \(folder.name)")
            : (false, "Could not ungroup \"\(folder.name)\".", nil)
    }

    func moveItem(named itemName: String, toPage pageNumber: Int) -> (success: Bool, message: String, badge: String?) {
        guard let appStore else { return (false, "Launchpad store is unavailable.", nil) }
        let lower = itemName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let item = appStore.items.first(where: { $0.name.lowercased() == lower })
                ?? appStore.items.first(where: { $0.name.lowercased().contains(lower) }) else {
            return (false, "I could not find \"\(itemName)\" on your Launchpad grid.", nil)
        }
        let itemsPerPage = max(1, appStore.gridColumnsPerPage * appStore.gridRowsPerPage)
        let clampedPage = max(1, pageNumber)
        let targetIndex = (clampedPage - 1) * itemsPerPage
        pushUndoSnapshot(label: "Before moving \(item.name) to page \(clampedPage)")
        appStore.moveItemAcrossPagesWithCascade(item: item, to: targetIndex)
        appStore.currentPage = clampedPage - 1
        return (true, "Moved \(item.name) to page \(clampedPage).", "Moved to Page \(clampedPage)")
    }

    // MARK: - Layout Memory & Undo / Revert

    private func captureCurrentSnapshot(label: String) -> AILayoutSnapshot? {
        guard let appStore else { return nil }
        let entries: [AILayoutSnapshot.Entry] = appStore.items.map { item in
            switch item {
            case .app(let app):
                return .app(path: app.url.path)
            case .folder(let folder):
                return .folder(id: folder.id, name: folder.name, appPaths: folder.apps.map { $0.url.path })
            case .empty(let token):
                return .empty(token: token)
            case .missingApp(let placeholder):
                return .empty(token: placeholder.id)
            }
        }
        return AILayoutSnapshot(label: label, savedAt: Date(), entries: entries)
    }

    private func pushUndoSnapshot(label: String) {
        guard let snap = captureCurrentSnapshot(label: label) else { return }
        undoStack.append(snap)
        if undoStack.count > 15 {
            undoStack.removeFirst(undoStack.count - 15)
        }
    }

    private func applySnapshot(_ snapshot: AILayoutSnapshot) -> Bool {
        guard let appStore else { return false }
        let appsByPath = Dictionary(uniqueKeysWithValues: appStore.apps.map { ($0.url.path, $0) })
        var newFolders: [FolderInfo] = []
        var newItems: [LaunchpadItem] = []

        for entry in snapshot.entries {
            switch entry {
            case .app(let path):
                if let app = appsByPath[path] {
                    newItems.append(.app(app))
                }
            case .folder(let id, let name, let appPaths):
                let folderApps = appPaths.compactMap { appsByPath[$0] }
                if !folderApps.isEmpty {
                    let folder = FolderInfo(id: id, name: name, apps: folderApps)
                    newFolders.append(folder)
                    newItems.append(.folder(folder))
                }
            case .empty(let token):
                newItems.append(.empty(token))
            }
        }

        appStore.folders = newFolders
        appStore.items = newItems
        appStore.saveAllOrder()
        appStore.triggerGridRefresh()
        return true
    }

    private func loadRememberedLayouts() -> [AILayoutSnapshot] {
        guard let data = UserDefaults.standard.data(forKey: Self.rememberedLayoutsKey),
              let decoded = try? JSONDecoder().decode([AILayoutSnapshot].self, from: data) else {
            return []
        }
        return decoded
    }

    private func saveRememberedLayouts(_ layouts: [AILayoutSnapshot]) {
        if layouts.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.rememberedLayoutsKey)
        } else if let data = try? JSONEncoder().encode(layouts) {
            UserDefaults.standard.set(data, forKey: Self.rememberedLayoutsKey)
        }
    }

    func rememberCurrentLayout(label: String) -> (success: Bool, message: String, badge: String?) {
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalLabel = cleanLabel.isEmpty ? "Current Layout" : cleanLabel
        guard let snapshot = captureCurrentSnapshot(label: finalLabel) else {
            return (false, "Could not capture the current Launchpad layout.", nil)
        }
        var stored = loadRememberedLayouts()
        stored.removeAll { $0.label.lowercased() == finalLabel.lowercased() }
        stored.append(snapshot)
        saveRememberedLayouts(stored)
        return (true, "Remembered your current layout as \"\(finalLabel)\". You can ask me to restore or forget it anytime.", "Remembered \(finalLabel)")
    }

    func recallLayoutMemory(label: String?, restore: Bool) -> (success: Bool, message: String, badge: String?) {
        let stored = loadRememberedLayouts()
        guard !stored.isEmpty else {
            return (false, "I do not have any remembered layouts in memory right now.", nil)
        }
        if !restore {
            let names = stored.map { "\"\($0.label)\"" }.joined(separator: ", ")
            return (true, "Remembered layouts in memory (\(stored.count)): \(names). Ask me to restore or forget any of them.", "Memory")
        }
        let target: AILayoutSnapshot? = {
            if let label, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let lower = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return stored.first(where: { $0.label.lowercased() == lower })
                    ?? stored.first(where: { $0.label.lowercased().contains(lower) })
            }
            return stored.last
        }()
        guard let snap = target else {
            return (false, "I could not find a remembered layout matching \"\(label ?? "")\".", nil)
        }
        pushUndoSnapshot(label: "Before restoring \(snap.label)")
        _ = applySnapshot(snap)
        return (true, "Restored your remembered layout \"\(snap.label)\".", "Restored \(snap.label)")
    }

    func forgetLayoutMemory(label: String?) -> (success: Bool, message: String, badge: String?) {
        var stored = loadRememberedLayouts()
        guard !stored.isEmpty else {
            return (true, "Layout memory is already empty.", "Memory Cleared")
        }
        let clean = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if clean.isEmpty || clean.lowercased() == "all" || clean.lowercased() == "everything" {
            saveRememberedLayouts([])
            return (true, "Forgot all remembered layouts from memory.", "Memory Cleared")
        }
        let lower = clean.lowercased()
        let before = stored.count
        stored.removeAll { $0.label.lowercased() == lower || $0.label.lowercased().contains(lower) }
        saveRememberedLayouts(stored)
        if stored.count < before {
            return (true, "Forgot \"\(clean)\" from memory.", "Forgot \(clean)")
        }
        return (false, "I did not find a remembered layout matching \"\(clean)\".", nil)
    }

    func revertLastChange() -> (success: Bool, message: String, badge: String?) {
        guard let previous = undoStack.popLast() else {
            return (false, "There are no recent AI layout changes to revert.", nil)
        }
        _ = applySnapshot(previous)
        return (true, "Reverted the last change (\(previous.label)).", "Reverted")
    }

    func setAppHidden(named appName: String, hidden: Bool) -> (success: Bool, message: String, badge: String?) {
        guard let appStore else { return (false, "Launchpad store is unavailable.", nil) }
        guard let app = findBestApp(matching: appName) else {
            return (false, "I could not find an app matching \"\(appName)\".", nil)
        }
        if hidden {
            appStore.hideApp(app)
            return (true, "Hidden \(app.name) from Launchpad.", "Hidden \(app.name)")
        } else {
            appStore.unhideApp(path: app.url.path)
            return (true, "Restored \(app.name) to Launchpad.", "Shown \(app.name)")
        }
    }

    func listSummary(kind: String) -> String {
        guard let appStore else { return "Launchpad data is unavailable." }
        let lower = kind.lowercased()
        if lower.contains("folder") {
            if appStore.folders.isEmpty {
                return "You do not have any folders in Launchpad yet."
            }
            let lines = appStore.folders.map { "\($0.name) (\($0.apps.count) apps)" }
            return "You have \(appStore.folders.count) folders: \(lines.joined(separator: ", "))."
        }
        let visibleCount = appStore.apps.count - appStore.hiddenAppPaths.count
        let sample = appStore.apps.prefix(12).map(\.name).joined(separator: ", ")
        return "You have \(visibleCount) visible apps and \(appStore.folders.count) folders. Sample apps: \(sample)."
    }

    func applySettingAction(_ action: String) -> (success: Bool, message: String, badge: String?) {
        guard let appStore else { return (false, "Launchpad store is unavailable.", nil) }
        let lower = action.lowercased()
        if lower.contains("dark") {
            appStore.effectiveAppearancePreference = .dark
            return (true, "Switched to Dark appearance.", "Dark Mode")
        }
        if lower.contains("light") {
            appStore.effectiveAppearancePreference = .light
            return (true, "Switched to Light appearance.", "Light Mode")
        }
        if lower.contains("window") {
            appStore.isFullscreenMode = false
            return (true, "Switched to Windowed Mode.", "Windowed Mode")
        }
        if lower.contains("full") || lower.contains("classic") {
            appStore.isFullscreenMode = true
            return (true, "Switched to Classic Fullscreen Mode.", "Fullscreen Mode")
        }
        if lower.contains("backup") || lower.contains("back up") {
            appStore.requestedSettingsSectionRawValue = "backup"
            appStore.isSetting = true
            isChatPresented = false
            return (true, "Opened Settings -> Backup. You can export or restore a Full Backup (layouts, settings, custom icons, and window size/position), a Launchpad Manager (.lmy) layout, or a System Launchpad Database Folder.", "Opened Backup")
        }
        if lower.contains("shortcut") {
            appStore.requestedSettingsSectionRawValue = "shortcuts"
            appStore.isSetting = true
            isChatPresented = false
            return (true, "Opened Settings -> Shortcuts.", "Opened Shortcuts")
        }
        if lower.contains("appearance") {
            appStore.requestedSettingsSectionRawValue = "appearance"
            appStore.isSetting = true
            isChatPresented = false
            return (true, "Opened Settings -> Appearance.", "Opened Appearance")
        }
        if lower.contains("update") {
            appStore.requestedSettingsSectionRawValue = "updates"
            appStore.isSetting = true
            isChatPresented = false
            return (true, "Opened Settings -> Updates.", "Opened Updates")
        }
        if lower.contains("setting") {
            appStore.isSetting = true
            isChatPresented = false
            return (true, "Opened Settings.", "Settings")
        }
        if lower.contains("refresh") || lower.contains("scan") {
            appStore.refresh()
            return (true, "Refreshed your Launchpad apps.", "Refreshed")
        }
        return (false, "Unrecognized setting action: \(action).", nil)
    }

    // MARK: - Direct Local Command Parser

    private func tryExecuteDirectLaunchpadCommand(_ prompt: String) -> (reply: String, badge: String?)? {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        // Open / Launch app
        for prefix in ["open ", "launch ", "start "] {
            if lower.hasPrefix(prefix) {
                let target = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if target.lowercased() == "settings" || target.lowercased() == "preferences" {
                    let res = applySettingAction("settings")
                    return (res.message, res.badge)
                }
                if !target.isEmpty, findBestApp(matching: target) != nil {
                    let res = openApp(named: target)
                    return (res.message, res.badge)
                }
            }
        }

        // Create folder <name> with <app1, app2>
        if let range = lower.range(of: "create folder ") ?? lower.range(of: "make folder ") ?? lower.range(of: "new folder ") {
            let rest = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let withRange = rest.range(of: " with ", options: .caseInsensitive) {
                let folderName = String(rest[..<withRange.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                let appsPart = String(rest[withRange.upperBound...])
                let appNames = appsPart
                    .replacingOccurrences(of: " and ", with: ",", options: .caseInsensitive)
                    .split(separator: ",")
                    .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")) }
                    .filter { !$0.isEmpty }
                let res = createFolder(named: folderName, appNames: appNames)
                return (res.message, res.badge)
            }
        }

        // Hide / Unhide app
        if lower.hasPrefix("hide ") {
            let target = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !target.isEmpty {
                let res = setAppHidden(named: target, hidden: true)
                return (res.message, res.badge)
            }
        }
        if lower.hasPrefix("unhide ") || lower.hasPrefix("show ") {
            let dropCount = lower.hasPrefix("unhide ") ? 7 : 5
            let target = String(trimmed.dropFirst(dropCount)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !target.isEmpty, findBestApp(matching: target) != nil {
                let res = setAppHidden(named: target, hidden: false)
                return (res.message, res.badge)
            }
        }

        // Appearance / Mode / Refresh
        if lower.contains("dark mode") || lower.contains("dark theme") {
            let res = applySettingAction("dark")
            return (res.message, res.badge)
        }
        if lower.contains("light mode") || lower.contains("light theme") {
            let res = applySettingAction("light")
            return (res.message, res.badge)
        }
        if lower.contains("windowed mode") {
            let res = applySettingAction("windowed")
            return (res.message, res.badge)
        }
        if lower.contains("fullscreen mode") || lower.contains("full screen mode") || lower.contains("classic mode") {
            let res = applySettingAction("fullscreen")
            return (res.message, res.badge)
        }
        if lower.contains("revert") || lower == "undo" || lower == "undo that" || lower.contains("undo last") {
            let res = revertLastChange()
            return (res.message, res.badge)
        }
        if lower.contains("remember") && lower.contains("layout") {
            var label = "Current Layout"
            if let asRange = trimmed.range(of: " as ", options: .caseInsensitive) {
                label = String(trimmed[asRange.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "\"' .!?"))
            }
            let res = rememberCurrentLayout(label: label)
            return (res.message, res.badge)
        }
        if lower.contains("forget") && (lower.contains("layout") || lower.contains("memory") || lower.contains("everything") || lower.contains("it")) {
            let res = forgetLayoutMemory(label: nil)
            return (res.message, res.badge)
        }
        if lower.contains("backup") || lower.contains("back up") || lower.contains("export layout") || lower.contains("restore layout") {
            let res = applySettingAction("backup")
            return (res.message, res.badge)
        }
        if lower == "refresh" || lower == "refresh apps" || lower == "rescan apps" {
            let res = applySettingAction("refresh")
            return (res.message, res.badge)
        }
        if lower == "list folders" || lower == "list my folders" || lower == "show my folders" {
            return (listSummary(kind: "folders"), "Folders")
        }
        if lower.contains("how many apps") || lower == "list apps" {
            return (listSummary(kind: "apps"), "Apps")
        }

        return nil
    }

    // MARK: - Apple FoundationModels Session & Tools

    #if canImport(FoundationModels)
    private func ensureSession() -> LanguageModelSession {
        if let existing = session { return existing }
        let tools: [any Tool] = [
            OpenAppTool(manager: self),
            CreateFolderTool(manager: self),
            AddAppToFolderTool(manager: self),
            RemoveAppFromFolderTool(manager: self),
            RenameFolderTool(manager: self),
            DissolveFolderTool(manager: self),
            MoveItemToPageTool(manager: self),
            HideAppTool(manager: self),
            ListLaunchpadTool(manager: self),
            RememberLayoutTool(manager: self),
            RecallLayoutMemoryTool(manager: self),
            ForgetLayoutMemoryTool(manager: self),
            RevertLastChangeTool(manager: self),
            SwitchLaunchpadSettingTool(manager: self)
        ]
        let instructions = """
        You are BadLauncher's on-device Launchpad Organizer Assistant, powered by Apple Intelligence on macOS.
        Your primary role is to help the user organize, manage, and navigate their Launchpad:
        - Open apps, create folders, add or remove apps from folders, rename folders, ungroup/dissolve folders, move apps or folders to specific pages, and hide/unhide apps.
        - Layout Memory: You can remember the user's current Launchpad layout in persistent memory (rememberLayout), recall or restore remembered layouts (recallLayoutMemory), and forget layouts when asked (forgetLayoutMemory).
        - Undo / Revert: Every layout change you make is automatically snapshotted, so when the user asks to revert or undo changes, call revertLastChange.
        - Backups & Restore (Settings -> Backup): BadLauncher supports Full Backup (layouts, settings, custom icons, window size/position), Launchpad Manager (.lmy) import/export, and System Launchpad Database Folder (db, db-shm, db-wal) import/export. Call changeLaunchpadSetting with action "backup" whenever the user asks to back up, export, or restore their Launchpad.
        - Settings tabs: general, appearance, shortcuts, backup, updates, about (openable via changeLaunchpadSetting).
        Keep responses concise, helpful, and action-oriented. Always use your tools to perform Launchpad actions instead of saying you cannot do them.
        """
        let created = LanguageModelSession(tools: tools, instructions: instructions)
        session = created
        return created
    }
    #endif
}

#if canImport(FoundationModels)
private struct OpenAppTool: Tool {
    let name = "openApp"
    let description = "Opens an installed macOS application by name."
    unowned let manager: SiriAIManager

    @Generable
    struct Arguments {
        @Guide(description: "The name of the application to open, such as Safari, Notes, or Terminal.")
        var appName: String
    }

    func call(arguments: Arguments) async throws -> String {
        let result = await MainActor.run {
            manager.openApp(named: arguments.appName)
        }
        return result.message
    }
}

private struct CreateFolderTool: Tool {
    let name = "createFolder"
    let description = "Creates a new Launchpad folder containing the specified apps."
    unowned let manager: SiriAIManager

    @Generable
    struct Arguments {
        @Guide(description: "The name for the new folder.")
        var folderName: String
        @Guide(description: "List of app names to place inside the new folder.")
        var appNames: [String]
    }

    func call(arguments: Arguments) async throws -> String {
        let result = await MainActor.run {
            manager.createFolder(named: arguments.folderName, appNames: arguments.appNames)
        }
        return result.message
    }
}

private struct AddAppToFolderTool: Tool {
    let name = "addAppToFolder"
    let description = "Adds an installed app to an existing Launchpad folder."
    unowned let manager: SiriAIManager

    @Generable
    struct Arguments {
        @Guide(description: "The name of the app to move.")
        var appName: String
        @Guide(description: "The name of the existing folder.")
        var folderName: String
    }

    func call(arguments: Arguments) async throws -> String {
        let result = await MainActor.run {
            manager.addApp(named: arguments.appName, toFolderNamed: arguments.folderName)
        }
        return result.message
    }
}

private struct HideAppTool: Tool {
    let name = "setAppHidden"
    let description = "Hides or unhides an app in Launchpad."
    unowned let manager: SiriAIManager

    @Generable
    struct Arguments {
        @Guide(description: "The name of the app.")
        var appName: String
        @Guide(description: "True to hide the app, false to restore/unhide it.")
        var hidden: Bool
    }

    func call(arguments: Arguments) async throws -> String {
        let result = await MainActor.run {
            manager.setAppHidden(named: arguments.appName, hidden: arguments.hidden)
        }
        return result.message
    }
}

private struct ListLaunchpadTool: Tool {
    let name = "listLaunchpad"
    let description = "Lists the user's installed apps or Launchpad folders."
    unowned let manager: SiriAIManager

    @Generable
    struct Arguments {
        @Guide(description: "Either 'apps' or 'folders'.")
        var kind: String
    }

    func call(arguments: Arguments) async throws -> String {
        await MainActor.run {
            manager.listSummary(kind: arguments.kind)
        }
    }
}

private struct SwitchLaunchpadSettingTool: Tool {
    let name = "changeLaunchpadSetting"
    let description = "Changes Launchpad appearance (dark/light), mode (windowed/fullscreen), opens Settings/Backup/Shortcuts/Appearance/Updates, or refreshes apps."
    unowned let manager: SiriAIManager

    @Generable
    struct Arguments {
        @Guide(description: "Action: 'dark', 'light', 'windowed', 'fullscreen', 'backup', 'appearance', 'shortcuts', 'updates', 'settings', or 'refresh'.")
        var action: String
    }

    func call(arguments: Arguments) async throws -> String {
        let result = await MainActor.run {
            manager.applySettingAction(arguments.action)
        }
        return result.message
    }
}

private struct RemoveAppFromFolderTool: Tool {
    let name = "removeAppFromFolder"
    let description = "Removes an app from a Launchpad folder and puts it back on the main grid."
    unowned let manager: SiriAIManager

    @Generable
    struct Arguments {
        @Guide(description: "The name of the app to remove.")
        var appName: String
        @Guide(description: "The name of the folder currently containing the app.")
        var folderName: String
    }

    func call(arguments: Arguments) async throws -> String {
        let result = await MainActor.run {
            manager.removeApp(named: arguments.appName, fromFolderNamed: arguments.folderName)
        }
        return result.message
    }
}

private struct RenameFolderTool: Tool {
    let name = "renameFolder"
    let description = "Renames an existing Launchpad folder."
    unowned let manager: SiriAIManager

    @Generable
    struct Arguments {
        @Guide(description: "Current name of the folder.")
        var oldName: String
        @Guide(description: "New name for the folder.")
        var newName: String
    }

    func call(arguments: Arguments) async throws -> String {
        let result = await MainActor.run {
            manager.renameFolder(named: arguments.oldName, to: arguments.newName)
        }
        return result.message
    }
}

private struct DissolveFolderTool: Tool {
    let name = "dissolveFolder"
    let description = "Ungroups/dissolves a Launchpad folder, moving all of its apps back onto the main grid."
    unowned let manager: SiriAIManager

    @Generable
    struct Arguments {
        @Guide(description: "The name of the folder to ungroup.")
        var folderName: String
    }

    func call(arguments: Arguments) async throws -> String {
        let result = await MainActor.run {
            manager.dissolveFolder(named: arguments.folderName)
        }
        return result.message
    }
}

private struct MoveItemToPageTool: Tool {
    let name = "moveItemToPage"
    let description = "Moves an app or folder on the Launchpad grid to a specific 1-based page number."
    unowned let manager: SiriAIManager

    @Generable
    struct Arguments {
        @Guide(description: "The name of the app or folder to move.")
        var itemName: String
        @Guide(description: "1-based destination page number, such as 1 or 2.")
        var pageNumber: Int
    }

    func call(arguments: Arguments) async throws -> String {
        let result = await MainActor.run {
            manager.moveItem(named: arguments.itemName, toPage: arguments.pageNumber)
        }
        return result.message
    }
}

private struct RememberLayoutTool: Tool {
    let name = "rememberLayout"
    let description = "Saves the user's current Launchpad layout into persistent AI memory under a label."
    unowned let manager: SiriAIManager

    @Generable
    struct Arguments {
        @Guide(description: "A short name for this remembered layout, e.g. 'Current Layout' or 'Work'.")
        var label: String
    }

    func call(arguments: Arguments) async throws -> String {
        let result = await MainActor.run {
            manager.rememberCurrentLayout(label: arguments.label)
        }
        return result.message
    }
}

private struct RecallLayoutMemoryTool: Tool {
    let name = "recallLayoutMemory"
    let description = "Lists remembered layouts in AI memory, or restores a specific remembered layout."
    unowned let manager: SiriAIManager

    @Generable
    struct Arguments {
        @Guide(description: "Optional label of the remembered layout. Leave empty to list all or restore the most recent.")
        var label: String
        @Guide(description: "True to restore the layout onto Launchpad, false to just list remembered layouts.")
        var restore: Bool
    }

    func call(arguments: Arguments) async throws -> String {
        let result = await MainActor.run {
            manager.recallLayoutMemory(label: arguments.label.isEmpty ? nil : arguments.label, restore: arguments.restore)
        }
        return result.message
    }
}

private struct ForgetLayoutMemoryTool: Tool {
    let name = "forgetLayoutMemory"
    let description = "Forgets a specific remembered layout or clears all remembered layouts from AI memory."
    unowned let manager: SiriAIManager

    @Generable
    struct Arguments {
        @Guide(description: "The label to forget, or 'all' to forget all remembered layouts.")
        var label: String
    }

    func call(arguments: Arguments) async throws -> String {
        let result = await MainActor.run {
            manager.forgetLayoutMemory(label: arguments.label.isEmpty ? nil : arguments.label)
        }
        return result.message
    }
}

private struct RevertLastChangeTool: Tool {
    let name = "revertLastChange"
    let description = "Undoes/reverts the last Launchpad layout change performed by the AI assistant."
    unowned let manager: SiriAIManager

    @Generable
    struct Arguments {
        @Guide(description: "Always pass true to revert the most recent AI layout change.")
        var confirm: Bool
    }

    func call(arguments: Arguments) async throws -> String {
        let result = await MainActor.run {
            manager.revertLastChange()
        }
        return result.message
    }
}
#endif
