import AppKit
import WebKit

/// Settings › Privacy & Security › Reset Ufolio…: asks twice, then clears what ResetPlan lists and
/// reopens Ufolio as it was the first time. Only Ufolio's own things go: files in its own folder,
/// its own UserDefaults, its website data, and (if you ticked the box) the passwords and cards in
/// its own vault. Nothing in the Mac's keychain is changed. Nothing about what's cleared is logged.
@MainActor
enum ResetUfolio {
    /// The first box: what goes, and the box for passwords and cards.
    static func confirm(in window: NSWindow?) {
        let alert = UfolioAlert()
        alert.symbol = "arrow.counterclockwise"
        alert.alertStyle = .warning
        alert.messageText = "Reset Ufolio?"
        alert.informativeText = "Ufolio goes back to how it was when you first opened it, then reopens. This removes:\n\n"
            + ResetPlan.summary(includingPasswords: false)
            + (Vault.isSetUp ? "\n\nThe Vault and everything in it is kept unless you choose to erase it too."
                             : "\n\nSaved passwords and cards are kept unless you choose to delete them too.")
        let also = Vault.isSetUp ? "Also erase The Vault and everything in it" : "Also delete saved passwords and cards"
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = also
        alert.suppressionButton?.state = .off
        alert.suppressionButton?.setAccessibilityLabel(also)
        alert.addButton(withTitle: "Continue…")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        show(alert, in: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let passwords = alert.suppressionButton?.state == .on
            // The second box once the first has gone.
            DispatchQueue.main.async { confirmAgain(includingPasswords: passwords, in: window) }
        }
    }

    /// The second box: there's no undo.
    private static func confirmAgain(includingPasswords passwords: Bool, in window: NSWindow?) {
        let alert = UfolioAlert()
        alert.symbol = "exclamationmark.triangle.fill"
        alert.alertStyle = .critical
        alert.messageText = "Are you sure? This can’t be undone."
        let kept = Vault.isSetUp ? "The Vault and everything in it" : "your saved passwords and cards"
        alert.informativeText = passwords
            ? "Everything listed, and \(kept), will be deleted. Ufolio then reopens."
            : "Everything listed will be deleted. \(kept.prefix(1).uppercased() + kept.dropFirst()) \(Vault.isSetUp ? "is" : "are") kept. Ufolio then reopens."
        alert.addButton(withTitle: "Reset Ufolio")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        show(alert, in: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            // Erasing The Vault takes the Mac's password or Touch ID too: two clicks from anyone at the Mac erased it.
            guard passwords, Vault.isSetUp else { perform(ResetPlan.items(includingPasswords: passwords)); return }
            UserAuth.confirm("erase The Vault and reset Ufolio", for: .erase) { ok in
                if ok { MainActor.assumeIsolated { perform(ResetPlan.items(includingPasswords: passwords)) } }
            }
        }
    }

    private static func show(_ alert: UfolioAlert, in window: NSWindow?, then: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window, window.isVisible { alert.beginSheetModal(for: window, completionHandler: then) } else { then(alert.runModal()) }
    }

    // MARK: Resetting

    private static var resetting = false

    /// Website data first (WebKit answers later), then everything else at once, then Ufolio reopens.
    static func perform(_ items: [ResetPlan.Item]) {
        guard !resetting else { return }
        resetting = true
        // Passwords first: the vault can refuse a change just now, and the reset went ahead saying they'd gone.
        if items.contains(.passwords), !emptyVault() {
            resetting = false
            let alert = UfolioAlert()
            alert.symbol = "exclamationmark.triangle.fill"
            alert.messageText = "Saved passwords couldn’t be deleted just now"
            alert.informativeText = "Nothing was reset. Try again in a moment."
            alert.addButton(withTitle: "OK")
            _ = alert.runModal()
            return
        }
        NSLog("Ufolio: resetting to how it was first opened")
        // Sync stops first. A round still working wrote its records back after they'd gone: turned on again, Sync took
        // every bookmark in them as deleted here, and deleted it from your other Macs.
        if items.contains(.settings) { UfolioSync.shared.turnOff(removeThisMac: false) }
        AppDelegate.shared?.allWindows.forEach { $0.headStart.discard() }
        let once = Once()
        let finish: @MainActor @Sendable () -> Void = {
            guard !once.done else { return }
            once.done = true
            Task { @MainActor in
                // A Sync round already writing its records finishes first: written after they'd gone, they came back (above).
                await UfolioSync.shared.settled()
                finishReset(items)
            }
        }
        // Never held up for long: the rest goes ahead after 10 seconds whatever WebKit has left.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: finish)
        if items.contains(.websiteData) {
            Shredder.remove(where: { _ in true }, then: finish)   // every site, in every profile, kept sites too
        } else {
            finish()
        }
    }

    @MainActor private final class Once { var done = false }

    /// Saved passwords and cards: emptied inside Ufolio's own vault. Its older items still in the
    /// keychain (read by name only, never changed) are hidden, so they don't come back. False if the vault refused.
    private static func emptyVault() -> Bool {
        // The Vault: everything in it goes, its door too (set it up again afterwards).
        if Vault.isSetUp {
            TheVault.shared.eraseEverything()
            // "Can't be undone": no copy kept aside either, as erasing from The Vault's own door does.
            Vault.destroyErasedCopies()
            EmailAliases.forgetAll()   // kept outside The Vault, so not erased with it
            return true
        }
        Vault.destroyErasedCopies()   // an erased Vault kept aside goes too: "can't be undone"
        let oldLogins = Vault.keychainLogins().map(\.id)
        let oldCards = Vault.keychainCards().map { "card\u{0}" + $0.id.uuidString }
        let emptied = Vault.update { contents in
            // Those already moved in from the keychain are still there too (moving never deletes
            // the keychain's copy), and keychainLogins leaves them out: hidden as well, or they
            // came back after the reset, old password and all.
            let moved = contents.logins.map { $0.host + "\u{0}" + $0.account }
            contents.logins = []
            contents.cards = []
            contents.items = nil   // trials and receipts kept before The Vault is set up
            var hidden = contents.hiddenKeychain ?? []
            for key in oldLogins + oldCards + moved where !hidden.contains(key) { hidden.append(key) }
            contents.hiddenKeychain = hidden
        }
        // Only once the vault has taken the change: refused, the box says nothing was reset, and the addresses stayed.
        if emptied { EmailAliases.forgetAll(); Reminders.shared.forgetAll(); ReminderAlerts.shared.forgetAll() }
        return emptied
    }

    private static func finishReset(_ items: [ResetPlan.Item]) {
        // Saves already on their way finish first, so none lands after its file is gone. From
        // here to the end the main thread is busy, so nothing new is saved.
        if items.contains(.history) {
            HistoryStore.shared.clear()
            RecentlyClosed.shared.clear()
            PrivacyLog.shared.clear()
        }
        HistoryStore.shared.save(waiting: true)
        BookmarkStore.shared.saveNow(waiting: true)
        PrivacyLog.shared.saveNow(waiting: true)
        RecentlyClosed.shared.flush()   // its emptied list written after its file had gone, putting it back
        Boomerang.shared.flush()
        Reminders.shared.flush()
        Save4Later.shared.flush()   // likewise a write still on its way would put Save4Later.json back

        // Only names ResetPlan lists, only directly inside Ufolio's own folder.
        let support = AppPaths.support
        if support.lastPathComponent.hasPrefix("Hush Browser") {
            let present = (try? FileManager.default.contentsOfDirectory(atPath: support.path)) ?? []
            for file in ResetPlan.files(for: items, in: support, present: present) where FileManager.default.fileExists(atPath: file.path) {
                do { try FileManager.default.removeItem(at: file) } catch {
                    NSLog("Ufolio: reset couldn't remove one of its files (\((error as NSError).code))")
                }
            }
        }
        if items.contains(.session) { SavedSession.erase(waiting: true) }
        Rollback.launchSucceeded()   // leaving like this isn't a failed launch (its state is kept)
        if items.contains(.settings) { resetSettings() }
        UserDefaults.standard.synchronize()
        // Leaving with exit(), quitting's clean-up never runs: a password copied from The Vault stayed on the clipboard.
        VaultClipboard.clearIfOurs()
        relaunch()
    }

    /// Ufolio's own settings go, but for the update channel and the updater's state.
    private static func resetSettings() {
        guard let id = Bundle.main.bundleIdentifier, !id.isEmpty else { return }
        let defaults = UserDefaults.standard
        let kept = (defaults.persistentDomain(forName: id) ?? [:]).filter { ResetPlan.keepsSetting($0.key) }
        defaults.removePersistentDomain(forName: id)
        defaults.setPersistentDomain(kept, forName: id)
        defaults.synchronize()
    }

    /// Opens Ufolio again once this copy has gone, then leaves straight away, without quitting's
    /// usual saving (which would write the windows and history just cleared back).
    private static func relaunch() {
        let reopen = Process()
        reopen.executableURL = URL(fileURLWithPath: "/bin/sh")
        reopen.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"",
                            "sh", String(getpid()), Bundle.main.bundlePath]
        do { try reopen.run() } catch { NSLog("Ufolio: couldn't reopen after resetting; open it again yourself") }
        exit(0)
    }
}
