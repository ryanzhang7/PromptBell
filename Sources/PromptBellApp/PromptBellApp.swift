import AppKit
import SwiftUI
import PromptBellCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var dashboardWindow: NSWindow?
    private let viewModel = AppViewModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()
        setupStatusItem()
        setupPopover()

        viewModel.onStatusBarTitleUpdate = { [weak self] title, hasLimit in
            self?.updateStatusButton(title: title, hasLimit: hasLimit)
        }
        viewModel.onRequestOpenDashboard = { [weak self] in
            self?.openDashboardWindow()
        }
        viewModel.updateMenuBarTitle()

        if !CommandLine.arguments.contains("--background") {
            openDashboardWindow()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openDashboardWindow()
        return true
    }

    // MARK: - Native Menu & Global Keyboard Shortcuts

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App Menu
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit PromptBell", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // File Menu (⌘N 新建 / ⌘W 关闭窗口)
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        let newTaskItem = NSMenuItem(title: "New Scheduled Task", action: #selector(menuNewTask), keyEquivalent: "n")
        newTaskItem.target = self
        fileMenu.addItem(newTaskItem)
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)

        // Edit Menu（修复原生 TextEditor/TextField 的 ⌘C/⌘V/⌘X/⌘A/⌘Z）
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        // View Menu (⌘R 刷新, ⌘1-5 切页)
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        let refreshItem = NSMenuItem(title: "Refresh All", action: #selector(menuRefreshAll), keyEquivalent: "r")
        refreshItem.target = self
        viewMenu.addItem(refreshItem)
        viewMenu.addItem(.separator())

        let tabs: [(String, DashboardSection, String)] = [
            ("Scheduled Tasks", .tasks, "1"),
            ("Quota & Usage", .quota, "2"),
            ("AI Sessions", .sessions, "3"),
            ("Run History", .history, "4"),
            ("Prompt Templates", .templates, "5")
        ]
        for (idx, tab) in tabs.enumerated() {
            let item = NSMenuItem(title: tab.0, action: #selector(menuSelectSection(_:)), keyEquivalent: tab.2)
            item.tag = idx
            item.target = self
            viewMenu.addItem(item)
        }
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func menuNewTask() {
        viewModel.openNewTaskEditor()
    }

    @objc private func menuRefreshAll() {
        viewModel.refreshAll()
    }

    @objc private func menuSelectSection(_ sender: NSMenuItem) {
        let all = DashboardSection.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        withAnimation(DS.Motion.smooth) {
            viewModel.selectedSection = all[sender.tag]
        }
    }

    // MARK: - Menu Bar Status Item & Popover

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusButton(title: "", hasLimit: false)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover(_:))
    }

    private func updateStatusButton(title: String, hasLimit: Bool) {
        guard let button = statusItem?.button else { return }
        let symbol = hasLimit ? "bell.badge.fill" : "bell.fill"
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "PromptBell") {
            img.isTemplate = true
            button.image = img
            button.imagePosition = .imageLeading
        }
        button.title = title.isEmpty ? "" : " \(title)"
    }

    private func setupPopover() {
        popover = NSPopover()
        popover.contentSize = NSSize(width: 420, height: 556)
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(
            rootView: MenuBarPopoverView(
                viewModel: viewModel,
                onOpenDashboard: { [weak self] in
                    self?.popover.performClose(nil)
                    self?.openDashboardWindow()
                },
                onQuit: {
                    NSApp.terminate(nil)
                }
            )
        )
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            viewModel.refreshAll()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    // MARK: - Main Dashboard Window (Native Unified Titlebar)

    func openDashboardWindow() {
        popover?.performClose(nil)
        NSApp.setActivationPolicy(.regular)

        if let window = dashboardWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            viewModel.refreshAll()
            return
        }

        let hosting = NSHostingController(rootView: MainDashboardView(viewModel: viewModel))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "PromptBell"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 880, height: 600)
        window.contentViewController = hosting
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        dashboardWindow = window
    }

    func windowWillClose(_ notification: Notification) {
        if let win = notification.object as? NSWindow, win == dashboardWindow {
            DispatchQueue.main.async {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}

@main
struct PromptBellMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
