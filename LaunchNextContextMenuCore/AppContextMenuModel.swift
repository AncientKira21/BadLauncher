public enum AppContextMenuSurface: Equatable {
    case swiftUIMainGrid
    case coreAnimationMainGrid
    case coreAnimationFolderGrid
}

public enum AppContextMenuAppContainer: Equatable {
    case mainGrid
    case folder(id: String, isPinned: Bool)
}

public enum AppContextMenuTarget: Equatable {
    case app(container: AppContextMenuAppContainer)
    case folder
}

public enum AppContextMenuAction: Hashable {
    case openApp
    case showInLayout
    case showInFinder
    case addAppToDock
    case moveToPage(Int)
    case moveToNewPage
    case moveToFolder(id: String)
    case removeFromFolder
    case getInfo
    case renameApp
    case copyPath
    case removeQuarantine
    case hideApp
    case unhideApp
    case uninstallWithConfiguredTool
    case startBatchSelection
    case finishBatchSelection
    case pinToFolderQuickLaunchTop
    case unpinFromFolderQuickLaunchTop
    case launchFolderApp(path: String)
    case renameFolder
    case dissolveFolder
}

public enum AppContextMenuTitleKey: Equatable {
    case openApp
    case showInLayout
    case showInFinder
    case addAppToDock
    case moveTo
    case getInfo
    case renameApp
    case copyAppPath
    case removeQuarantineInTerminal
    case hideApp
    case unhideApp
    case uninstallWithConfiguredTool
    case batchSelectApps
    case finishBatchSelection
    case pinToFolderQuickLaunchTop
    case unpinFromFolderQuickLaunchTop
    case renameFolder
    case dissolveFolder
}

public enum AppContextMenuTitle: Equatable {
    case localized(AppContextMenuTitleKey)
    case verbatim(String)
}

public enum AppContextMenuRole: Equatable {
    case normal
    case destructive
}

public struct AppContextMenuItem: Equatable {
    public let action: AppContextMenuAction
    public let title: AppContextMenuTitle
    public let symbolName: String?
    public let role: AppContextMenuRole

    init(
        action: AppContextMenuAction,
        title: AppContextMenuTitle,
        symbolName: String?,
        role: AppContextMenuRole
    ) {
        self.action = action
        self.title = title
        self.symbolName = symbolName
        self.role = role
    }
}

public enum AppContextMenuEntry: Equatable {
    case action(AppContextMenuItem)
    case quickLaunch(AppContextMenuItem)
    case submenu(title: AppContextMenuTitle, entries: [AppContextMenuEntry])
    case separator

    public var item: AppContextMenuItem? {
        switch self {
        case .action(let item), .quickLaunch(let item):
            return item
        case .submenu, .separator:
            return nil
        }
    }
}

public struct AppContextMenuMoveFolderTarget: Equatable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct AppContextMenuQuickLaunchApp: Equatable {
    public let path: String
    public let name: String
    public let isPinned: Bool

    public init(path: String, name: String, isPinned: Bool) {
        self.path = path
        self.name = name
        self.isPinned = isPinned
    }
}

public struct AppContextMenuCapabilities: Equatable {
    public var canShowInLayout: Bool
    public var showQuarantineRemovalAction: Bool
    public var canUseConfiguredUninstallTool: Bool
    public var allowsBatchSelection: Bool
    public var isBatchSelectionActive: Bool
    public var folderQuickLaunchEnabled: Bool
    public var folderQuickLaunchPinningEnabled: Bool
    public var quickLaunchApps: [AppContextMenuQuickLaunchApp]
    /// A hidden app shown only as a search result. It has no layout position,
    /// so it offers Unhide instead of Hide, Show in Layout or batch selection.
    public var isHiddenApp: Bool
    public var pageCount: Int
    public var moveFolderTargets: [AppContextMenuMoveFolderTarget]

    public init(
        canShowInLayout: Bool = false,
        showQuarantineRemovalAction: Bool = false,
        canUseConfiguredUninstallTool: Bool = false,
        allowsBatchSelection: Bool = false,
        isBatchSelectionActive: Bool = false,
        folderQuickLaunchEnabled: Bool = false,
        folderQuickLaunchPinningEnabled: Bool = false,
        quickLaunchApps: [AppContextMenuQuickLaunchApp] = [],
        isHiddenApp: Bool = false,
        pageCount: Int = 1,
        moveFolderTargets: [AppContextMenuMoveFolderTarget] = []
    ) {
        self.canShowInLayout = canShowInLayout
        self.showQuarantineRemovalAction = showQuarantineRemovalAction
        self.canUseConfiguredUninstallTool = canUseConfiguredUninstallTool
        self.allowsBatchSelection = allowsBatchSelection
        self.isBatchSelectionActive = isBatchSelectionActive
        self.folderQuickLaunchEnabled = folderQuickLaunchEnabled
        self.folderQuickLaunchPinningEnabled = folderQuickLaunchPinningEnabled
        self.quickLaunchApps = quickLaunchApps
        self.isHiddenApp = isHiddenApp
        self.pageCount = pageCount
        self.moveFolderTargets = moveFolderTargets
    }
}

public enum AppContextMenuBuilder {
    public static func entries(
        for target: AppContextMenuTarget,
        surface: AppContextMenuSurface,
        capabilities: AppContextMenuCapabilities
    ) -> [AppContextMenuEntry] {
        let entries: [AppContextMenuEntry]
        switch target {
        case .app(let container):
            entries = appEntries(container: container, surface: surface, capabilities: capabilities)
        case .folder:
            entries = folderEntries(surface: surface, capabilities: capabilities)
        }
        return normalized(entries)
    }

    private static func appEntries(
        container: AppContextMenuAppContainer,
        surface: AppContextMenuSurface,
        capabilities: AppContextMenuCapabilities
    ) -> [AppContextMenuEntry] {
        var entries: [AppContextMenuEntry] = [
            plainItem(.openApp, .openApp),
            plainItem(.showInFinder, .showInFinder),
            plainItem(.addAppToDock, .addAppToDock)
        ]

        entries.append(.separator)

        if !capabilities.isHiddenApp {
            let moveSubmenuEntries = buildMoveToEntries(container: container, capabilities: capabilities)
            if !moveSubmenuEntries.isEmpty {
                entries.append(.submenu(title: .localized(.moveTo), entries: moveSubmenuEntries))
            }
        }

        entries.append(
            capabilities.isHiddenApp
                ? plainItem(.unhideApp, .unhideApp)
                : plainItem(.hideApp, .hideApp)
        )

        entries.append(.separator)
        entries.append(plainItem(.getInfo, .getInfo))
        entries.append(plainItem(.renameApp, .renameApp))

        return entries
    }

    private static func buildMoveToEntries(
        container: AppContextMenuAppContainer,
        capabilities: AppContextMenuCapabilities
    ) -> [AppContextMenuEntry] {
        var sub: [AppContextMenuEntry] = []

        var currentFolderID: String?
        if case .folder(let id, _) = container {
            currentFolderID = id
            sub.append(verbatimItem(.removeFromFolder, "Move out of Folder"))
            sub.append(.separator)
        }

        let totalPages = max(1, capabilities.pageCount)
        for page in 0..<totalPages {
            sub.append(verbatimItem(.moveToPage(page), "Page \(page + 1)"))
        }
        sub.append(verbatimItem(.moveToNewPage, "New Page"))

        let targetFolders = capabilities.moveFolderTargets.filter { $0.id != currentFolderID }
        if !targetFolders.isEmpty {
            sub.append(.separator)
            for folder in targetFolders {
                sub.append(verbatimItem(.moveToFolder(id: folder.id), folder.name))
            }
        }
        return normalized(sub)
    }

    private static func plainItem(
        _ action: AppContextMenuAction,
        _ titleKey: AppContextMenuTitleKey,
        role: AppContextMenuRole = .normal
    ) -> AppContextMenuEntry {
        .action(
            AppContextMenuItem(
                action: action,
                title: .localized(titleKey),
                symbolName: nil,
                role: role
            )
        )
    }

    private static func verbatimItem(
        _ action: AppContextMenuAction,
        _ title: String,
        role: AppContextMenuRole = .normal
    ) -> AppContextMenuEntry {
        .action(
            AppContextMenuItem(
                action: action,
                title: .verbatim(title),
                symbolName: nil,
                role: role
            )
        )
    }

    private static func folderEntries(
        surface: AppContextMenuSurface,
        capabilities: AppContextMenuCapabilities
    ) -> [AppContextMenuEntry] {
        var entries: [AppContextMenuEntry] = []

        if surface == .coreAnimationMainGrid, capabilities.folderQuickLaunchEnabled {
            let pinnedApps = capabilities.quickLaunchApps.filter(\.isPinned)
            let unpinnedApps = capabilities.quickLaunchApps.filter { !$0.isPinned }
            entries.append(contentsOf: pinnedApps.map { quickLaunchItem($0) })
            if !pinnedApps.isEmpty, !unpinnedApps.isEmpty {
                entries.append(.separator)
            }
            entries.append(contentsOf: unpinnedApps.map { quickLaunchItem($0) })
            if !capabilities.quickLaunchApps.isEmpty {
                entries.append(.separator)
            }
        }

        entries.append(item(.renameFolder, .renameFolder, symbol: "pencil"))
        entries.append(.separator)
        entries.append(
            item(
                .dissolveFolder,
                .dissolveFolder,
                symbol: "folder.badge.minus",
                role: .destructive
            )
        )
        return entries
    }

    private static func quickLaunchItem(_ app: AppContextMenuQuickLaunchApp) -> AppContextMenuEntry {
        .quickLaunch(
            AppContextMenuItem(
                action: .launchFolderApp(path: app.path),
                title: .verbatim(app.name),
                symbolName: app.isPinned ? "pin.fill" : nil,
                role: .normal
            )
        )
    }

    private static func item(
        _ action: AppContextMenuAction,
        _ titleKey: AppContextMenuTitleKey,
        symbol: String,
        role: AppContextMenuRole = .normal
    ) -> AppContextMenuEntry {
        .action(
            AppContextMenuItem(
                action: action,
                title: .localized(titleKey),
                symbolName: symbol,
                role: role
            )
        )
    }

    private static func normalized(_ entries: [AppContextMenuEntry]) -> [AppContextMenuEntry] {
        var result: [AppContextMenuEntry] = []
        for entry in entries {
            if entry == .separator, result.isEmpty || result.last == .separator {
                continue
            }
            result.append(entry)
        }
        if result.last == .separator {
            result.removeLast()
        }
        return result
    }
}

public enum AppContextMenuRuntimeTarget<App, Folder> {
    case app(App, folderID: String?)
    case folder(Folder)
}

extension AppContextMenuRuntimeTarget: Equatable where App: Equatable, Folder: Equatable {}

public enum AppContextMenuRoute<App, Folder> {
    case openApp(App)
    case showInLayout(App)
    case showInFinder(App)
    case addAppToDock(App)
    case moveToPage(App, fromFolderID: String?, page: Int)
    case moveToNewPage(App, fromFolderID: String?)
    case moveToFolder(App, fromFolderID: String?, folderID: String)
    case removeFromFolder(App, folderID: String)
    case getInfo(App)
    case renameApp(App)
    case copyPath(App)
    case removeQuarantine(App)
    case hideApp(App)
    case unhideApp(App)
    case uninstallWithConfiguredTool(App)
    case startBatchSelection
    case finishBatchSelection
    case pinToFolderQuickLaunchTop(App, folderID: String)
    case unpinFromFolderQuickLaunchTop(App, folderID: String)
    case launchFolderApp(path: String, folder: Folder)
    case renameFolder(Folder)
    case dissolveFolder(Folder)
}

extension AppContextMenuRoute: Equatable where App: Equatable, Folder: Equatable {}

@MainActor
public protocol AppContextMenuRouteHandling: AnyObject {
    associatedtype App
    associatedtype Folder

    func openApp(_ app: App)
    func showInLayout(_ app: App)
    func showInFinder(_ app: App)
    func addAppToDock(_ app: App)
    func moveToPage(_ app: App, fromFolderID: String?, page: Int)
    func moveToNewPage(_ app: App, fromFolderID: String?)
    func moveToFolder(_ app: App, fromFolderID: String?, folderID: String)
    func removeFromFolder(_ app: App, folderID: String)
    func getInfo(_ app: App)
    func renameApp(_ app: App)
    func copyPath(_ app: App)
    func removeQuarantine(_ app: App)
    func hideApp(_ app: App)
    func unhideApp(_ app: App)
    func uninstallWithConfiguredTool(_ app: App)
    func startBatchSelection()
    func finishBatchSelection()
    func pinToFolderQuickLaunchTop(_ app: App, folderID: String)
    func unpinFromFolderQuickLaunchTop(_ app: App, folderID: String)
    func launchFolderApp(path: String, folder: Folder)
    func renameFolder(_ folder: Folder)
    func dissolveFolder(_ folder: Folder)
}

public enum AppContextMenuRouter {
    public static func route<App, Folder>(
        action: AppContextMenuAction,
        target: AppContextMenuRuntimeTarget<App, Folder>
    ) -> AppContextMenuRoute<App, Folder>? {
        switch (action, target) {
        case (.openApp, .app(let app, _)):
            return .openApp(app)
        case (.showInLayout, .app(let app, _)):
            return .showInLayout(app)
        case (.showInFinder, .app(let app, _)):
            return .showInFinder(app)
        case (.addAppToDock, .app(let app, _)):
            return .addAppToDock(app)
        case (.moveToPage(let page), .app(let app, let folderID)):
            return .moveToPage(app, fromFolderID: folderID, page: page)
        case (.moveToNewPage, .app(let app, let folderID)):
            return .moveToNewPage(app, fromFolderID: folderID)
        case (.moveToFolder(let targetFolderID), .app(let app, let fromFolderID)):
            return .moveToFolder(app, fromFolderID: fromFolderID, folderID: targetFolderID)
        case (.removeFromFolder, .app(let app, let folderID)):
            guard let folderID else { return nil }
            return .removeFromFolder(app, folderID: folderID)
        case (.getInfo, .app(let app, _)):
            return .getInfo(app)
        case (.renameApp, .app(let app, _)):
            return .renameApp(app)
        case (.copyPath, .app(let app, _)):
            return .copyPath(app)
        case (.removeQuarantine, .app(let app, _)):
            return .removeQuarantine(app)
        case (.hideApp, .app(let app, _)):
            return .hideApp(app)
        case (.unhideApp, .app(let app, _)):
            return .unhideApp(app)
        case (.uninstallWithConfiguredTool, .app(let app, _)):
            return .uninstallWithConfiguredTool(app)
        case (.startBatchSelection, .app):
            return .startBatchSelection
        case (.finishBatchSelection, .app):
            return .finishBatchSelection
        case (.pinToFolderQuickLaunchTop, .app(let app, let folderID)):
            guard let folderID else { return nil }
            return .pinToFolderQuickLaunchTop(app, folderID: folderID)
        case (.unpinFromFolderQuickLaunchTop, .app(let app, let folderID)):
            guard let folderID else { return nil }
            return .unpinFromFolderQuickLaunchTop(app, folderID: folderID)
        case (.launchFolderApp(let path), .folder(let folder)):
            return .launchFolderApp(path: path, folder: folder)
        case (.renameFolder, .folder(let folder)):
            return .renameFolder(folder)
        case (.dissolveFolder, .folder(let folder)):
            return .dissolveFolder(folder)
        default:
            return nil
        }
    }

    @MainActor
    @discardableResult
    public static func dispatch<Handler: AppContextMenuRouteHandling>(
        action: AppContextMenuAction,
        target: AppContextMenuRuntimeTarget<Handler.App, Handler.Folder>,
        to handler: Handler
    ) -> Bool {
        guard let route = route(action: action, target: target) else { return false }
        dispatch(route: route, to: handler)
        return true
    }

    @MainActor
    public static func dispatch<Handler: AppContextMenuRouteHandling>(
        route: AppContextMenuRoute<Handler.App, Handler.Folder>,
        to handler: Handler
    ) {
        switch route {
        case .openApp(let app):
            handler.openApp(app)
        case .showInLayout(let app):
            handler.showInLayout(app)
        case .showInFinder(let app):
            handler.showInFinder(app)
        case .addAppToDock(let app):
            handler.addAppToDock(app)
        case .moveToPage(let app, let fromFolderID, let page):
            handler.moveToPage(app, fromFolderID: fromFolderID, page: page)
        case .moveToNewPage(let app, let fromFolderID):
            handler.moveToNewPage(app, fromFolderID: fromFolderID)
        case .moveToFolder(let app, let fromFolderID, let folderID):
            handler.moveToFolder(app, fromFolderID: fromFolderID, folderID: folderID)
        case .removeFromFolder(let app, let folderID):
            handler.removeFromFolder(app, folderID: folderID)
        case .getInfo(let app):
            handler.getInfo(app)
        case .renameApp(let app):
            handler.renameApp(app)
        case .copyPath(let app):
            handler.copyPath(app)
        case .removeQuarantine(let app):
            handler.removeQuarantine(app)
        case .hideApp(let app):
            handler.hideApp(app)
        case .unhideApp(let app):
            handler.unhideApp(app)
        case .uninstallWithConfiguredTool(let app):
            handler.uninstallWithConfiguredTool(app)
        case .startBatchSelection:
            handler.startBatchSelection()
        case .finishBatchSelection:
            handler.finishBatchSelection()
        case .pinToFolderQuickLaunchTop(let app, let folderID):
            handler.pinToFolderQuickLaunchTop(app, folderID: folderID)
        case .unpinFromFolderQuickLaunchTop(let app, let folderID):
            handler.unpinFromFolderQuickLaunchTop(app, folderID: folderID)
        case .launchFolderApp(let path, let folder):
            handler.launchFolderApp(path: path, folder: folder)
        case .renameFolder(let folder):
            handler.renameFolder(folder)
        case .dissolveFolder(let folder):
            handler.dissolveFolder(folder)
        }
    }
}

public struct AppContextMenuInvocation<App, Folder> {
    public let action: AppContextMenuAction
    public let target: AppContextMenuRuntimeTarget<App, Folder>

    public init(
        action: AppContextMenuAction,
        target: AppContextMenuRuntimeTarget<App, Folder>
    ) {
        self.action = action
        self.target = target
    }

    public var route: AppContextMenuRoute<App, Folder>? {
        AppContextMenuRouter.route(action: action, target: target)
    }

    @MainActor
    @discardableResult
    public func dispatch<Handler: AppContextMenuRouteHandling>(to handler: Handler) -> Bool
    where Handler.App == App, Handler.Folder == Folder {
        AppContextMenuRouter.dispatch(action: action, target: target, to: handler)
    }
}

extension AppContextMenuInvocation: Equatable where App: Equatable, Folder: Equatable {}
