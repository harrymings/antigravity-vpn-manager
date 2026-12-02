import AppKit
import Combine
import SwiftUI

@main
struct AntigravityVPNManagerApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let viewModel = VPNManagerViewModel()
    private var statusItem: NSStatusItem!
    private var window: NSWindow?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        setupMenuBar()
        observeViewModel()
        showMainWindow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateStatusIcon()
    }

    private func observeViewModel() {
        viewModel.$daemonStatus
            .combineLatest(viewModel.$clashAPIReachable, viewModel.$vpnExitIP, viewModel.$isBusy)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusIcon()
            }
            .store(in: &cancellables)
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let symbolName: String
        switch viewModel.overallHealth {
        case .connectedHealthy:
            symbolName = "shield.checkered"
        case .needsUpgrade, .starting, .degraded:
            symbolName = "exclamationmark.shield"
        case .down:
            symbolName = "xmark.shield"
        }

        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Antigravity VPN") {
            img.isTemplate = true
            button.image = img
        } else {
            button.title = "VPN"
        }
        button.toolTip = "Antigravity VPN: \(viewModel.overallHealth.title)"
    }

    func showMainWindow() {
        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let contentView = MainView(vm: viewModel)
        let hosting = NSHostingController(rootView: contentView)
        let win = NSWindow(contentViewController: hosting)
        win.title = "Antigravity VPN Manager"
        win.setContentSize(NSSize(width: 820, height: 700))
        win.minSize = NSSize(width: 760, height: 640)
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self
        self.window = win

        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let statusTitle = "Status: \(viewModel.overallHealth.title)"
        let statusLine = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)

        let nodeTitle = "Active Node: \(viewModel.effectiveActiveNode ?? viewModel.activeSelectorTarget)"
        let nodeLine = NSMenuItem(title: nodeTitle, action: nil, keyEquivalent: "")
        nodeLine.isEnabled = false
        menu.addItem(nodeLine)

        if let exit = viewModel.vpnExitIP, exit.isSuccess {
            let country = exit.country.map { " (\($0))" } ?? ""
            let ipLine = NSMenuItem(title: "VPN Exit IP: \(exit.ip)\(country)", action: nil, keyEquivalent: "")
            ipLine.isEnabled = false
            menu.addItem(ipLine)
        }

        menu.addItem(.separator())

        let switchMenu = NSMenu()
        for profile in viewModel.state.profiles {
            var label = profile.displayName
            if case .healthy(let ms) = viewModel.nodeHealth[profile.tag]?.state {
                label += " (\(ms) ms)"
            }
            let item = NSMenuItem(title: label, action: #selector(selectProfileMenuItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = profile.tag
            item.state = (viewModel.loadedDaemonProfileTag == profile.tag && viewModel.activeSelectorTarget != "direct") ? .on : .off
            switchMenu.addItem(item)
        }

        let directItem = NSMenuItem(title: "Direct (Bypass VPN)", action: #selector(selectDirectMenuItem), keyEquivalent: "")
        directItem.target = self
        directItem.state = (viewModel.activeSelectorTarget == "direct") ? .on : .off
        switchMenu.addItem(directItem)

        let switchRoot = NSMenuItem(title: "Switch VPN Server", action: nil, keyEquivalent: "")
        switchRoot.submenu = switchMenu
        menu.addItem(switchRoot)

        let nextItem = NSMenuItem(title: "Next Server", action: #selector(nextServerMenu), keyEquivalent: "n")
        nextItem.target = self
        menu.addItem(nextItem)

        menu.addItem(.separator())

        let softItem = NSMenuItem(title: "Soft Reconnect", action: #selector(softReconnectMenu), keyEquivalent: "r")
        softItem.target = self
        menu.addItem(softItem)

        let testItem = NSMenuItem(title: "Test Active Node", action: #selector(testActiveNodeMenu), keyEquivalent: "t")
        testItem.target = self
        menu.addItem(testItem)

        let restartItem = NSMenuItem(title: "Restart Daemon…", action: #selector(restartDaemonMenu), keyEquivalent: "")
        restartItem.target = self
        menu.addItem(restartItem)

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "Open VPN Manager…", action: #selector(openWindowMenu), keyEquivalent: "o")
        openItem.target = self
        menu.addItem(openItem)

        let quitItem = NSMenuItem(title: "Quit", action: #selector(quitAppMenu), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func selectProfileMenuItem(_ sender: NSMenuItem) {
        guard let tag = sender.representedObject as? String,
              let profile = viewModel.state.profiles.first(where: { $0.tag == tag }) else { return }
        Task { await viewModel.selectProfile(profile) }
    }

    @objc private func selectDirectMenuItem() {
        Task { await viewModel.selectDirectBypass() }
    }

    @objc private func nextServerMenu() {
        Task { await viewModel.switchToNextProfile() }
    }

    @objc private func softReconnectMenu() {
        Task { await viewModel.softReconnect() }
    }

    @objc private func testActiveNodeMenu() {
        Task { await viewModel.testActiveNode() }
    }

    @objc private func restartDaemonMenu() {
        Task { await viewModel.hardRestartService() }
    }

    @objc private func openWindowMenu() {
        showMainWindow()
    }

    @objc private func quitAppMenu() {
        NSApp.terminate(nil)
    }
}
