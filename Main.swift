import Cocoa
import ImageIO
import UniformTypeIdentifiers
import WebKit

struct AtlasTexturePage {
    let name: String
    var premultipliedAlpha = false
}

func atlasTexturePages(_ atlas: String) -> [AtlasTexturePage] {
    var pages = [AtlasTexturePage]()
    var expectsPage = true
    var readingPageFields = false
    let trimmingCharacters = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))

    atlas.enumerateLines { rawLine, _ in
        let line = rawLine.trimmingCharacters(in: trimmingCharacters)
        if line.isEmpty {
            expectsPage = true
            readingPageFields = false
        } else if expectsPage {
            guard !line.contains(":") else { return }
            pages.append(AtlasTexturePage(name: line))
            expectsPage = false
            readingPageFields = true
        } else if readingPageFields {
            guard let colon = line.firstIndex(of: ":") else {
                readingPageFields = false
                return
            }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            if key == "pma" {
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                pages[pages.count - 1].premultipliedAlpha = value == "true"
            }
        }
    }

    return pages
}

final class GIFEncoder {
    let id: Int
    let url: URL
    let frameDelay: Double
    let expectedFrames: Int
    private(set) var frameCount = 0
    private var destination: CGImageDestination?
    private var failure: Error?

    init(id: Int, url: URL, fps: Double, expectedFrames: Int) {
        self.id = id
        self.url = url
        self.frameDelay = 1 / fps
        self.expectedFrames = expectedFrames
    }

    func append(_ data: Data) throws {
        if let failure { throw failure }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw gifError("无法读取 GIF 帧")
        }

        if destination == nil {
            guard let destination = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.gif.identifier as CFString, expectedFrames, nil
            ) else {
                throw gifError("无法创建 GIF 文件")
            }
            self.destination = destination
            let properties: [CFString: Any] = [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFLoopCount: 0
                ] as [CFString: Any]
            ]
            CGImageDestinationSetProperties(destination, properties as CFDictionary)
        }

        guard let destination else { throw gifError("无法创建 GIF 编码器") }
        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: frameDelay,
                kCGImagePropertyGIFUnclampedDelayTime: frameDelay
            ] as [CFString: Any]
        ]
        CGImageDestinationAddImage(destination, image, frameProperties as CFDictionary)
        frameCount += 1
    }

    func finish() throws {
        if let failure { throw failure }
        guard frameCount > 0 else { throw gifError("没有可写入的 GIF 帧") }
        guard let destination, CGImageDestinationFinalize(destination) else {
            throw gifError("GIF 文件写入失败")
        }
        self.destination = nil
    }

    func cancel() {
        destination = nil
        try? FileManager.default.removeItem(at: url)
    }

    func markFailed(_ error: Error) {
        failure = error
        cancel()
    }
}

private func gifError(_ description: String) -> NSError {
    NSError(domain: "SpineViewerGIF", code: 1, userInfo: [NSLocalizedDescriptionKey: description])
}

final class AppDelegate:NSObject,NSApplicationDelegate,WKScriptMessageHandler, WKScriptMessageHandlerWithReply {
 var window: NSWindow!
 var web: PreviewWebView!
 var panel: NSOpenPanel?
 var savePanel: NSSavePanel?
 var items = [String: URL]()
 var generation = 0
 var imagePaths = Set<String>()
 var legacy: LegacyProcess?
 var gifEncoder: GIFEncoder?
 var gifID = 0
 let frameQueue = DispatchQueue(label: "SpineViewer.frames")
 let gifQueue = DispatchQueue(label: "SpineViewer.gif")
 let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/SpineLegacy")

 func applicationDidFinishLaunching(_ notification: Notification) {
    let menu = NSMenu()
    let item = NSMenuItem()
    let appMenu = NSMenu()
    menu.addItem(item)
    appMenu.addItem(withTitle: "退出 Spine 预览", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    item.submenu = appMenu
    NSApp.mainMenu = menu

    window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    window.title = "Spine 预览 Mac"
    window.center()
    window.minSize = NSSize(width: 780, height: 500)
    let config = WKWebViewConfiguration()
    for name in ["folder", "files", "load", "save", "gif", "gifFrame", "gifDone", "gifError", "reset", "sidebar", "assetMenu"] {
        config.userContentController.add(self, name: name)
    }
    config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "legacyFrame")
    web = PreviewWebView(frame: window.contentView!.bounds, configuration: config)
    web.registerForDraggedTypes([.fileURL])
    web.importFolder = { [weak self] url in self?.index(urls: [url], folder: true) }
    web.autoresizingMask = [.width, .height]
    window.contentView = web
    let indexURL = Bundle.main.resourceURL!.appendingPathComponent("index.html")
    web.loadFileURL(indexURL, allowingReadAccessTo: Bundle.main.resourceURL!)
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
 }

 func call(_ name: String, _ value: Any) {
    if let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
       let string = String(data: data, encoding: .utf8) {
        web.evaluateJavaScript("\(name)(\(string))")
    }
 }

 func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    guard message.frameInfo.isMainFrame else { return }
    switch message.name {
    case "folder", "files":
        choose(folder: message.name == "folder")
    case "load":
        if let values = message.body as? [String: String], let model = values["model"], let atlas = values["atlas"] {
            load(modelID: model, atlasID: atlas)
        }
    case "save":
        if let values = message.body as? [String: String], let data = values["data"], let name = values["name"] {
            savePNG(data, name: name)
        }
    case "gif":
        if let values = message.body as? [String: String] {
            beginGIF(name: values["name"] ?? "animation.gif")
        }
    case "gifFrame":
        if let values = message.body as? [String: Any],
           let id = values["id"] as? Int,
           let data = values["data"] as? String {
            appendGIFFrame(id: id, encoded: data)
        }
    case "gifDone":
        if let values = message.body as? [String: Any], let id = values["id"] as? Int {
            finishGIF(id: id)
        }
    case "gifError":
        if let values = message.body as? [String: Any],
           let id = values["id"] as? Int,
           let description = values["error"] as? String {
            failGIF(id: id, description: description)
        }
    case "reset":
        cancelGIF()
        generation += 1
        items.removeAll()
        imagePaths.removeAll()
        legacy?.stop()
        legacy = nil
    case "sidebar":
        if let values = message.body as? [Double], values.count == 4 {
            web.sidebarRect = NSRect(x: values[0], y: values[1], width: values[2], height: values[3])
        }
    case "assetMenu":
        if let values = message.body as? [String: Any], let id = values["id"] as? String,
           let x = values["x"] as? Double, let y = values["y"] as? Double, let url = items[id] {
            showAssetMenu(url, x: x, y: y)
        }
    default: break
    }
 }

 func showAssetMenu(_ url: URL, x: Double, y: Double) {
    let menu = NSMenu()
    let actions: [(String, Selector)] = [
        ("在 Finder 中显示", #selector(revealAsset(_:))),
        ("复制文件路径", #selector(copyAssetPath(_:)))
    ]
    for (title, action) in actions {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = url
    }
    menu.popUp(positioning: nil, at: NSPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y), in: web)
 }

 @objc func revealAsset(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }
    NSWorkspace.shared.activateFileViewerSelecting([url])
 }

 @objc func copyAssetPath(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(url.path, forType: .string)
 }

 func choose(folder: Bool) {
    let chooser = NSOpenPanel()
    chooser.canChooseDirectories = folder
    chooser.canChooseFiles = !folder
    chooser.allowsMultipleSelection = !folder
    chooser.prompt = folder ? "导入文件夹" : "选择文件"
    panel = chooser
    chooser.beginSheetModal(for: window) { [weak self] result in
        guard let self else { return }
        defer { self.panel = nil }
        guard result == .OK else { return }
        self.index(urls: chooser.urls, folder: folder)
    }
 }
 func index(urls: [URL], folder: Bool) {
    generation += 1
    let gen = generation
    legacy?.stop()
    legacy = nil
    items.removeAll()
    imagePaths.removeAll()
    call("beginLibraryImport", folder ? urls.first?.lastPathComponent ?? "" : "")
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
        var files = [(URL, String)]()
        var images = Set<String>()
        let root = folder ? urls.first?.standardizedFileURL : nil
        let modelExtensions = ["json", "skel", "txt", "bytes", ""]
        func add(_ path: String, relativePath: String) {
            let ext = assetExtension(relativePath)
            if imageExtensions.contains(ext) {
                images.insert(path)
            } else if ext == "atlas" || modelExtensions.contains(ext) {
                files.append((URL(fileURLWithPath: path), relativePath))
            }
        }
        if let root {
            walkAssetFiles(in: root.path) { path, relativePath in
                add(path, relativePath: relativePath)
            }
        } else {
            for url in urls { add(url.standardizedFileURL.path, relativePath: url.lastPathComponent) }
        }

        var lookup = [String: URL]()
        var models = [[String: Any]]()
        var atlases = [[String: String]]()
        for (url, path) in files.sorted(by: { $0.1.localizedStandardCompare($1.1) == .orderedAscending }) {
            let id = String(lookup.count)
            if assetExtension(path) == "atlas" {
                lookup[id] = url
                atlases.append(["id": id, "path": path])
            } else if let format = skeletonFormat(url), !format.version.hasPrefix("2.") {
                lookup[id] = url
                models.append(["id": id, "path": path, "version": format.version, "isJson": format.isJSON])
            }
        }
        DispatchQueue.main.async {
            guard let self, self.generation == gen else { return }
            self.items = lookup
            self.imagePaths = images
            self.call("setLibrary", ["models": models, "atlases": atlases, "versions": supportedVersions, "folder": root?.lastPathComponent ?? ""])
        }
    }
 }

 func load(modelID: String, atlasID: String) {
    cancelGIF()
    guard let model = items[modelID], let format = skeletonFormat(model) else {
        call("showError", "无法读取骨骼或识别版本")
        return
    }
    let atlas = items[atlasID]
    generation += 1
    let gen = generation
    legacy?.stop()
    legacy = nil
    let allowed = imagePaths
    let helper = helper
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
        do {
            let modelData = try Data(contentsOf: model, options: .mappedIfSafe)
            let atlasText: String
            let textures: [String: URL]
            if let atlas {
                atlasText = try String(contentsOf: atlas, encoding: .utf8)
                textures = [:]
            } else {
                guard format.isJSON else { throw assetError("没有找到配套图集") }
                (atlasText, textures) = try standaloneAtlas(model: model, data: modelData, allowed: allowed)
            }
            let pages = atlasTexturePages(atlasText)
            guard !pages.isEmpty else { throw assetError("图集中没有贴图页") }
            var raw = [String: String]()
            if !format.isLegacy {
                let name = format.isJSON ? "model.json" : "model.skel"
                raw[name] = "data:application/octet-stream;base64," + modelData.base64EncodedString()
                raw["atlas.atlas"] = "data:text/plain;base64," + Data(atlasText.utf8).base64EncodedString()
            }
            var dimensions = [String: [Int]]()
            var missing = [String]()
            var total = modelData.count + atlasText.utf8.count
            for page in pages {
                let candidate = (atlas ?? model).deletingLastPathComponent().appendingPathComponent(page.name)
                let normalized = candidate.standardizedFileURL
                let url = textures[page.name] ?? normalized
                guard allowed.contains(url.path), let image = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                    missing.append(page.name)
                    continue
                }
                total += image.count
                if total > 200_000_000 { throw assetError("当前模型的文件超过 200 MB") }
                let ext = assetExtension(url.path)
                let mime = ext == "png" ? "image/png" : ext == "webp" ? "image/webp" : "image/jpeg"
                raw[page.name] = "data:\(mime);base64," + image.base64EncodedString()
                if format.isLegacy { dimensions[page.name] = imageDimensions(image) }
            }
            if !missing.isEmpty { throw assetError("缺少纹理：" + missing.joined(separator: ", ")) }
            let alphaModes = Set(pages.map(\.premultipliedAlpha))
            var payload: [String: Any] = [
                "raw": raw, "version": format.version, "name": model.lastPathComponent, "isJson": format.isJSON,
                "premultipliedAlpha": alphaModes == [true], "mixedAlpha": alphaModes.count > 1
            ]
            let renderer: LegacyProcess?
            if format.isLegacy {
                let process = try LegacyProcess(executable: helper)
                payload["legacyToken"] = gen
                payload["legacy"] = try process.request([
                    "version": format.version, "model": model.path, "atlas": atlasText,
                    "isJson": format.isJSON, "dimensions": dimensions
                ])
                renderer = process
            } else {
                renderer = nil
            }
            DispatchQueue.main.async {
                guard let self, self.generation == gen else { return }
                self.legacy = renderer
                self.call("startPreview", payload)
            }
        } catch {
            DispatchQueue.main.async {
                guard let self, self.generation == gen else { return }
                self.call("showError", "读取失败：" + error.localizedDescription)
            }
        }
    }
 }

 func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                            replyHandler: @escaping (Any?, String?) -> Void) {
    guard message.name == "legacyFrame", let renderer = legacy,
          let data = message.body as? [String: Any], data["token"] as? Int == generation else {
        replyHandler(nil, "没有打开旧版骨骼")
        return
    }
    frameQueue.async {
        do {
            let frame = try renderer.request(data)
            DispatchQueue.main.async { replyHandler(frame, nil) }
        } catch {
            DispatchQueue.main.async { replyHandler(nil, error.localizedDescription) }
        }
    }
 }
 func savePNG(_ encoded:String,name:String){
  let prefix="data:image/png;base64,";guard encoded.hasPrefix(prefix),encoded.count < 100_000_000,let data=Data(base64Encoded:String(encoded.dropFirst(prefix.count))),data.starts(with:[137,80,78,71,13,10,26,10]) else{call("status","导出失败：无法生成 PNG 数据");return}
  let p=NSSavePanel();p.nameFieldStringValue=URL(fileURLWithPath:name).lastPathComponent;p.allowedContentTypes=[.png];p.canCreateDirectories=true;savePanel=p
  p.beginSheetModal(for:window){[weak self] result in guard let self=self else{return};defer{self.savePanel=nil};guard result == .OK,let url=p.url else{return};do{try data.write(to:url,options:.atomic);self.call("status","已导出 PNG："+url.lastPathComponent)}catch{self.call("status","导出失败："+error.localizedDescription)}}
 }

 func beginGIF(name: String) {
    cancelGIF()
    gifID += 1
    let id = gifID
    let duration = 3.0
    let fps = 12.0
    let expectedFrames = Int(duration * fps)
    let baseName = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
    let panel = NSSavePanel()
    panel.nameFieldStringValue = (baseName.isEmpty ? "animation" : baseName) + ".gif"
    panel.allowedContentTypes = [.gif]
    panel.canCreateDirectories = true
    savePanel = panel
    panel.beginSheetModal(for: window) { [weak self] result in
        guard let self else { return }
        defer { self.savePanel = nil }
        guard result == .OK, let url = panel.url else { return }
        let encoder = GIFEncoder(id: id, url: url, fps: fps, expectedFrames: expectedFrames)
        self.gifEncoder = encoder
        self.call("beginGifExport", ["id": id, "duration": duration, "fps": fps])
    }
 }

 func cancelGIF() {
    gifID += 1
    guard let encoder = gifEncoder else { return }
    gifEncoder = nil
    gifQueue.async { encoder.cancel() }
    call("cancelGifExport", NSNull())
 }

 func appendGIFFrame(id: Int, encoded: String) {
    guard let encoder = gifEncoder, encoder.id == id else { return }
    let prefix = "data:image/png;base64,"
    guard encoded.hasPrefix(prefix),
          let data = Data(base64Encoded: String(encoded.dropFirst(prefix.count))) else {
        failGIF(id: id, description: "无法读取 GIF 帧数据")
        return
    }
    gifQueue.async { [weak self, weak encoder] in
        guard let self, let encoder else { return }
        do {
            try encoder.append(data)
            let count = encoder.frameCount
            DispatchQueue.main.async {
                guard self.gifEncoder === encoder else { return }
                self.call("gifExportProgress", ["count": count, "total": encoder.expectedFrames])
            }
        } catch {
            encoder.markFailed(error)
            DispatchQueue.main.async {
                guard self.gifEncoder === encoder else { return }
                self.gifEncoder = nil
                self.call("endGifExport", NSNull())
                self.call("status", "导出失败：" + error.localizedDescription)
            }
        }
    }
 }

 func finishGIF(id: Int) {
    guard let encoder = gifEncoder, encoder.id == id else { return }
    gifQueue.async { [weak self, weak encoder] in
        guard let self, let encoder else { return }
        do {
            try encoder.finish()
            DispatchQueue.main.async {
                guard self.gifEncoder === encoder else { return }
                self.gifEncoder = nil
                self.call("endGifExport", NSNull())
                self.call("status", "已导出 GIF：" + encoder.url.lastPathComponent)
            }
        } catch {
            encoder.cancel()
            DispatchQueue.main.async {
                guard self.gifEncoder === encoder else { return }
                self.gifEncoder = nil
                self.call("endGifExport", NSNull())
                self.call("status", "导出失败：" + error.localizedDescription)
            }
        }
    }
 }

 func failGIF(id: Int, description: String) {
    guard let encoder = gifEncoder, encoder.id == id else { return }
    gifEncoder = nil
    gifQueue.async { encoder.cancel() }
    call("endGifExport", NSNull())
    call("status", "导出失败：" + description)
 }
 func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool{true}
}
@main
enum SpineViewerMain {
    static func main() {
        if CommandLine.arguments.count > 2 && CommandLine.arguments[1] == "--check-version" {
            for path in CommandLine.arguments.dropFirst(2) {
                print("\(path): \(skeletonFormat(URL(fileURLWithPath: path))?.version ?? "unknown")")
            }
            exit(0)
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}
