import Foundation

/// 压缩 / 解压（不带任何第三方库，调用系统自带的 bsdtar 和 gzip / bzip2）
///
/// - 创建：zip、加密 zip（AES-256）、7z、tar.gz、tar.xz
/// - 读取：zip、7z、rar、tar 系列（gz / bz2 / xz）、cpio，以及单个 .gz / .bz2 文件
/// - Windows 里压的 zip 文件名常是 GBK 编码，直接解压会乱码或失败：解压前把文件名改写成 UTF-8（只改名字，不动文件数据）
/// - 解压永远先放进临时目录，再按重名规则挪到目标位置，不会覆盖已有文件
enum ArchiveFormat: CaseIterable {
    case zip, zipEncrypted, sevenZip, tarGz, tarXz

    var title: String {
        switch self {
        case .zip: return "zip"
        case .zipEncrypted: return "zip（加密）…"
        case .sevenZip: return "7z"
        case .tarGz: return "tar.gz"
        case .tarXz: return "tar.xz"
        }
    }

    var ext: String {
        switch self {
        case .zip, .zipEncrypted: return "zip"
        case .sevenZip: return "7z"
        case .tarGz: return "tar.gz"
        case .tarXz: return "tar.xz"
        }
    }
}

enum ArchiveExtractMode {
    case intoFolder   // 解压到同名文件夹（压缩包里只有一个文件夹时直接放出来，不再套一层）
    case here         // 里面的每一项直接放到当前目录（重名自动改名）
}

struct ArchiveError: LocalizedError {
    enum Kind { case other, needsPassword, wrongPassword }
    var kind = Kind.other
    var message: String
    var errorDescription: String? { message }
}

enum ArchiveCore {
    private static let tarPath = "/usr/bin/bsdtar"
    private static let fm = FileManager.default

    // MARK: 识别

    private static let tarSuffixes = [".tar.gz", ".tar.bz2", ".tar.xz", ".tgz", ".tbz2", ".tbz", ".txz"]
    private static let plainExts: Set<String> = ["zip", "jar", "7z", "rar", "tar", "cpio", "gz", "bz2"]

    static func isArchive(_ url: URL) -> Bool {
        let n = url.lastPathComponent.lowercased()
        if tarSuffixes.contains(where: { n.hasSuffix($0) }) { return true }
        return plainExts.contains(url.pathExtension.lowercased())
    }

    /// 去掉压缩包扩展名后的名字
    static func baseName(of url: URL) -> String {
        let name = url.lastPathComponent
        let lower = name.lowercased()
        for s in tarSuffixes where lower.hasSuffix(s) { return String(name.dropLast(s.count)) }
        let stem = (name as NSString).deletingPathExtension
        return stem.isEmpty ? name : stem
    }

    private static func unique(_ name: String, in dir: URL) -> URL {
        var dst = dir.appendingPathComponent(name)
        guard fm.fileExists(atPath: dst.path) else { return dst }
        // 名字里可能带 .tar.gz 这样的多段扩展名：序号插在整个扩展名前面
        var stem = name, ext = ""
        let lower = name.lowercased()
        if let s = tarSuffixes.first(where: { lower.hasSuffix($0) }) {
            stem = String(name.dropLast(s.count)); ext = String(name.suffix(s.count))
        } else {
            let e = (name as NSString).pathExtension
            if !e.isEmpty { stem = (name as NSString).deletingPathExtension; ext = "." + e }
        }
        for i in 2...9999 {
            dst = dir.appendingPathComponent("\(stem) \(i)\(ext)")
            if !fm.fileExists(atPath: dst.path) { break }
        }
        return dst
    }

    // MARK: 执行外部命令

    private struct RunResult { var status: Int32; var stderr: String }

    private static func run(_ exe: String, _ args: [String], stdout: FileHandle? = nil) throws -> RunResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        // 图形程序启动时没有语言环境，bsdtar 会把中文文件名当成乱码字节
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        env["LANG"] = "en_US.UTF-8"
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = stdout ?? FileHandle.nullDevice
        let err = Pipe()
        p.standardError = err
        do { try p.run() } catch { throw ArchiveError(message: "无法启动 \(exe)：\(error.localizedDescription)") }
        let data = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return RunResult(status: p.terminationStatus, stderr: String(decoding: data, as: UTF8.self))
    }

    private static func firstLine(_ s: String) -> String {
        let line = s.split(separator: "\n").first.map(String.init) ?? s
        return line.replacingOccurrences(of: "bsdtar: ", with: "").trimmingCharacters(in: .whitespaces)
    }

    // MARK: 压缩

    static func defaultName(for urls: [URL], format: ArchiveFormat) -> String {
        let stem: String
        if urls.count == 1 {
            let u = urls[0]
            var isDir: ObjCBool = false
            fm.fileExists(atPath: u.path, isDirectory: &isDir)
            stem = isDir.boolValue ? u.lastPathComponent : (u.lastPathComponent as NSString).deletingPathExtension
        } else {
            stem = "归档"
        }
        return (stem.isEmpty ? "归档" : stem) + "." + format.ext
    }

    /// 压缩到第一个项目所在的目录，返回生成的文件（阻塞，请在后台线程调用）
    static func compress(_ urls: [URL], format: ArchiveFormat, password: String?) throws -> URL {
        guard let first = urls.first else { throw ArchiveError(message: "没有要压缩的项目") }
        let dir = first.deletingLastPathComponent()
        let out = unique(defaultName(for: urls, format: format), in: dir)
        let part = dir.appendingPathComponent(".\(UUID().uuidString).part")
        defer { try? fm.removeItem(at: part) }

        var args = ["-c"]
        switch format {
        case .zip: args += ["--format", "zip"]
        case .zipEncrypted:
            guard let pw = password, !pw.isEmpty else { throw ArchiveError(message: "密码不能为空") }
            args += ["--format", "zip", "--options", "zip:encryption=aes256", "--passphrase", pw]
        case .sevenZip: args += ["--format", "7zip"]
        case .tarGz: args += ["-z"]
        case .tarXz: args += ["-J"]
        }
        args += ["--no-mac-metadata", "--exclude", "*.DS_Store", "-f", part.path]
        for u in urls { args += ["-C", u.deletingLastPathComponent().path, u.lastPathComponent] }

        let r = try run(tarPath, args)
        guard r.status == 0 else { throw ArchiveError(message: "压缩失败：\(firstLine(r.stderr))") }
        try fm.moveItem(at: part, to: out)
        return out
    }

    // MARK: 解压

    /// 解压一个压缩包，返回放出来的顶层项目（阻塞，请在后台线程调用）
    static func extract(_ archive: URL, mode: ArchiveExtractMode, password: String?) throws -> [URL] {
        let dir = archive.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".zoomdraw-extract-\(UUID().uuidString)")
        do { try fm.createDirectory(at: tmp, withIntermediateDirectories: false) }
        catch { throw ArchiveError(message: "无法在「\(dir.lastPathComponent)」里解压：\(error.localizedDescription)") }
        var fixed: URL?
        defer {
            try? fm.removeItem(at: tmp)
            if let f = fixed { try? fm.removeItem(at: f) }
        }

        let lower = archive.lastPathComponent.lowercased()
        let isTar = tarSuffixes.contains { lower.hasSuffix($0) }
        let singleFile = !isTar && (lower.hasSuffix(".gz") || lower.hasSuffix(".bz2"))
        if singleFile {
            // 单个文件压缩：gzip / bzip2 直接还原
            let exe = lower.hasSuffix(".gz") ? "/usr/bin/gzip" : "/usr/bin/bzip2"
            let outURL = tmp.appendingPathComponent(baseName(of: archive))
            fm.createFile(atPath: outURL.path, contents: nil)
            let fh = try FileHandle(forWritingTo: outURL)
            let r = try run(exe, ["-dc", archive.path], stdout: fh)
            try? fh.close()
            guard r.status == 0 else { throw ArchiveError(message: "解压失败：\(firstLine(r.stderr))") }
        } else {
            var source = archive
            if lower.hasSuffix(".zip") || lower.hasSuffix(".jar") {
                let info = ZipInspector.inspect(archive)
                if info.encrypted && (password ?? "").isEmpty {
                    throw ArchiveError(kind: .needsPassword, message: "压缩包有密码")
                }
                if info.needsNameFix {
                    let out = dir.appendingPathComponent(".zoomdraw-fixed-\(UUID().uuidString).zip")
                    fixed = out
                    if ZipInspector.rewriteNamesAsUTF8(archive, to: out) { source = out }
                }
            }
            // 一定要带 --passphrase：没带的话，遇到加密的包 bsdtar 会卡住等输入
            let extractDir = tmp.appendingPathComponent("out")
            try fm.createDirectory(at: extractDir, withIntermediateDirectories: false)
            let r = try run(tarPath, ["-x", "-f", source.path, "-C", extractDir.path,
                                      "--passphrase", (password ?? "").isEmpty ? "-" : password!])
            if r.status != 0 {
                let e = r.stderr.lowercased()
                if e.contains("incorrect passphrase") {
                    throw ArchiveError(kind: .wrongPassword, message: "密码不对")
                }
                if e.contains("passphrase") || e.contains("encrypted") {
                    throw ArchiveError(message: "这个压缩包有密码，而该格式的加密暂不支持（只支持加密的 zip）")
                }
                if e.contains("unrecognized archive format") {
                    throw ArchiveError(message: "无法识别的压缩格式，或文件已损坏")
                }
                throw ArchiveError(message: "解压失败：\(firstLine(r.stderr))")
            }
            try moveOut(from: extractDir, to: tmp)
        }
        // 单个文件压缩（.gz / .bz2）还原出来就是一个文件，直接放在旁边，不再套文件夹
        return try place(in: tmp, archive: archive, dir: dir, mode: singleFile ? .here : mode)
    }

    /// 把 out 目录里的内容提到 tmp 根，并清掉 macOS 的垃圾文件
    private static func moveOut(from extractDir: URL, to tmp: URL) throws {
        for name in (try? fm.contentsOfDirectory(atPath: extractDir.path)) ?? [] {
            if name == "__MACOSX" || name == ".DS_Store" { continue }
            try fm.moveItem(at: extractDir.appendingPathComponent(name), to: tmp.appendingPathComponent(name))
        }
        try? fm.removeItem(at: extractDir)
    }

    private static func place(in tmp: URL, archive: URL, dir: URL, mode: ArchiveExtractMode) throws -> [URL] {
        let names = ((try? fm.contentsOfDirectory(atPath: tmp.path)) ?? [])
            .sorted()
        guard !names.isEmpty else { throw ArchiveError(message: "压缩包是空的") }

        var placed: [URL] = []
        func isDirectory(_ n: String) -> Bool {
            var d: ObjCBool = false
            fm.fileExists(atPath: tmp.appendingPathComponent(n).path, isDirectory: &d)
            return d.boolValue
        }
        let direct = mode == .here || (names.count == 1 && isDirectory(names[0]))
        if direct {
            for n in names {
                let dst = unique(n, in: dir)
                try fm.moveItem(at: tmp.appendingPathComponent(n), to: dst)
                placed.append(dst)
            }
        } else {
            let folder = unique(baseName(of: archive), in: dir)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            for n in names { try fm.moveItem(at: tmp.appendingPathComponent(n), to: folder.appendingPathComponent(n)) }
            placed.append(folder)
        }
        return placed
    }
}

// MARK: - zip 目录检查与文件名改写

enum ZipInspector {
    struct Info {
        var encrypted = false
        var needsNameFix = false
    }

    struct Entry {
        var record: Data          // 中央目录里这一项的固定 46 字节
        var name: Data
        var extra: Data
        var comment: Data
        var localOffset: UInt32
        var flags: UInt16 { UInt16(record[8]) | UInt16(record[9]) << 8 }
    }

    private static func u16(_ d: Data, _ o: Int) -> Int { Int(d[d.startIndex + o]) | Int(d[d.startIndex + o + 1]) << 8 }
    private static func u32(_ d: Data, _ o: Int) -> UInt32 {
        UInt32(d[d.startIndex + o]) | UInt32(d[d.startIndex + o + 1]) << 8
            | UInt32(d[d.startIndex + o + 2]) << 16 | UInt32(d[d.startIndex + o + 3]) << 24
    }

    /// 读中央目录；zip64、损坏的文件返回 nil
    static func readDirectory(_ url: URL) -> (entries: [Entry], cdOffset: UInt64)? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        guard let size = try? fh.seekToEnd(), size >= 22 else { return nil }
        let tailLen = min(size, 22 + 65535)
        guard (try? fh.seek(toOffset: size - tailLen)) != nil, let tail = try? fh.read(upToCount: Int(tailLen)) else { return nil }
        var eocd = -1
        var i = tail.count - 22
        while i >= 0 {
            if u32(tail, i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { return nil }
        let total = u16(tail, eocd + 10)
        let cdSize = u32(tail, eocd + 12)
        let cdOffset = u32(tail, eocd + 16)
        if total == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF { return nil }   // zip64
        guard UInt64(cdOffset) + UInt64(cdSize) <= size,
              (try? fh.seek(toOffset: UInt64(cdOffset))) != nil,
              let cd = try? fh.read(upToCount: Int(cdSize)), cd.count == Int(cdSize) else { return nil }

        var entries: [Entry] = []
        var p = 0
        while p + 46 <= cd.count {
            guard u32(cd, p) == 0x02014b50 else { return nil }
            let nameLen = u16(cd, p + 28), extraLen = u16(cd, p + 30), commentLen = u16(cd, p + 32)
            if u32(cd, p + 20) == 0xFFFF_FFFF || u32(cd, p + 24) == 0xFFFF_FFFF || u32(cd, p + 42) == 0xFFFF_FFFF { return nil }
            let end = p + 46 + nameLen + extraLen + commentLen
            guard end <= cd.count else { return nil }
            entries.append(Entry(record: cd.subdata(in: p..<(p + 46)),
                                 name: cd.subdata(in: (p + 46)..<(p + 46 + nameLen)),
                                 extra: cd.subdata(in: (p + 46 + nameLen)..<(p + 46 + nameLen + extraLen)),
                                 comment: cd.subdata(in: (p + 46 + nameLen + extraLen)..<end),
                                 localOffset: u32(cd, p + 42)))
            p = end
        }
        return (entries, UInt64(cdOffset))
    }

    private static func isASCII(_ d: Data) -> Bool { !d.contains { $0 >= 0x80 } }
    private static func isValidUTF8(_ d: Data) -> Bool { String(data: d, encoding: .utf8) != nil }

    /// 没有标记 UTF-8、又含有非 UTF-8 字节的文件名
    private static func needsFix(_ e: Entry) -> Bool {
        e.flags & 0x800 == 0 && !isASCII(e.name) && !isValidUTF8(e.name)
    }

    static func inspect(_ url: URL) -> Info {
        guard let dir = readDirectory(url) else { return Info() }
        var info = Info()
        for e in dir.entries {
            if e.flags & 1 != 0 { info.encrypted = true }
            if needsFix(e) { info.needsNameFix = true }
        }
        return info
    }

    private static let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))

    /// 把非 UTF-8 的文件名按 GBK（GB18030）转成 UTF-8，写成新的 zip；失败返回 false，调用方退回原文件
    static func rewriteNamesAsUTF8(_ src: URL, to dst: URL) -> Bool {
        guard let dir = readDirectory(src) else { return false }
        let entries = dir.entries
        var newNames: [Data] = []
        for e in entries {
            if needsFix(e), let s = String(data: e.name, encoding: gb18030), let d = s.data(using: .utf8) {
                newNames.append(d)
            } else {
                newNames.append(e.name)
            }
        }
        guard let input = try? FileHandle(forReadingFrom: src) else { return false }
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: dst.path, contents: nil),
              let out = try? FileHandle(forWritingTo: dst) else { return false }
        defer { try? out.close() }

        func le16(_ v: Int) -> Data { Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]) }
        func le32(_ v: UInt32) -> Data { Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]) }

        // 按在文件里的先后顺序处理，每一项的数据 = 到下一项本地头（最后一项到中央目录）之间的所有字节
        let order = entries.indices.sorted { entries[$0].localOffset < entries[$1].localOffset }
        var newOffsets = [UInt32](repeating: 0, count: entries.count)
        var written: UInt64 = 0
        do {
            for (k, idx) in order.enumerated() {
                let e = entries[idx]
                let spanEnd = k + 1 < order.count ? UInt64(entries[order[k + 1]].localOffset) : dir.cdOffset
                try input.seek(toOffset: UInt64(e.localOffset))
                guard let head = try input.read(upToCount: 30), head.count == 30, u32(head, 0) == 0x04034b50 else { return false }
                let oldNameLen = u16(head, 26), extraLen = u16(head, 28)
                let extra = try input.read(upToCount: oldNameLen + extraLen).map { $0.suffix(extraLen) } ?? Data()
                let dataStart = UInt64(e.localOffset) + 30 + UInt64(oldNameLen + extraLen)
                guard dataStart <= spanEnd, extra.count == extraLen else { return false }

                var flags = u16(head, 6)
                if newNames[idx] != e.name { flags |= 0x800 }
                var newHead = head
                newHead.replaceSubrange(6..<8, with: le16(flags))
                newHead.replaceSubrange(26..<28, with: le16(newNames[idx].count))
                newOffsets[idx] = UInt32(truncatingIfNeeded: written)
                if written > UInt64(UInt32.max) - 1_000_000 { return false }   // 会超出 zip 的 4GB 偏移，不改写
                try out.write(contentsOf: newHead)
                try out.write(contentsOf: newNames[idx])
                try out.write(contentsOf: Data(extra))
                written += UInt64(30 + newNames[idx].count + extraLen)

                // 数据部分分块复制
                var remaining = spanEnd - dataStart
                while remaining > 0 {
                    let n = Int(min(remaining, 4 << 20))
                    guard let chunk = try input.read(upToCount: n), !chunk.isEmpty else { return false }
                    try out.write(contentsOf: chunk)
                    remaining -= UInt64(chunk.count)
                    written += UInt64(chunk.count)
                }
            }

            let cdStart = written
            var cdSize: UInt64 = 0
            for (i, e) in entries.enumerated() {
                var rec = e.record
                var flags = e.flags
                if newNames[i] != e.name { flags |= 0x800 }
                rec.replaceSubrange(8..<10, with: le16(Int(flags)))
                rec.replaceSubrange(28..<30, with: le16(newNames[i].count))
                rec.replaceSubrange(42..<46, with: le32(newOffsets[i]))
                for part in [rec, newNames[i], e.extra, e.comment] { try out.write(contentsOf: part) }
                cdSize += UInt64(46 + newNames[i].count + e.extra.count + e.comment.count)
            }
            var eocd = le32(0x06054b50)
            eocd += le16(0) + le16(0) + le16(entries.count) + le16(entries.count)
            eocd += le32(UInt32(truncatingIfNeeded: cdSize)) + le32(UInt32(truncatingIfNeeded: cdStart)) + le16(0)
            try out.write(contentsOf: eocd)
        } catch {
            return false
        }
        return true
    }
}
