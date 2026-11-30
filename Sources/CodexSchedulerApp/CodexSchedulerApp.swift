import AppKit
import SwiftUI
import CodexSchedulerCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var dashboardWindow: NSWindow?
    private let viewModel = AppViewModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 默认以菜单栏应用形态启动；当用户打开主管理窗口时再临时切换为 .regular 便于 Cmd+Tab 与粘贴
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        setupPopover()

        viewModel.onStatusBarTitleUpdate = { [weak self] title in
            self?.updateStatusButtonTitle(title)
        }
        viewModel.onRequestOpenDashboard = { [weak self] in
            self?.openDashboardWindow()
        }
        viewModel.updateMenuBarTitle()

        // 手动双击启动时自动打开主控制台；登录自启带 --background 时安静驻留菜单栏
        if !CommandLine.arguments.contains("--background") {
            openDashboardWindow()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openDashboardWindow()
        return true
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }
        if let img = NSImage(systemSymbolName: "clock.badge.checkmark", accessibilityDescription: "CodexScheduler") {
            img.isTemplate = true
            button.image = img
            button.imagePosition = .imageLeading
        }
        button.target = self
        button.action = #selector(togglePopover(_:))
    }

    private func updateStatusButtonTitle(_ title: String) {
        guard let button = statusItem?.button else { return }
        button.title = title.isEmpty ? "" : " \(title)"
    }

    private func setupPopover() {
        popover = NSPopover()
        popover.contentSize = NSSize(width: 380, height: 480)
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

    func openDashboardWindow() {
        popover?.performClose(nil)
        NSApp.setActivationPolicy(.regular)

        if let window = dashboardWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            viewModel.refreshAll()
            return
        }

        let contentView = MainDashboardView(viewModel: viewModel)
        let hosting = NSHostingController(rootView: contentView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "CodexScheduler — Codex 定时任务控制台"
        window.minSize = NSSize(width: 820, height: 560)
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
            // 主窗口关闭后退回顶部菜单栏常驻模式
            DispatchQueue.main.async {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}

@main
struct CodexSchedulerMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
