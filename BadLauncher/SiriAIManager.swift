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

@MainActor
final class SiriAIManager: ObservableObject {
    @Published var messages: [SiriAIMessage] = []
    @Published var isThinking: Bool = false
    @Published var isChatPresented: Bool = false

    private weak var appStore: AppStore?
    private var activeTask: Task<Void, Never>?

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
        appStore.addAppToFolder(app, folder: folder)
        return (true, "Added \(app.name) to \(folder.name).", "Moved to \(folder.name)")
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
        if lower.contains("setting") {
            appStore.isSetting = true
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
            HideAppTool(manager: self),
            ListLaunchpadTool(manager: self),
            SwitchLaunchpadSettingTool(manager: self)
        ]
        let instructions = """
        You are an on-device AI assistant powered by Apple Intelligence inside BadLauncher on macOS.
        Help the user open applications, organize folders, hide or restore apps, adjust Launchpad appearance or mode, and answer brief helpful questions.
        Keep responses concise, friendly, and clear. Always use your tools when the user asks to open an app, manage folders, inspect their apps/folders, or change Launchpad settings.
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
    let description = "Changes Launchpad appearance (dark/light), mode (windowed/fullscreen), opens Settings, or refreshes apps."
    unowned let manager: SiriAIManager

    @Generable
    struct Arguments {
        @Guide(description: "Action: 'dark', 'light', 'windowed', 'fullscreen', 'settings', or 'refresh'.")
        var action: String
    }

    func call(arguments: Arguments) async throws -> String {
        let result = await MainActor.run {
            manager.applySettingAction(arguments.action)
        }
        return result.message
    }
}
#endif
