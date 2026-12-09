import Foundation
import ImageIO

let imageExtensions = ["png", "jpg", "jpeg", "webp"]
let supportedVersions = (0...8).map { "3.\($0)" } + (0...3).map { "4.\($0)" }

struct SkeletonFormat {
    let version: String
    let isJSON: Bool
    let requiresLegacy38: Bool

    var isLegacy: Bool {
        version.hasPrefix("3.") && (version != "3.8" || requiresLegacy38)
    }
}

func skeletonFormat(_ url: URL) -> SkeletonFormat? {
    guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? file.close() }
    guard let header = try? file.read(upToCount: 32_768) else { return nil }

    let bytes = [UInt8](header)
    let start = bytes.starts(with: [239, 187, 191]) ? 3 : 0
    let first = bytes.dropFirst(start).first { ![9, 10, 13, 32].contains($0) }
    if first == 123 {
        let prefix = String(decoding: bytes.dropFirst(start), as: UTF8.self)
        guard let match = prefix.range(of: #""skeleton"\s*:\s*\{[^}]*"spine"\s*:\s*"(\d+\.\d+)\.[^"]+""#,
                                       options: .regularExpression),
              let version = prefix[match].range(of: #"\d+\.\d+"#, options: .regularExpression) else { return nil }
        return SkeletonFormat(version: String(prefix[version]), isJSON: true, requiresLegacy38: prefix[match].contains("\"3.8.75\""))
    }

    func readString(at index: Int) -> (String, Int)? {
        var count = 0
        for offset in 0..<5 where index + offset < bytes.count {
            let byte = Int(bytes[index + offset])
            count |= (byte & 127) << (7 * offset)
            if byte & 128 != 0 { continue }
            let begin = index + offset + 1
            let end = begin + max(0, count - 1)
            guard count <= 256, end <= bytes.count,
                  let string = String(bytes: bytes[begin..<end], encoding: .utf8) else { return nil }
            return (string, end)
        }
        return nil
    }

    func binaryFormat(at index: Int, major: String) -> SkeletonFormat? {
        guard let (value, _) = readString(at: index), value.hasPrefix(major + "."),
              let version = value.range(of: #"^\d+\.\d+(?=\.\d+)"#, options: .regularExpression) else { return nil }
        return SkeletonFormat(version: String(value[version]), isJSON: false, requiresLegacy38: value == "3.8.75")
    }

    if let format = binaryFormat(at: 8, major: "4") { return format }
    if let (_, index) = readString(at: 0) {
        return binaryFormat(at: index, major: "3") ?? binaryFormat(at: index, major: "2")
    }
    return nil
}

func imageDimensions(_ data: Data) -> [Int]? {
    guard let image = CGImageSourceCreateWithData(data as CFData, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
    return [width, height]
}

func assetError(_ message: String) -> NSError {
    NSError(domain: "SpineViewer", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

func standaloneAtlas(model: URL, data: Data, allowed: Set<String>) throws -> (String, [String: URL]) {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw assetError("骨骼 JSON 格式无效")
    }
    let skins: [[String: Any]]
    if let oldSkins = root["skins"] as? [String: [String: Any]] {
        skins = Array(oldSkins.values)
    } else {
        skins = (root["skins"] as? [[String: Any]] ?? []).compactMap { $0["attachments"] as? [String: Any] }
    }
    var names = Set<String>()
    for skin in skins {
        for slot in skin.values {
            guard let attachments = slot as? [String: [String: Any]] else { continue }
            for (name, attachment) in attachments {
                let kind = attachment["type"] as? String ?? "region"
                if ["region", "mesh", "linkedmesh", "weightedmesh", "skinnedmesh", "weightedlinkedmesh"].contains(kind) {
                    names.insert(attachment["path"] as? String ?? attachment["name"] as? String ?? name)
                }
            }
        }
    }
    let folder = model.deletingLastPathComponent()
    let metadata = root["skeleton"] as? [String: Any]
    let imageFolder = (metadata?["images"] as? String).map { folder.appendingPathComponent($0) }
    let directories = [imageFolder, folder, folder.appendingPathComponent("images"),
                       folder.appendingPathComponent("image"), folder.appendingPathComponent("0"),
                       folder.appendingPathComponent("pic")].compactMap { $0 }
    var pages = [String]()
    var textures = [String: URL]()
    var missing = [String]()
    for name in names.sorted() {
        let candidates = directories.lazy.flatMap { directory in
            imageExtensions.map { directory.appendingPathComponent(name + "." + $0).standardizedFileURL }
        }
        let direct = folder.appendingPathComponent(name).standardizedFileURL
        let explicitFile = imageExtensions.contains(direct.pathExtension.lowercased()) && allowed.contains(direct.path)
        guard let url = explicitFile ? direct : candidates.first(where: { allowed.contains($0.path) }),
              let image = try? Data(contentsOf: url, options: .mappedIfSafe),
              let size = imageDimensions(image) else {
            missing.append(name)
            continue
        }
        let width = size[0], height = size[1]
        let page = "loose-\(pages.count).\(url.pathExtension.lowercased())"
        textures[page] = url
        pages.append("""
        \(page)
        size: \(width), \(height)
        format: RGBA8888
        filter: Linear, Linear
        repeat: none
        \(name)
          rotate: false
          xy: 0, 0
          size: \(width), \(height)
          orig: \(width), \(height)
          offset: 0, 0
          index: -1
        """)
    }
    if !missing.isEmpty { throw assetError("缺少散图：\(missing.prefix(8).joined(separator: ", "))") }
    if pages.isEmpty { throw assetError("这个 JSON 里没有可配对的图片附件") }
    return (pages.joined(separator: "\n\n") + "\n", textures)
}

final class LegacyProcess {
    private let process = Process()
    private let stdin = Pipe()
    private let stdout = Pipe()
    private var readBuffer = Data()

    init(executable: URL) throws {
        process.executableURL = executable
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    deinit {
        stop()
    }

    func stop() {
        if process.isRunning { process.terminate() }
    }

    func request(_ value: [String: Any]) throws -> [String: Any] {
        var data = try JSONSerialization.data(withJSONObject: value)
        data.append(10)
        try stdin.fileHandleForWriting.write(contentsOf: data)
        while true {
            if let newline = readBuffer.firstIndex(of: 10) {
                let line = readBuffer.prefix(upTo: newline)
                readBuffer.removeSubrange(...newline)
                guard let response = try JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                    throw assetError("旧版运行时返回无效数据")
                }
                if let error = response["error"] as? String { throw assetError(error) }
                return response
            }
            let chunk = stdout.fileHandleForReading.availableData
            guard !chunk.isEmpty else { throw assetError("旧版运行时已退出") }
            readBuffer.append(chunk)
        }
    }
}

func walkAssetFiles(in root: String, _ visit: (String, String) -> Void) {
    var directories = [""]
    while let relative = directories.popLast() {
        let folder = relative.isEmpty ? root : root + "/" + relative
        guard let directory = opendir(folder) else { continue }
        while let entry = readdir(directory) {
            let record = entry.pointee
            let name = withUnsafeBytes(of: record.d_name) {
                String(decoding: $0.prefix(Int(record.d_namlen)), as: UTF8.self)
            }
            guard !name.hasPrefix(".") else { continue }
            let path = relative.isEmpty ? name : relative + "/" + name
            let type = Int32(record.d_type)
            if type == DT_DIR {
                if !name.hasSuffix(".app") { directories.append(path) }
            } else if type == DT_REG {
                visit(root + "/" + path, path)
            } else if type == DT_UNKNOWN {
                var info = stat()
                guard lstat(root + "/" + path, &info) == 0 else { continue }
                switch info.st_mode & S_IFMT {
                case S_IFDIR: directories.append(path)
                case S_IFREG: visit(root + "/" + path, path)
                default: break
                }
            }
        }
        closedir(directory)
    }
}

func assetExtension(_ path: String) -> String {
    let ext = (path as NSString).pathExtension.lowercased()
    return String(ext.prefix(while: { $0 != " " }))
}
