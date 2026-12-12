import AppKit
import FinderSync

final class FinderSyncExt: FIFinderSync {
    private let controller = FIFinderSyncController.default()

    override init() {
        super.init()
        // Finder Sync only receives callbacks for managed directories and their descendants.
        controller.directoryURLs = [
            URL(fileURLWithPath: "/Users/\(NSUserName())", isDirectory: true),
            URL(fileURLWithPath: "/Volumes", isDirectory: true)
        ]
    }

    override func menu(for menu: FIMenuKind) -> NSMenu? {
        NSLog("PicPicker Finder menu request: %@", String(describing: menu))
        guard menu == .contextualMenuForItems,
              let selected = controller.selectedItemURLs(),
              selected.count == 1 else {
            NSLog("PicPicker Finder menu unavailable: no single selected item")
            return nil
        }
        guard isDirectory(selected[0]) else {
            NSLog("PicPicker Finder selected item is not accessible as a directory: %@", selected[0].path)
            return nil
        }

        let contextMenu = NSMenu()
        let item = NSMenuItem(
            title: "在 PicPicker 中打开",
            action: #selector(openInPicPicker(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.image = NSImage(systemSymbolName: "photo.stack", accessibilityDescription: nil)
        contextMenu.addItem(item)
        return contextMenu
    }

    @objc private func openInPicPicker(_ sender: Any?) {
        guard let selected = controller.selectedItemURLs(),
              selected.count == 1,
              isDirectory(selected[0]) else { return }

        var components = URLComponents()
        components.scheme = "picpicker"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "path", value: selected[0].standardizedFileURL.path)]
        guard let url = components.url else { return }
        NSWorkspace.shared.open(url)
    }

    private func isDirectory(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        return (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
}
