import AppKit
import LaunchNextContextMenuCore

typealias AppContextMenuRuntimeTarget = LaunchNextContextMenuCore.AppContextMenuRuntimeTarget<AppInfo, FolderInfo>
typealias AppContextMenuRoute = LaunchNextContextMenuCore.AppContextMenuRoute<AppInfo, FolderInfo>
typealias AppContextMenuInvocation = LaunchNextContextMenuCore.AppContextMenuInvocation<AppInfo, FolderInfo>

extension AppContextMenuTitleKey {
    var defaultDisplayTitle: String {
        switch self {
        case .openApp: return "Open"
        case .showInFinder: return "Show in Finder"
        case .addAppToDock: return "Add App to Dock"
        case .moveTo: return "Move to"
        case .hideApp: return "Hide"
        case .unhideApp: return "Unhide"
        case .getInfo: return "Get Info"
        case .renameApp: return "Rename"
        default: return localizationKey.rawValue
        }
    }

    var localizationKey: LocalizationKey {
        switch self {
        case .openApp, .addAppToDock, .moveTo, .getInfo, .renameApp:
            return .contextMenuShowInFinder
        case .showInLayout:
            return .contextMenuShowInLayout
        case .showInFinder:
            return .contextMenuShowInFinder
        case .copyAppPath:
            return .contextMenuCopyAppPath
        case .removeQuarantineInTerminal:
            return .contextMenuRemoveQuarantineInTerminal
        case .hideApp:
            return .hiddenAppsAddButton
        case .unhideApp:
            return .hiddenAppsRemoveButton
        case .uninstallWithConfiguredTool:
            return .contextMenuUninstallWithConfiguredTool
        case .batchSelectApps:
            return .contextMenuBatchSelectApps
        case .finishBatchSelection:
            return .contextMenuFinishBatchSelection
        case .pinToFolderQuickLaunchTop:
            return .contextMenuPinToFolderQuickLaunchTop
        case .unpinFromFolderQuickLaunchTop:
            return .contextMenuUnpinFromFolderQuickLaunchTop
        case .renameFolder:
            return .contextMenuRenameFolder
        case .dissolveFolder:
            return .contextMenuDissolveFolder
        }
    }
}

struct AppContextMenuConfiguration {
    var localize: (AppContextMenuTitleKey) -> String = { $0.defaultDisplayTitle }
    var canShowInLayout = false
    var showQuarantineRemovalAction = false
    var canUseConfiguredUninstallTool = false
    var allowsBatchSelection = false
    var folderQuickLaunchEnabled = false
    var folderQuickLaunchPinningEnabled = false
    var orderedFolderQuickLaunchApps: (FolderInfo) -> [AppInfo] = { $0.apps }
    var isFolderQuickLaunchAppPinned: (FolderInfo, AppInfo) -> Bool = { folder, app in
        folder.pinnedAppPaths.contains(app.url.standardizedFileURL.path)
    }
    var isOpenFolderAppPinned: (AppInfo) -> Bool = { _ in false }
    /// Whether an app is a hidden app shown only as a search result.
    var isHiddenApp: (AppInfo) -> Bool = { _ in false }
    var pageCount: () -> Int = { 1 }
    var moveFolderTargets: () -> [AppContextMenuMoveFolderTarget] = { [] }

    func capabilities(
        for target: AppContextMenuTarget,
        app: AppInfo? = nil,
        folder: FolderInfo? = nil,
        isBatchSelectionActive: Bool = false
    ) -> AppContextMenuCapabilities {
        var capabilities = AppContextMenuCapabilities(
            canShowInLayout: canShowInLayout,
            showQuarantineRemovalAction: showQuarantineRemovalAction,
            canUseConfiguredUninstallTool: canUseConfiguredUninstallTool,
            allowsBatchSelection: allowsBatchSelection,
            isBatchSelectionActive: isBatchSelectionActive,
            folderQuickLaunchEnabled: folderQuickLaunchEnabled,
            folderQuickLaunchPinningEnabled: folderQuickLaunchPinningEnabled,
            isHiddenApp: app.map(isHiddenApp) ?? false,
            pageCount: pageCount(),
            moveFolderTargets: moveFolderTargets()
        )

        if target == .folder, folderQuickLaunchEnabled, let folder {
            capabilities.quickLaunchApps = orderedFolderQuickLaunchApps(folder).map { app in
                AppContextMenuQuickLaunchApp(
                    path: app.url.path,
                    name: app.name,
                    isPinned: isFolderQuickLaunchAppPinned(folder, app)
                )
            }
        }
        return capabilities
    }

    func title(for title: AppContextMenuTitle) -> String {
        switch title {
        case .localized(let key):
            switch key {
            case .openApp, .showInFinder, .addAppToDock, .moveTo, .hideApp, .unhideApp, .getInfo, .renameApp:
                return key.defaultDisplayTitle
            default:
                return localize(key)
            }
        case .verbatim(let title):
            return title
        }
    }
}

@MainActor
private final class LaunchNextContextMenuRouteHandler: AppContextMenuRouteHandling {
    private let appStore: AppStore
    private let launchApp: ((AppInfo) -> Void)?

    init(appStore: AppStore, launchApp: ((AppInfo) -> Void)?) {
        self.appStore = appStore
        self.launchApp = launchApp
    }

    func openApp(_ app: AppInfo) {
        if let launchApp {
            launchApp(app)
        } else {
            AppDelegate.shared?.hideWindow()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                if !NSWorkspace.shared.open(app.url) {
                    NSSound.beep()
                }
            }
        }
    }

    func showInLayout(_ app: AppInfo) {
        if !appStore.requestShowInLayout(app) { NSSound.beep() }
    }

    func showInFinder(_ app: AppInfo) {
        if !appStore.showAppInFinder(app) { NSSound.beep() }
    }

    func addAppToDock(_ app: AppInfo) {
        appStore.addAppToDock(app)
    }

    func moveToPage(_ app: AppInfo, fromFolderID: String?, page: Int) {
        appStore.moveApp(app, fromFolderID: fromFolderID, toPage: page)
    }

    func moveToNewPage(_ app: AppInfo, fromFolderID: String?) {
        appStore.moveAppToNewPage(app, fromFolderID: fromFolderID)
    }

    func moveToFolder(_ app: AppInfo, fromFolderID: String?, folderID: String) {
        appStore.moveApp(app, fromFolderID: fromFolderID, toFolderID: folderID)
    }

    func removeFromFolder(_ app: AppInfo, folderID: String) {
        appStore.moveAppOutOfFolder(app, folderID: folderID)
    }

    func getInfo(_ app: AppInfo) {
        appStore.showGetInfo(for: app)
    }

    func renameApp(_ app: AppInfo) {
        appStore.promptRenameApp(app)
    }

    func copyPath(_ app: AppInfo) {
        if !appStore.copyAppPath(app) { NSSound.beep() }
    }

    func removeQuarantine(_ app: AppInfo) {
        appStore.requestQuarantineRemovalInTerminal(for: app)
    }

    func hideApp(_ app: AppInfo) {
        _ = appStore.hideApp(app)
    }

    func unhideApp(_ app: AppInfo) {
        appStore.unhideApp(path: app.url.path)
    }

    func uninstallWithConfiguredTool(_ app: AppInfo) {
        if appStore.uninstallToolAppURL != nil {
            if !appStore.openConfiguredUninstallTool(for: app) { NSSound.beep() }
        } else {
            appStore.handleJiggleDeleteRequest(for: app)
        }
    }

    func startBatchSelection() {
        assertionFailure("Batch-selection routes must be handled by CAGridView")
    }

    func finishBatchSelection() {
        assertionFailure("Batch-selection routes must be handled by CAGridView")
    }

    func pinToFolderQuickLaunchTop(_ app: AppInfo, folderID: String) {
        _ = appStore.setFolderQuickLaunchAppPinned(true, app: app, inFolderID: folderID)
    }

    func unpinFromFolderQuickLaunchTop(_ app: AppInfo, folderID: String) {
        _ = appStore.setFolderQuickLaunchAppPinned(false, app: app, inFolderID: folderID)
    }

    func launchFolderApp(path: String, folder: FolderInfo) {
        guard let app = folder.apps.first(where: { $0.url.path == path }), let launchApp else {
            NSSound.beep()
            return
        }
        launchApp(app)
    }

    func renameFolder(_ folder: FolderInfo) {
        appStore.requestRenameFolder(folder)
    }

    func dissolveFolder(_ folder: FolderInfo) {
        _ = appStore.dissolveFolder(folder)
    }
}

@MainActor
func performAppContextMenuRoute(
    _ route: AppContextMenuRoute,
    appStore: AppStore,
    launchApp: ((AppInfo) -> Void)? = nil
) {
    let handler = LaunchNextContextMenuRouteHandler(appStore: appStore, launchApp: launchApp)
    AppContextMenuRouter.dispatch(route: route, to: handler)
}
