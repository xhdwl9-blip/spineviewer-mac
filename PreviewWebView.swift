import Cocoa
import WebKit

final class PreviewWebView: WKWebView {
    var sidebarRect = NSRect.zero
    var importFolder: ((URL) -> Void)?
    private var showingDropTarget = false

    private func dropFolders(_ info: NSDraggingInfo) -> [URL]? {
        guard let urls = info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty,
        urls.allSatisfy({ (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true })
        else { return nil }
        return urls
    }

    private func sidebarContains(_ info: NSDraggingInfo) -> Bool {
        let location = convert(info.draggingLocation, from: nil)
        let y = isFlipped ? location.y : bounds.height - location.y
        return sidebarRect.contains(NSPoint(x: location.x, y: y))
    }

    private func showDropTarget(_ show: Bool) {
        guard showingDropTarget != show else { return }
        showingDropTarget = show
        evaluateJavaScript("showFolderDrop(\(show))")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let canImport = sidebarContains(sender) && dropFolders(sender)?.count == 1
        showDropTarget(canImport)
        return canImport ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        showDropTarget(false)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        sidebarContains(sender) && dropFolders(sender)?.count == 1
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        showDropTarget(false)
        guard sidebarContains(sender), let folders = dropFolders(sender), folders.count == 1,
              let folder = folders.first else { return false }
        importFolder?(folder)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        showDropTarget(false)
    }
}
