import Foundation
import Combine
import CryptoKit

// MARK: - 0.8.14：双向真文件传输（对齐 UU 远程 / REA rpc_file_transfer.proto）

enum TransferDir: String {
    case send      // 本机 -> 被控端「下载\GVRC 接收」
    case receive   // 被控端 -> 本机「GVRC 接收」
}

enum TransferState: String {
    case waiting, running, paused, done, failed, cancelled
}

struct TransferRecord: Identifiable {
    let id: UInt32
    let name: String
    var size: UInt64
    var got: UInt64 = 0
    var dir: TransferDir
    var state: TransferState = .waiting
    var message: String = ""
    var remotePath: String = ""
    var localPath: String = ""
}

struct RemoteEntry: Identifiable {
    let name: String
    let path: String
    let isDir: Bool
    let size: UInt64
    let mtime: Int64
    var id: String { path }
}

/// 0.8.16：流式上传源（文件 URL，绝不把整文件读进内存）。
struct UploadItem {
    let name: String
    let url: URL
    let temp: Bool   // PHPicker 复制出的临时文件，传完删除
}

/// 双向文件传输调度器：挂接在 SessionEngine 上，走真实 GVRC 控制协议。
/// 上传：FileOffer → 等 FileAccept(resumeFrom) → FileChunk(64KB) → FileFinish → 等 FileDone
/// 下载：DirListReq → DownloadReq(id,fromOffset,path) → FileAccept(总大小) → FileChunk… → FileFinish → 回 FileDone
final class FileTransferManager: ObservableObject {
    @Published private(set) var records: [TransferRecord] = []
    @Published private(set) var entries: [RemoteEntry] = []
    @Published var dirPath = ""
    @Published var dirMessage = ""
    @Published var busyDir = false

    // 连接、取消和暂停属于单次任务。旧任务只能访问它发起时的连接。
    private final class Job {
        let id: UInt32
        let client: RemoteClient
        let condition = NSCondition()
        var active = true
        var paused = false
        var accepted: UInt64?
        var finishing = false
        var lastProgress = SessionEngine.nowMs()
        var verifying = false
        let part: URL?
        let name: String
        let size: UInt64
        // 以下字段只在 ioQueue 访问。
        var file: FileHandle?
        var seq: UInt32 = 0
        var received: UInt64 = 0
        var lastUI: UInt64 = 0

        init(_ id: UInt32, _ client: RemoteClient, name: String, size: UInt64, part: URL? = nil) {
            self.id = id
            self.client = client
            self.name = name
            self.size = size
            self.part = part
        }

        func synced<T>(_ block: () -> T) -> T {
            condition.lock()
            defer { condition.unlock() }
            return block()
        }

        func ready() -> Bool {
            synced {
                while active && paused { condition.wait() }
                return active
            }
        }

        func awaitAccept() -> UInt64? {
            synced {
                let deadline = Date().addingTimeInterval(25)
                while active && accepted == nil && condition.wait(until: deadline) {}
                return active ? accepted : nil
            }
        }
    }

    private weak var engine: SessionEngine?
    private let registry = NSLock()
    private var jobs: [UInt32: Job] = [:]
    private var nextID = UInt32.random(in: 1...0x1FFF_FFFF)
    private var nextReqId: UInt32 = 0
    private var pendingDir: UInt32?
    private var closed = false
    private(set) var peer = UUID().uuidString
    private let ioQueue = DispatchQueue(label: "gvrc.fileio", qos: .utility)
    private let writeSlots = DispatchSemaphore(value: 32)
    private let verifyQueue = DispatchQueue(label: "gvrc.verify", qos: .utility)
    private let uploadQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "gvrc.upload"
        q.qualityOfService = .utility
        q.maxConcurrentOperationCount = 3
        return q
    }()

    static var receiveDirectory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("GVRC 接收", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var tempDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("GVRC Upload", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init(engine: SessionEngine) {
        self.engine = engine
        engine.onFileAccept = { [weak self] id, value in self?.handleAccept(id, value) }
        engine.onFileChunk = { [weak self] id, seq, data in self?.handleChunk(id, seq, data) }
        engine.onFileFinish = { [weak self] id in self?.handleFinish(id) }
        engine.onFileResult = { [weak self] id, ok, msg in self?.onFileResult(id: id, ok: ok, message: msg) }
        engine.onDirList = { [weak self] reqId, ok, msg, path, list in
            self?.handleDirList(reqId: reqId, ok: ok, msg: msg, path: path, list: list)
        }
    }

    func setPeer(_ id: String) {
        // 只有已确认的设备 ID 可跨会话复用断点。回环端口、临时地址不具备设备身份。
        peer = id.utf8.count == 9 && id.utf8.allSatisfy { (48...57).contains($0) } ? id : UUID().uuidString
    }

    private func client() -> RemoteClient? {
        guard !closed, let c = engine?.transferClient() else {
            dirMessage = engine?.viewOnly == true ? "仅观看时不能传输文件" : "连接未就绪，请重连后再试"
            return nil
        }
        return c
    }

    private func job(_ id: UInt32) -> Job? {
        registry.lock(); defer { registry.unlock() }
        return jobs[id]
    }

    private func register(_ client: RemoteClient, name: String, size: UInt64, part: URL? = nil) -> Job? {
        registry.lock(); defer { registry.unlock() }
        if let part = part, jobs.values.contains(where: { $0.part == part }) { return nil }
        nextID = nextID % 0x3FFF_FFFF + 1
        let id = nextID | (part == nil ? 0 : 0x4000_0000)
        let j = Job(id, client, name: name, size: size, part: part)
        jobs[id] = j
        return j
    }

    // 从注册表取走任务即取得唯一的收尾权，迟到的拒绝、进度或成功不再覆盖终态。
    private func take(_ j: Job) -> Bool {
        registry.lock()
        guard jobs[j.id] === j else { registry.unlock(); return false }
        jobs.removeValue(forKey: j.id)
        registry.unlock()
        j.synced {
            j.active = false
            j.condition.broadcast()
        }
        return true
    }

    private func addRecord(_ r: TransferRecord) {
        records.insert(r, at: 0)
        if records.count > 120, let idx = records.lastIndex(where: { [.done, .failed, .cancelled].contains($0.state) }) {
            records.remove(at: idx)
        }
    }

    private func update(_ j: Job, _ block: @escaping (inout TransferRecord) -> Void) {
        DispatchQueue.main.async {
            guard let idx = self.records.firstIndex(where: { $0.id == j.id }),
                  ![.done, .failed, .cancelled].contains(self.records[idx].state) else { return }
            var record = self.records[idx]
            block(&record)
            if j.synced({ j.active && j.paused }) {
                record.state = .paused
                record.message = "已暂停"
            }
            self.records[idx] = record
        }
    }

    private func fail(_ j: Job, _ text: String, cancel: Bool = true, discard: Bool = false, state: TransferState = .failed) {
        guard take(j) else { return }
        if cancel { j.client.sendFileCancel(id: j.id) }
        if let part = j.part {
            ioQueue.async {
                try? j.file?.close()
                j.file = nil
                if discard { try? FileManager.default.removeItem(at: part) }
            }
        }
        update(j) { $0.state = state; $0.message = text }
    }

    private func watch(_ j: Job) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak j] in
            guard let self = self, let j = j, self.job(j.id) === j else { return }
            let expired = j.synced { !j.paused && SessionEngine.nowMs() &- j.lastProgress >= (j.verifying ? 120_000 : 30_000) }
            if expired { self.fail(j, "等待传输确认超时，请重试") }
            else { self.watch(j) }
        }
    }

    func upload(sources: [UploadItem], selectedPeer: String? = nil) {
        guard selectedPeer == nil || selectedPeer == peer, let c = client() else {
            if let old = selectedPeer, old != peer { dirMessage = "已切换设备，请重新选择文件" }
            for f in sources where f.temp { try? FileManager.default.removeItem(at: f.url) }
            return
        }
        for f in sources {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: f.url.path),
                  let length = attrs[.size] as? NSNumber, attrs[.type] as? FileAttributeType == .typeRegular,
                  let j = register(c, name: f.name, size: length.uint64Value) else {
                dirMessage = "文件不可读，请重新选择"
                if f.temp { try? FileManager.default.removeItem(at: f.url) }
                continue
            }
            addRecord(TransferRecord(id: j.id, name: f.name, size: j.size, dir: .send,
                                     message: "等待被控端确认…", remotePath: "下载\\GVRC 接收"))
            uploadQueue.addOperation { [weak self] in
                defer { if f.temp { try? FileManager.default.removeItem(at: f.url) } }
                self?.sendOne(j, url: f.url)
            }
        }
    }

    private func readPrefix(_ j: Job, _ file: FileHandle, _ offset: UInt64) throws -> [UInt8] {
        if offset == 0 { return [] }
        update(j) { $0.message = "正在校验断点…" }
        var hash = SHA256()
        var left = offset
        while left > 0 {
            let want = Int(min(UInt64(Msg.fileChunkMax), left))
            guard j.ready(), let part = try file.read(upToCount: want), !part.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            hash.update(data: part)
            left -= UInt64(part.count)
        }
        return Array(hash.finalize())
    }

    private func sendOne(_ j: Job, url: URL) {
        guard j.ready() else { return }
        guard j.size <= 8 * 1024 * 1024 * 1024 else { fail(j, "文件超过 8 GB 上限", cancel: false); return }
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            guard j.ready() else { return }
            guard j.client.sendFileOffer(id: j.id, size: j.size, name: j.name) else {
                fail(j, "连接已中断，发送请求失败", cancel: false); return
            }
            guard let from = j.awaitAccept() else { fail(j, "被控端未确认接收（超时）"); return }
            guard from <= j.size else { fail(j, "被控端断点无效，请重发"); return }
            let prefix = try readPrefix(j, file, from)
            update(j) { $0.state = .running; $0.got = from; $0.message = "正在发送…" }
            var off = from
            var seq: UInt32 = 0
            var lastUI: UInt64 = 0
            while off < j.size {
                guard j.ready() else { return }
                let want = Int(min(UInt64(Msg.fileChunkMax), j.size - off))
                guard let part = try file.read(upToCount: want), !part.isEmpty else {
                    fail(j, "读取不完整，文件可能已变更"); return
                }
                guard j.ready() else { return }
                guard j.client.sendFileChunk(id: j.id, seq: seq, data: [UInt8](part)) else {
                    fail(j, "连接中断，发送分片失败"); return
                }
                off += UInt64(part.count)
                seq &+= 1
                let now = SessionEngine.nowMs()
                if now &- lastUI >= 120 {
                    lastUI = now
                    update(j) { [off] in $0.got = off; $0.message = "正在发送… \(off * 100 / max(1, j.size))%" }
                }
            }
            guard j.ready() else { return }
            j.synced { j.finishing = true; j.paused = false; j.verifying = !prefix.isEmpty; j.lastProgress = SessionEngine.nowMs() }
            guard j.client.sendFileFinish(id: j.id, prefix: prefix) else { fail(j, "未能发送完成确认"); return }
            update(j) { $0.got = j.size; $0.message = prefix.isEmpty ? "已发送，等待被控端保存…" : "已发送，电脑正在校验断点…" }
            watch(j)
        } catch { fail(j, "无法读取所选文件，请重新选择") }
    }

    func onFileResult(id: UInt32, ok: Bool, message: String) {
        guard let j = job(id) else { return }
        if !ok {
            fail(j, message.isEmpty ? "被控端拒绝传输" : message, cancel: false, discard: message.hasSuffix("断点内容已变化，请重新传输"))
            return
        }
        guard j.part == nil, j.synced({ j.finishing }), take(j) else { return }
        update(j) { $0.state = .done; $0.got = j.size; $0.message = message.isEmpty ? "已发送" : message }
    }

    private func beginDirectoryRequest(_ send: (RemoteClient, UInt32) -> Void) {
        guard let c = client() else { return }
        nextReqId &+= 1
        let id = nextReqId
        pendingDir = id
        busyDir = true
        dirMessage = ""
        send(c, id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self = self, self.pendingDir == id else { return }
            self.pendingDir = nil
            self.busyDir = false
            self.dirMessage = "目录响应超时，请刷新"
        }
    }

    func requestDir(_ path: String = "") {
        beginDirectoryRequest { $0.requestDirList(reqId: $1, path: path) }
    }

    private func parent(_ path: String) -> String {
        let parts = path.split(separator: "\\").map(String.init)
        return parts.count > 1 ? parts.dropLast().joined(separator: "\\") : ""
    }

    func goUp() { if !dirPath.isEmpty { requestDir(parent(dirPath)) } }

    func mkdir(_ name: String) {
        guard !name.isEmpty, !dirPath.isEmpty else { return }
        beginDirectoryRequest { $0.sendDirOp(reqId: $1, op: Msg.dirOpMkdir, path: dirPath, newName: name) }
    }

    func rename(_ entry: RemoteEntry, to newName: String) {
        guard !newName.isEmpty, entry.name != "..", entries.contains(where: { $0.path == entry.path }) else { return }
        beginDirectoryRequest { $0.sendDirOp(reqId: $1, op: Msg.dirOpRename, path: entry.path, newName: newName) }
    }

    func delete(_ entry: RemoteEntry) {
        guard entry.name != "..", entries.contains(where: { $0.path == entry.path }) else { return }
        beginDirectoryRequest { $0.sendDirOp(reqId: $1, op: Msg.dirOpDelete, path: entry.path) }
    }

    private static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\") &&
            !name.contains(":") && !name.contains("\0") && name.utf8.count <= 255
    }

    private func handleDirList(reqId: UInt32, ok: Bool, msg: String, path: String, list: [Msg.RemoteDirEntry]) {
        guard reqId == pendingDir else { return }
        pendingDir = nil
        busyDir = false
        dirMessage = msg.isEmpty ? (ok ? (list.isEmpty ? "此目录为空" : "") : "目录读取失败") : msg
        if !ok && path.isEmpty { return }
        dirPath = path
        var out: [RemoteEntry] = []
        if !path.isEmpty { out.append(RemoteEntry(name: "..", path: parent(path), isDir: true, size: 0, mtime: 0)) }
        for e in list where Self.validName(e.name) {
            let full = path.isEmpty ? e.name : (path.hasSuffix("\\") ? path + e.name : path + "\\" + e.name)
            out.append(RemoteEntry(name: e.name, path: full, isDir: e.isDir, size: e.size, mtime: e.mtime))
        }
        out.sort { a, b in
            if a.name == ".." { return b.name != ".." }
            if b.name == ".." { return false }
            if a.isDir != b.isDir { return a.isDir }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        entries = out
    }

    private func partialURL(for entry: RemoteEntry) -> URL {
        let stamp = entry.mtime > 0 ? String(entry.mtime) : UUID().uuidString
        let key = "\(peer)\0\(entry.path)\0\(entry.size)\0\(stamp)"
        let tag = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return Self.tempDirectory.appendingPathComponent("recv-" + tag + ".gvrcpart")
    }

    func download(_ entry: RemoteEntry) {
        guard !entry.isDir, let c = client() else { return }
        guard Self.validName(entry.name), entry.size <= 8 * 1024 * 1024 * 1024 else {
            dirMessage = "文件名无效或文件超过 8 GB"; return
        }
        let part = partialURL(for: entry)
        guard let j = register(c, name: entry.name, size: entry.size, part: part) else {
            dirMessage = "该文件正在接收中"; return
        }
        addRecord(TransferRecord(id: j.id, name: entry.name, size: entry.size, dir: .receive,
                                 message: "请求被控端文件…", remotePath: entry.path))
        ioQueue.async {
            guard j.synced({ j.active }) else { return }
            let fm = FileManager.default
            if let attr = try? fm.attributesOfItem(atPath: part.path) {
                guard attr[.type] as? FileAttributeType == .typeRegular else {
                    self.fail(j, "临时文件异常", cancel: false); return
                }
                let offset = (attr[.size] as? NSNumber)?.uint64Value ?? 0
                if offset > j.size { try? fm.removeItem(at: part) }
                else { j.received = offset }
            }
            self.update(j) { [offset = j.received] in $0.got = offset }
            guard j.synced({ j.active }) else { return }
            self.verifyQueue.async { [offset = j.received] in
                do {
                    var proof: [UInt8] = []
                    if offset > 0 {
                        let fh = try FileHandle(forReadingFrom: part)
                        defer { try? fh.close() }
                        proof = try self.readPrefix(j, fh, offset)
                    }
                    guard j.synced({ j.verifying = offset > 0; j.lastProgress = SessionEngine.nowMs(); return j.active }) else { return }
                    if offset > 0 { self.update(j) { $0.message = "电脑正在校验断点…" } }
                    c.requestDownload(id: j.id, fromOffset: offset, path: entry.path, prefix: proof)
                    self.watch(j)
                } catch { self.fail(j, "读取断点失败，请重新下载", cancel: false, discard: true) }
            }
        }
    }

    private func handleAccept(_ id: UInt32, _ value: UInt64) {
        guard let j = job(id) else { return }
        let first = j.synced { () -> Bool in
            guard j.active && j.accepted == nil else { return false }
            j.accepted = value
            j.verifying = false
            j.lastProgress = SessionEngine.nowMs()
            j.condition.broadcast()
            return true
        }
        guard first, let part = j.part else { return }
        guard value == j.size else { fail(j, "电脑上的文件大小已变，请刷新后重试", discard: true); return }
        ioQueue.async {
            guard j.synced({ j.active }) else { return }
            do {
                if !FileManager.default.fileExists(atPath: part.path) {
                    try Data().write(to: part, options: .withoutOverwriting)
                }
                let fh = try FileHandle(forWritingTo: part)
                j.file = fh
                guard try fh.seekToEnd() == j.received else { self.fail(j, "本地断点已变更", discard: true); return }
                if j.synced({ j.paused }) { j.client.sendFilePause(id: id, paused: true) }
                self.update(j) { $0.state = .running; $0.message = "正在接收…" }
            } catch { self.fail(j, "无法创建接收文件，请检查存储空间") }
        }
    }

    private func handleChunk(_ id: UInt32, _ seq: UInt32, _ data: [UInt8]) {
        guard let j = job(id), j.part != nil else { return }
        guard !data.isEmpty, data.count <= Msg.fileChunkMax else { fail(j, "分片长度错误", discard: true); return }
        guard writeSlots.wait(timeout: .now() + 2) == .success else {
            fail(j, "存储写入过慢，已保留断点"); return
        }
        ioQueue.async {
            defer { self.writeSlots.signal() }
            guard j.synced({ j.active }) else { return }
            guard let file = j.file, seq == j.seq, j.received + UInt64(data.count) <= j.size else {
                self.fail(j, "数据分片异常，请重新下载", discard: true); return
            }
            do { try file.write(contentsOf: Data(data)) }
            catch { self.fail(j, "写入失败，请检查存储空间", discard: true); return }
            j.received += UInt64(data.count)
            j.seq &+= 1
            let now = SessionEngine.nowMs()
            j.synced { j.lastProgress = now }
            if now &- j.lastUI >= 120 {
                j.lastUI = now
                self.update(j) { [got = j.received] in
                    $0.got = got
                    $0.message = "正在接收… \(got * 100 / max(1, j.size))%"
                }
            }
        }
    }

    private func publish(_ part: URL, name: String) throws -> URL {
        let base = Self.receiveDirectory
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        for i in 0...9999 {
            let candidate = i == 0 ? name : "\(stem) (\(i))\(suffix)"
            let dest = base.appendingPathComponent(candidate)
            if FileManager.default.fileExists(atPath: dest.path) { continue }
            do {
                try FileManager.default.moveItem(at: part, to: dest)
                return dest
            } catch let error as CocoaError where error.code == .fileWriteFileExists { continue }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    private func handleFinish(_ id: UInt32) {
        guard let j = job(id), let part = j.part else { return }
        ioQueue.async {
            guard self.take(j) else { return }
            let fh = j.file
            j.file = nil
            do {
                try fh?.close()
                guard fh != nil, j.received == j.size,
                      let len = try FileManager.default.attributesOfItem(atPath: part.path)[.size] as? NSNumber,
                      len.uint64Value == j.size else {
                    try? FileManager.default.removeItem(at: part)
                    j.client.sendFileDone(id: id, ok: false, message: "文件长度不符")
                    self.update(j) { $0.state = .failed; $0.message = "文件不完整，请重新下载" }
                    return
                }
                let dest = try self.publish(part, name: j.name)
                j.client.sendFileDone(id: id, ok: true, message: dest.lastPathComponent)
                self.update(j) {
                    $0.state = .done; $0.got = j.size; $0.localPath = dest.path
                    $0.message = "已保存为 \(dest.lastPathComponent)"
                }
            } catch {
                j.client.sendFileDone(id: id, ok: false, message: "本地保存失败")
                self.update(j) { $0.state = .failed; $0.message = "保存失败，原有文件未变更" }
            }
        }
    }

    private func setPaused(_ id: UInt32, _ paused: Bool) {
        guard let j = job(id) else { return }
        let changed = j.synced { () -> Bool in
            guard j.active && !j.finishing && j.paused != paused else { return false }
            j.paused = paused
            j.lastProgress = SessionEngine.nowMs()
            j.condition.broadcast()
            return true
        }
        if !changed { return }
        if j.part != nil { j.client.sendFilePause(id: id, paused: paused) }
        update(j) {
            $0.state = paused ? .paused : .running
            $0.message = paused ? "已暂停" : "继续传输…"
        }
    }

    func pause(_ id: UInt32) { setPaused(id, true) }
    func resume(_ id: UInt32) { setPaused(id, false) }
    func cancel(_ id: UInt32) {
        if let j = job(id) { fail(j, "已取消", discard: true, state: .cancelled) }
    }

    func resetForReconnect(viewOnly: Bool = false) {
        registry.lock()
        let stale = Array(jobs.values)
        registry.unlock()
        for j in stale {
            fail(j, viewOnly ? "已切换为仅观看" : "连接已断开，请重新发起传输", cancel: viewOnly)
        }
        pendingDir = nil
        busyDir = false
        entries = []
        dirPath = ""
        dirMessage = ""
    }

    func close() {
        guard !closed else { return }
        closed = true
        resetForReconnect()
        engine = nil
    }
}
