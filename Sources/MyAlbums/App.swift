import AppKit
import SwiftUI
import ServiceManagement

@main
struct MyAlbumsApp {
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.contains("--check-model") {
            do {
                try FaceRecognition.verifyModel()
                print("Local face model ready · 112 × 112 RGB · 128 features")
            } catch {
                print("Face model unavailable: \(error)")
                exit(1)
            }
            return
        }
        // Provision the installed, signed executable from a terminal. Input
        // goes directly from the controlling TTY to the login Keychain.
        if arguments.contains("--set-password") {
            guard isatty(STDIN_FILENO) == 1, let bytes = getpass("MyAlbums SMB password: ") else { exit(1) }
            let password = String(cString: bytes)
            let length = strlen(bytes)
            _ = memset_s(bytes, length, 0, length)
            do {
                try Vault.save(password)
                guard try Vault.read() == password else { exit(1) }
                print("Saved and verified the MyAlbums Keychain entry.")
            } catch { print("Keychain error: \(error)"); exit(1) }
            return
        }
        if arguments.contains("--check") {
            do {
                let folder = try Share.connect()
                let count = try Photo.scan(folder).count
                print("Source: \(folder.path) · Photos: \(count) · Idle threshold: \(Int(IdlePolicy.delay))s")
                print("Login service: \(SMAppService.mainApp.status.rawValue) · Locked: \(Activity.locked)")
            } catch { print("Share check failed: \(error)"); exit(1) }
            return
        }
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { application.run() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let album = Album(indexer: .local)
    private let popover = NSPopover()
    private var browser: LibraryWindow?
    private var item: NSStatusItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "photo.artframe", accessibilityDescription: "MyAlbums 电子相框")
            button.image?.isTemplate = true
            button.toolTip = "MyAlbums 电子相框"
            button.target = self
            button.action = #selector(togglePanel)
        }
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: Panel(album: album, openLibrary: { [weak self] in
            self?.browse()
        }) { [weak self] in
            self?.popover.performClose(nil)
        })
        installMenus()
        if CommandLine.arguments.contains("--enable-login") { album.setLogin(true) }
        album.start()
        if CommandLine.arguments.contains("--library") { browse() }
    }

    @objc func browse() {
        popover.performClose(nil)
        if browser == nil {
            browser = LibraryWindow(album: album)
            browser?.onClose = { [weak self] in
                guard let self else { return }
                if self.album.startingPreview { self.album.cancelPreview() }
                self.album.showingIndexCenter = false
                self.browser = nil
            }
        }
        browser?.present()
        if album.connection != .online || album.count == 0 { album.refresh() }
    }

    private func installMenus() {
        // Accessory apps need an edit menu for Command-V in album names.
        let bar = NSMenu()
        let app = NSMenu(title: "MyAlbums")
        app.addItem(withTitle: "浏览相册", action: #selector(browse), keyEquivalent: "o").target = self
        app.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        app.addItem(withTitle: "退出相框", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "编辑")
        for (title, action, key) in [("剪切", "cut:", "x"), ("拷贝", "copy:", "c"),
                                      ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        for menu in [app, edit] {
            let item = NSMenuItem()
            bar.addItem(item)
            item.submenu = menu
        }
        NSApp.mainMenu = bar
    }

    @objc func togglePanel() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = item.button else { return }
        NSApp.activate()
        album.setPanel(true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverWillClose(_ notification: Notification) { album.setPanel(false) }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        browse()
        return true
    }
    func applicationWillTerminate(_ notification: Notification) { album.stop() }
}
