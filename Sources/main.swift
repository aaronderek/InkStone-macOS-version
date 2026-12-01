import AppKit

final class Application: NSObject, NSApplicationDelegate {
    var gpu: GPU?
    var library: ProjectLibrary?
    var gallery: GalleryController?
    var studio: Studio?
    var pendingURL: URL?
    var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let gpu = try GPU()
            let lib = ProjectLibrary()
            let s = Studio(gpu)
            let g = GalleryController(library: lib, studio: s, gpu: gpu)
            s.library = lib
            s.gallery = g

            self.gpu = gpu
            self.library = lib
            self.studio = s
            self.gallery = g

            s.menus()
            g.show()
            if let u = pendingURL {
                pendingURL = nil
                s.open(u)
            } else {
                s.promptForPendingRecoveryIfNeeded()
            }
            if #available(macOS 14.0, *) {
                NSApp.activate()
            } else {
                NSApp.activate(ignoringOtherApps: true)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak g, weak s] in
                WhatsNewWindowController.shared.presentIfNeeded(
                    anchorWindow: NSApp.mainWindow ?? g?.window ?? s?.window,
                    onOpenShortcutSettings: { [weak s] in s?.openShortcutSettings() }
                )
            }
        } catch {
            fputs("Inkstone: \(error)\n", stderr)
            let a = NSAlert(error: error)
            a.runModal()
            NSApp.terminate(nil)
        }
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        let u = URL(fileURLWithPath: filename)
        if let studio {
            studio.open(u)
        } else {
            pendingURL = u
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        let galleryVisible = gallery?.window?.isVisible == true
        let studioVisible = studio?.window?.isVisible == true
        return !galleryVisible && !studioVisible
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        studio?.flushWorkspace()
        guard let studio, studio.window?.isVisible == true else {
            isTerminating = true
            return .terminateNow
        }
        if studio.libraryProjectID != nil {
            guard studio.saveManagedProjectIfNeeded() else { return .terminateCancel }
            isTerminating = true
            return .terminateNow
        }
        if studio.canLeave() {
            isTerminating = true
            return .terminateNow
        }
        return .terminateCancel
    }
}
#if INKSTONE_VERIFICATION
    if CommandLine.arguments.contains("--self-test") {
        do {
            try runVerification()
            exit(0)
        } catch {
            fputs("FAIL: \(error)\n", stderr)
            exit(1)
        }
    }
#endif
let app = NSApplication.shared
let delegate = Application()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
