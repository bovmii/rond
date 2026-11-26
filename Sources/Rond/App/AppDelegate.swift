import AppKit
import ServiceManagement

enum Settings {
    private static var defaults: UserDefaults { .standard }

    static func registerDefaults() {
        defaults.register(defaults: ["radialEnabled": true, "selectionEnabled": true, "onboarded": false])
    }

    static var radialEnabled: Bool {
        get { defaults.bool(forKey: "radialEnabled") }
        set { defaults.set(newValue, forKey: "radialEnabled") }
    }

    static var selectionEnabled: Bool {
        get { defaults.bool(forKey: "selectionEnabled") }
        set { defaults.set(newValue, forKey: "selectionEnabled") }
    }

    static var onboarded: Bool {
        get { defaults.bool(forKey: "onboarded") }
        set { defaults.set(newValue, forKey: "onboarded") }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let radial = RadialController()
    private let selection = SelectionController()
    private var trustTimer: Timer?
    private var wasTrusted = AXIsProcessTrusted()

    func applicationDidFinishLaunching(_ notification: Notification) {
        Settings.registerDefaults()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Art.statusIcon()
        item.button?.toolTip = "Rond"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        radial.enabled = Settings.radialEnabled
        selection.enabled = Settings.selectionEnabled

        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkTrust() }
        }
        RunLoop.main.add(timer, forMode: .common)
        trustTimer = timer

        if !Settings.onboarded {
            Settings.onboarded = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.showWelcome() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWelcome()
        return false
    }

    /// Quand l'accès Accessibilité vient d'être accordé, on relance la surveillance.
    private func checkTrust() {
        let trusted = AXIsProcessTrusted()
        guard trusted != wasTrusted else { return }
        wasTrusted = trusted
        selection.restart()
        if trusted { Toast.success("Accessibilité autorisée : la barre de sélection est active") }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(NSMenuItem.sectionHeader(title: "Rond"))
        menu.addItem(toggle("Menu circulaire (⇧ + glisser un fichier)", Settings.radialEnabled, #selector(toggleRadial)))
        menu.addItem(toggle("Barre de sélection de texte", Settings.selectionEnabled, #selector(toggleSelection)))

        if !AXIsProcessTrusted() {
            menu.addItem(.separator())
            let access = NSMenuItem(title: "Autoriser l'accessibilité…", action: #selector(requestAccess), keyEquivalent: "")
            access.target = self
            access.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            menu.addItem(access)
        }

        menu.addItem(.separator())
        menu.addItem(toggle("Ouvrir au démarrage", SMAppService.mainApp.status == .enabled, #selector(toggleLogin)))
        let help = NSMenuItem(title: "Comment ça marche…", action: #selector(showWelcome), keyEquivalent: "")
        help.target = self
        menu.addItem(help)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quitter Rond", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func toggle(_ title: String, _ on: Bool, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = on ? .on : .off
        return item
    }

    @objc private func toggleRadial() {
        Settings.radialEnabled.toggle()
        radial.enabled = Settings.radialEnabled
    }

    @objc private func toggleSelection() {
        Settings.selectionEnabled.toggle()
        selection.enabled = Settings.selectionEnabled
        if Settings.selectionEnabled && !AXIsProcessTrusted() { requestAccess() }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            Toast.failure("Ouverture au démarrage : \(error.localizedDescription)")
        }
    }

    @objc private func requestAccess() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func showWelcome() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.icon = Art.appIcon(size: 128)
        alert.messageText = "Bienvenue dans Rond"
        alert.informativeText = """
        Menu circulaire
        Glisse un fichier et maintiens ⇧ Maj : un cercle apparaît autour du curseur. L'anneau intérieur convertit (PNG, PDF, MP3…). L'anneau extérieur contient les outils (rogner, annoter, compresser, AirDrop…). Lâche le fichier sur ton choix, ou au centre pour annuler.

        Barre de sélection
        Sélectionne du texte dans n'importe quelle app : une barre d'actions apparaît (copier, rechercher, traduire, calculer, demander à Claude…). Elle a besoin de l'autorisation Accessibilité.

        Rond vit dans la barre des menus, en haut à droite.
        """
        let trusted = AXIsProcessTrusted()
        if trusted {
            alert.addButton(withTitle: "C'est parti")
        } else {
            alert.addButton(withTitle: "Autoriser l'accessibilité")
            alert.addButton(withTitle: "Plus tard")
        }
        if alert.runModal() == .alertFirstButtonReturn && !trusted { requestAccess() }
    }
}
