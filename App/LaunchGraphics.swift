import Foundation

struct LaunchGraphics: Equatable {
    let arguments: [String]
    let summary: String

    static func firstRun(_ entry: LaunchEntry, directory: String, guestRoot: URL) -> LaunchGraphics {
        let unchanged = LaunchGraphics(arguments: [], summary: "quality managed by the game")
        let explicit = LaunchGraphics(arguments: [], summary: "keeping the launch entry's graphics options")
        let args = entry.arguments.map { $0.lowercased() }
        let root = guestRoot.resolvingSymlinksInPath()
        let common = root.appendingPathComponent("home/deck/.local/share/Steam/steamapps/common")
        let install = (directory.hasPrefix("/") ? root : common).appendingPathComponent(directory)
            .standardizedFileURL.resolvingSymlinksInPath()
        guard install.path.hasPrefix(root.path + "/"), !entry.executable.hasPrefix("/"),
              !entry.executable.split(separator: "/").contains("..") else { return unchanged }

        func file(_ path: String) -> URL? {
            let url = install.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
            guard url.path.hasPrefix(install.path + "/"), FileManager.default.fileExists(atPath: url.path) else { return nil }
            return url
        }

        let program = entry.executable as NSString
        let stem = ["x86", "x86_64", "sh", "bin"].contains(program.pathExtension.lowercased())
            ? program.deletingPathExtension : entry.executable
        var settings = file(stem + "_Data/globalgamemanagers")
        if settings == nil, program.pathExtension == "sh" {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: install.path)) ?? []
            let candidates = names.filter { $0.hasSuffix("_Data") }
            if candidates.count == 1 { settings = file(candidates[0] + "/globalgamemanagers") }
        }
        if let settings {
            guard !args.contains(where: { $0 == "-screen-quality" || $0.hasPrefix("-screen-quality=") }) else {
                return explicit
            }
            guard let name = UnityQuality.lowest(in: settings) else { return unchanged }
            return LaunchGraphics(arguments: ["-screen-quality", name], summary: "requesting Unity quality \(name)")
        }

        if file("Engine/Binaries/Linux") != nil && file("Engine/Content") != nil {
            guard !args.contains(where: { $0.hasPrefix("-ini:gameusersettings:") || $0.hasPrefix("-execcmds=")
                || $0.hasPrefix("-qualitylevel=") || $0.hasPrefix("-sg.") }) else { return explicit }
            let groups = ["ViewDistance", "AntiAliasing", "Shadow", "GlobalIllumination", "Reflection",
                          "PostProcess", "Texture", "Effects", "Foliage", "Shading", "Landscape"]
            let values = groups.map { "[ScalabilityGroups]:sg.\($0)Quality=0" }.joined(separator: ",")
            return LaunchGraphics(arguments: ["-ini:GameUserSettings:" + values], summary: "requesting Unreal low quality")
        }

        if ["bin", "bin/linux32", "bin/linux64"].contains(where: { folder in
            ["", "_client"].contains { suffix in
                file("\(folder)/engine\(suffix).so") != nil && file("\(folder)/materialsystem\(suffix).so") != nil
            }
        }) {
            guard !args.contains("-autoconfig"), !args.contains("+exec") else { return explicit }
            let options = [("+mat_picmip", "2"), ("+r_rootlod", "2"), ("+mat_antialias", "0"),
                           ("+mat_forceaniso", "1"), ("+r_shadowrendertotexture", "0"),
                           ("+r_waterforceexpensive", "0"), ("+r_waterforcereflectentities", "0")]
            let extra = options.filter { !args.contains($0.0) }.flatMap { [$0.0, $0.1] }
            return extra.isEmpty ? explicit : LaunchGraphics(arguments: extra, summary: "requesting Source low quality")
        }
        return unchanged
    }
}

// Unity's -screen-quality takes a project-defined name. Class 47 stores the levels from lowest to highest.
private struct UnityQuality {
    let data: Data
    var offset = 0

    static func lowest(in url: URL) -> String? {
        guard let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              info.isRegularFile == true, let size = info.fileSize, size > 20, size <= 16 * 1024 * 1024,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        var reader = UnityQuality(data: data)
        return try? reader.firstName()
    }

    private enum Invalid: Error { case file }

    private mutating func read(_ count: Int, bigEndian: Bool = false) throws -> Int {
        guard offset >= 0, offset <= data.count - count else { throw Invalid.file }
        var value: UInt64 = 0
        for i in 0..<count {
            let byte = data[offset + (bigEndian ? i : count - i - 1)]
            value = (value << 8) | UInt64(byte)
        }
        offset += count
        guard let result = Int(exactly: value) else { throw Invalid.file }
        return result
    }

    private mutating func firstName() throws -> String? {
        offset = 8
        let version = try read(4, bigEndian: true)
        guard (17...22).contains(version), data[16] == 0 else { return nil }
        if version == 22 { offset = 32 }
        let base = try read(version == 22 ? 8 : 4, bigEndian: true)
        offset = version == 22 ? 48 : 20
        guard base <= data.count, offset < base,
              let end = data[offset..<base].prefix(96).firstIndex(of: 0) else { return nil }
        offset = end + 5
        let tree = try read(1)
        let types = try read(4)
        guard tree <= 1, types <= 4096 else { return nil }
        var qualityType: Int?
        for i in 0..<types {
            let id = try read(4)
            if id == 47 { qualityType = i }
            offset += 19 + (id == 114 ? 16 : 0)
            if tree == 1 {
                let nodes = try read(4)
                let strings = try read(4)
                offset += nodes * (version >= 19 ? 32 : 24) + strings
                if version >= 21 {
                    let dependencies = try read(4)
                    offset += dependencies * 4
                }
            }
        }
        guard let qualityType else { return nil }
        let objects = try read(4)
        guard objects <= 65536 else { return nil }
        for _ in 0..<objects {
            offset = ((offset + 3) & ~3) + 8
            let start = try read(version == 22 ? 8 : 4)
            let size = try read(4)
            let type = try read(4)
            guard offset <= base else { return nil }
            if type != qualityType { continue }
            guard start <= data.count - base, size <= data.count - base - start, size >= 12 else { return nil }
            offset = base + start + 4
            let levels = try read(4)
            let length = try read(4)
            guard (1...128).contains(levels), (1...128).contains(length), length <= size - 12,
                  let name = String(data: data[offset..<(offset + length)], encoding: .utf8),
                  !name.hasPrefix("-"), !name.hasPrefix("+"), name.rangeOfCharacter(from: .controlCharacters) == nil,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return name
        }
        return nil
    }
}
