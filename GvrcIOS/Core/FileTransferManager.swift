import Foundation
import Combine
import UIKit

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
    @Published var dirPath: String = ""
    @Published var dirMessage: String = ""
    @Published var busyDir = false

    private weak var engine: SessionEngine?
    private let cond = NSCondition()
    private var accepts: [UInt32: UInt64] = [:]
    private let lock = NSLock()
    private var paused = Set<UInt32>()
    private var cancelled = Set<UInt32>()
    private let stateLock = NSLock()
    private var handles: [UInt32: FileHandle] = [:]
    private var partUrls: [UInt32: URL] = [:]
    private var targetNames: [UInt32: String] = [:]
    private var targetPaths: [UInt32: String] = [:]
    private var targetSizes: [UInt32: UInt64] = [:]
    private var downloadIds = Set<UInt32>()
    private var nextReqId: UInt32 = 1
    /// 0.8.17：进度节流按传输 id 独立计时，避免多文件并发时共享时间戳导致部分记录进度饥饿。
    private var lastUiAt: [UInt32: UInt64] = [:]
    /// 0.8.17：下载写盘单队列（FIFO 保序）；上传改独立并发队列，杜绝长等待/暂停堵死下载落盘。
    private let ioQueue = DispatchQueue(label: "gvrc.fileio", qos: .utility)
    private let uploadQueue = DispatchQueue(label: "gvrc.fileupload", qos: .utility, attributes: .concurrent)
    private let uploadGate = DispatchSemaphore(value: 3)
    private let recordsLock = NSLock()

    private func withState<T>(_ block: () -> T) -> T {
        stateLock.lock(); defer { stateLock.unlock() }
        return block()
    }

    /// 0.8.17：records 供非主线程控制方法读取时的安全快照。
    private func snapshotRecords() -> [TransferRecord] {
        recordsLock.lock(); defer { recordsLock.unlock() }
        return records
    }

    /// 本机下载落盘目录（Documents/GVRC 接收），可通过系统「文件」App 查看并分享。
    static var receiveDirectory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("GVRC 接收", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 0.8.16：PHPicker 临时导出文件落点，传完即删，不占相册/文档内存。
    static var tempDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("GVRC Upload", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init(engine: SessionEngine) {
        self.engine = engine
        engine.onFileAccept = { [weak self] id, value in self?.handleAccept(id: id, value: value) }
        engine.onFileChunk = { [weak self] id, seq, data in self?.handleChunk(id: id, seq: seq, data: data) }
        engine.onFileFinish = { [weak self] id in self?.handleFinish(id: id) }
        engine.onDirList = { [weak self] reqId, ok, msg, path, list in
            self?.handleDirList(ok: ok, msg: msg, path: path, list: list)
        }
        engine.onFileResult = { [weak self] id, ok, msg in
            // 上传方向：Host 落盘结果，按 id 精确匹配（多文件并发不串台）
            self?.onFileResult(id: id, ok: ok, message: msg)
        }
    }

    deinit {
        withState {
            handles.values.forEach { try? $0.close() }
            handles.removeAll()
        }
    }

    // MARK: - 状态更新（一律主线程，recordsLock 保护跨线程快照）

    private func update(_ id: UInt32, _ block: @escaping (inout TransferRecord) -> Void) {
        DispatchQueue.main.async {
            self.recordsLock.lock(); defer { self.recordsLock.unlock() }
            guard let idx = self.records.firstIndex(where: { $0.id == id }) else { return }
            block(&self.records[idx])
        }
    }

    /// 同步插入记录：保证上传/下载任务派发前记录已存在，避免首条 update 丢失。
    private func addRecord(_ r: TransferRecord) {
        if !Thread.isMainThread {
            DispatchQueue.main.sync { self.addRecord(r) }
            return
        }
        recordsLock.lock(); defer { recordsLock.unlock() }
        records.insert(r, at: 0)
        if records.count > 120 { records.removeLast(records.count - 120) }
    }

    private func isPaused(_ id: UInt32) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return paused.contains(id)
    }
    private func isCancelled(_ id: UInt32) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled.contains(id)
    }

    // MARK: - 上传（本机 -> 被控端）

    /// 0.8.16：流式上传（相册/文档统一给文件 URL，绝不整文件读进内存）。
    func upload(sources: [UploadItem]) {
        guard let eng = engine else {
            sources.filter { $0.temp }.forEach { try? FileManager.default.removeItem(at: $0.url) }
            return
        }
        for (idx, f) in sources.enumerated() {
            let size = (try? FileManager.default.attributesOfItem(atPath: f.url.path)[.size] as? NSNumber)?.uint64Value ?? 0
            // 0.8.17：上传 id 用 [1, 0x3FFFFFFF]，下载用 [0x40000000, 0x7FFFFFFF]，方向空间永不重叠
            let id = UInt32.random(in: 1...0x3FFFFFFF)
            let rec = TransferRecord(id: id, name: f.name, size: size,
                                     dir: .send, state: .waiting, message: "等待被控端确认…",
                                     remotePath: "下载\\GVRC 接收")
            addRecord(rec)
            withState { self.targetNames[id] = f.name }
            let delay = Double(idx) * 0.15
            // 0.8.17：上传跑独立并发队列（最多 3 个在途），下载 ioQueue 永不被等待/暂停轮询阻塞
            uploadQueue.async { [weak self] in
                guard let self = self else {
                    if f.temp { try? FileManager.default.removeItem(at: f.url) }
                    return
                }
                self.uploadGate.wait()
                defer { self.uploadGate.signal() }
                if delay > 0 { Thread.sleep(forTimeInterval: delay) }
                self.sendOne(id: id, name: f.name, size: size, url: f.url, temp: f.temp, engine: eng)
            }
        }
    }

    private func sendOne(id: UInt32, name: String, size: UInt64, url: URL, temp: Bool, engine: SessionEngine) {
        defer { if temp { try? FileManager.default.removeItem(at: url) } }
        guard let fh = try? FileHandle(forReadingFrom: url) else {
            update(id) { $0.state = .failed; $0.message = "无法读取所选文件" }
            return
        }
        defer { try? fh.close() }
        engine.sendFileOffer(id: id, size: size, name: name)
        update(id) { $0.state = .waiting; $0.message = "等待被控端确认…" }

        // 等 FileAccept(id, resumeFrom)；最多等 25 秒
        cond.lock()
        var resume: UInt64? = nil
        let deadline = Date().addingTimeInterval(25)
        while accepts[id] == nil && !isCancelled(id) && Date() < deadline {
            if !cond.wait(until: deadline) { break }
        }
        resume = accepts.removeValue(forKey: id)
        cond.unlock()

        if isCancelled(id) {
            update(id) { $0.state = .cancelled; $0.message = "已取消" }
            return
        }
        guard let from = resume else {
            update(id) { $0.state = .failed; $0.message = "被控端未确认接收（超时）" }
            return
        }
        if from >= size {
            engine.sendFileFinish(id: id)
            update(id) { $0.state = .running; $0.got = size; $0.message = "断点已存在，等待落盘确认…" }
            return
        }
        if from > 0 { try? fh.seek(toOffset: from) }

        update(id) { $0.state = .running; $0.got = from; $0.message = "正在发送…" }
        let chunk = UInt64(Msg.fileChunkMax)
        var off = from
        var seq: UInt32 = 0
        var lastPct = -1
        while off < size {
            if isCancelled(id) {
                engine.sendFileCancel(id: id)
                update(id) { $0.state = .cancelled; $0.message = "已取消" }
                return
            }
            while isPaused(id) && !isCancelled(id) {
                Thread.sleep(forTimeInterval: 0.08)
            }
            if isCancelled(id) {
                engine.sendFileCancel(id: id)
                update(id) { $0.state = .cancelled; $0.message = "已取消" }
                return
            }
            let want = Int(min(chunk, size - off))
            guard let part = try? fh.read(upToCount: want), !part.isEmpty else {
                engine.sendFileCancel(id: id)
                update(id) { $0.state = .failed; $0.message = "读取本机文件失败" }
                return
            }
            engine.sendFileChunk(id: id, seq: seq, data: [UInt8](part))
            off += UInt64(part.count)
            seq += 1
            let pct = Int(Double(off) * 100.0 / Double(max(size, 1)))
            if pct != lastPct && (pct % 5 == 0 || pct == 100) {
                lastPct = pct
                update(id) { $0.got = off; $0.message = "正在发送… \(pct)%" }
            }
            Thread.sleep(forTimeInterval: 0.001)
        }
        engine.sendFileFinish(id: id)
        update(id) { $0.got = size; $0.message = "已发送，等待被控端落盘…" }
    }

    /// 0.8.16：按 id 精确匹配 Host 的 FileDone，避免多文件并发结果串台。
    func onFileResult(id: UInt32, ok: Bool, message: String) {
        DispatchQueue.main.async { self.dirMessage = message }
        update(id) { $0.state = ok ? .done : .failed; $0.message = message }
    }

    // MARK: - 远程目录浏览 / 目录管理

    func requestDir(_ path: String = "") {
        guard let eng = engine else { return }
        busyDir = true
        dirMessage = ""
        eng.requestDirList(reqId: nextReqId, path: path)
        nextReqId = nextReqId &+ 1
    }

    func goUp() {
        guard !dirPath.isEmpty else { return }
        let parts = dirPath.split(separator: "\\").map(String.init)
        let parent = parts.count > 1 ? parts.dropLast().joined(separator: "\\") : ""
        requestDir(parent)
    }

    func mkdir(_ name: String) {
        guard !name.isEmpty, let eng = engine else { return }
        eng.sendDirOp(reqId: nextReqId, op: Msg.dirOpMkdir, path: dirPath, newName: name)
        nextReqId = nextReqId &+ 1
    }

    func rename(_ entry: RemoteEntry, to newName: String) {
        guard !newName.isEmpty, let eng = engine else { return }
        eng.sendDirOp(reqId: nextReqId, op: Msg.dirOpRename, path: entry.path, newName: newName)
        nextReqId = nextReqId &+ 1
    }

    func delete(_ entry: RemoteEntry) {
        guard let eng = engine else { return }
        eng.sendDirOp(reqId: nextReqId, op: Msg.dirOpDelete, path: entry.path)
        nextReqId = nextReqId &+ 1
    }

    private func handleDirList(ok: Bool, msg: String, path: String, list: [Msg.RemoteDirEntry]) {
        DispatchQueue.main.async {
            self.busyDir = false
            self.dirPath = path
            self.dirMessage = ok ? (list.isEmpty ? "此目录为空" : "") : (msg.isEmpty ? "目录读取失败" : msg)
            var out: [RemoteEntry] = []
            if !path.isEmpty {
                let parts = path.split(separator: "\\").map(String.init)
                let parent = parts.count > 1 ? parts.dropLast().joined(separator: "\\") : ""
                out.append(RemoteEntry(name: "..", path: parent, isDir: true, size: 0, mtime: 0))
            }
            for e in list {
                let full = path.isEmpty ? e.name : (path.hasSuffix("\\") ? path + e.name : path + "\\" + e.name)
                out.append(RemoteEntry(name: e.name, path: full, isDir: e.isDir, size: e.size, mtime: e.mtime))
            }
            out.sort { a, b in
                if a.name == ".." { return b.name != ".." }
                if b.name == ".." { return false }
                if a.isDir != b.isDir { return a.isDir }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
            self.entries = out
        }
    }

    // MARK: - 下载（被控端 -> 本机）

    func download(_ entry: RemoteEntry) {
        guard !entry.isDir, let eng = engine else { return }
        // 0.8.17：下载 id 用 [0x40000000, 0x7FFFFFFF]，与上传方向互斥
        let id = 0x40000000 | UInt32.random(in: 1...0x3FFFFFFF)
        let safeName = entry.name.isEmpty ? "file.bin" : entry.name
        let dir = FileTransferManager.receiveDirectory
        let part = dir.appendingPathComponent(safeName + ".gvrcpart")
        let final = dir.appendingPathComponent(safeName)
        var offset: UInt64 = 0
        if FileManager.default.fileExists(atPath: part.path),
           let attr = try? FileManager.default.attributesOfItem(atPath: part.path),
           let n = attr[.size] as? NSNumber {
            offset = n.uint64Value
        }
        withState {
            self.downloadIds.insert(id)
            self.targetNames[id] = safeName
            self.targetPaths[id] = entry.path
            self.partUrls[id] = part
        }
        addRecord(TransferRecord(id: id, name: safeName, size: 0, got: offset,
                                 dir: .receive, state: .waiting, message: "请求被控端文件…",
                                 remotePath: entry.path, localPath: final.path))
        eng.requestDownload(id: id, fromOffset: offset, path: entry.path)
    }

    private func handleAccept(id: UInt32, value: UInt64) {
        // 0.8.17：id 高位标志 + downloadIds 双重判定方向，杜绝上传/下载确认串台
        if (id & 0x40000000) != 0 || withState({ self.downloadIds.contains(id) }) {
            // 下载方向：FileAccept 的 value 是「文件总大小」；打开句柄入 ioQueue，和后续 chunk 严格保序
            withState { self.targetSizes[id] = value }
            let part = withState { () -> URL in
                let p = self.partUrls[id] ?? FileTransferManager.receiveDirectory
                    .appendingPathComponent((self.targetNames[id] ?? "file.bin") + ".gvrcpart")
                self.partUrls[id] = p
                return p
            }
            ioQueue.async {
                if !FileManager.default.fileExists(atPath: part.path) {
                    FileManager.default.createFile(atPath: part.path, contents: nil)
                }
                if let fh = try? FileHandle(forWritingTo: part) {
                    fh.seekToEndOfFile()
                    self.withState { self.handles[id] = fh }
                    self.update(id) { $0.size = value; $0.state = .running; $0.message = "正在接收…" }
                } else {
                    self.engine?.sendFileCancel(id: id)
                    self.update(id) { $0.state = .failed; $0.message = "本机创建文件失败" }
                }
            }
        } else {
            // 上传方向：广播唤醒等待中的 sendOne，避免单播唤醒错 id 后其余等待者白等超时
            cond.lock()
            accepts[id] = value
            cond.broadcast()
            cond.unlock()
        }
    }

    private func handleChunk(id: UInt32, seq: UInt32, data: [UInt8]) {
        // 单队列异步写，不阻塞控制循环；与 handleAccept/handleFinish/cancel 严格 FIFO
        ioQueue.async {
            guard let fh = self.withState({ self.handles[id] }) else { return }
            do {
                try fh.write(contentsOf: Data(data))
            } catch {
                // 0.8.17：写盘失败显式取消并回报，不再静默丢分片后误判「大小不一致」
                _ = self.withState { self.handles.removeValue(forKey: id) }
                try? fh.close()
                self.engine?.sendFileCancel(id: id)
                self.update(id) { $0.state = .failed; $0.message = "写盘失败：\(error.localizedDescription)" }
                return
            }
            let got = (try? fh.offset()) ?? 0
            let total = self.withState({ self.targetSizes[id] ?? 0 })
            let now = SessionEngine.nowMs()
            let prev = self.withState { self.lastUiAt[id] ?? 0 }
            if now &- prev >= 120 {
                self.withState { self.lastUiAt[id] = now }
                self.update(id) {
                    $0.got = UInt64(got)
                    if total > 0 { $0.message = "正在接收… \(min(100, Int(Double(got) * 100 / Double(total))))%" }
                }
            }
        }
    }

    /// 0.8.17：下载收尾后清理按 id 累积的字典条目，避免长会话内存持续增长。
    private func cleanupDownload(_ id: UInt32) {
        withState {
            self.partUrls.removeValue(forKey: id)
            self.targetNames.removeValue(forKey: id)
            self.targetPaths.removeValue(forKey: id)
            self.targetSizes.removeValue(forKey: id)
            self.lastUiAt.removeValue(forKey: id)
            self.downloadIds.remove(id)
        }
        lock.lock(); cancelled.remove(id); paused.remove(id); lock.unlock()
    }

    private func handleFinish(id: UInt32) {
        ioQueue.async {
            defer { self.cleanupDownload(id) }
            let fh = self.withState { self.handles.removeValue(forKey: id) }
            try? fh?.close()
            guard let part = self.withState({ self.partUrls[id] }),
                  let name = self.withState({ self.targetNames[id] }) else { return }
            let final = part.deletingLastPathComponent().appendingPathComponent(name)
            let got = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.uint64Value ?? 0
            let total = self.withState({ self.targetSizes[id] ?? got })
            if got != total {
                try? FileManager.default.removeItem(at: part)
                self.engine?.sendFileDone(id: id, ok: false, message: "大小不一致（收到 \(got)，应为 \(total)）")
                self.update(id) { $0.state = .failed; $0.message = "大小不一致（\(got)/\(total)）" }
                return
            }
            if FileManager.default.fileExists(atPath: final.path) {
                try? FileManager.default.removeItem(at: final)
            }
            do {
                try FileManager.default.moveItem(at: part, to: final)
                self.engine?.sendFileDone(id: id, ok: true, message: final.path)
                self.update(id) { $0.state = .done; $0.got = got; $0.localPath = final.path; $0.message = "已保存到「GVRC 接收」" }
            } catch {
                self.engine?.sendFileDone(id: id, ok: false, message: "落盘失败：\(error.localizedDescription)")
                self.update(id) { $0.state = .failed; $0.message = "落盘失败：\(error.localizedDescription)" }
            }
        }
    }

    // MARK: - 传输控制

    func pause(_ id: UInt32) {
        guard let r = snapshotRecords().first(where: { $0.id == id }) else { return }
        lock.lock()
        if r.dir == .send { paused.insert(id) }
        lock.unlock()
        if r.dir == .receive { engine?.sendFilePause(id: id, paused: true) }
        update(id) { $0.state = .paused; $0.message = "已暂停" }
    }

    func resume(_ id: UInt32) {
        guard let r = snapshotRecords().first(where: { $0.id == id }) else { return }
        lock.lock(); paused.remove(id); lock.unlock()
        if r.dir == .receive { engine?.sendFilePause(id: id, paused: false) }
        update(id) { $0.state = .running; $0.message = "继续传输…" }
    }

    func cancel(_ id: UInt32) {
        guard snapshotRecords().contains(where: { $0.id == id }) else { return }
        lock.lock(); cancelled.insert(id); paused.remove(id); lock.unlock()
        engine?.sendFileCancel(id: id)
        cond.lock(); cond.broadcast(); cond.unlock()
        ioQueue.async {
            if let fh = self.withState({ self.handles.removeValue(forKey: id) }) { try? fh.close() }
            if let part = self.withState({ self.partUrls[id] }) { try? FileManager.default.removeItem(at: part) }
        }
        update(id) { $0.state = .cancelled; $0.message = "已取消" }
    }

    /// 0.8.18：会话重连/断开时清理旧会话的在途传输。
    /// Host 断开会关闭并清空 session.Files（保留非空 .gvrcpart 断点），旧 id 永不会再收到确认；
    /// 不清理会让上传等待满 25s 超时、下载卡在「正在接收…」且残留 FileHandle。
    func resetForReconnect() {
        let stale = snapshotRecords().filter {
            $0.state == .waiting || $0.state == .running || $0.state == .paused
        }
        let staleIds = Set(stale.map { $0.id })
        lock.lock()
        cancelled.formUnion(staleIds)
        paused.subtract(staleIds)
        lock.unlock()
        cond.lock()
        for id in staleIds { accepts.removeValue(forKey: id) }
        cond.broadcast()
        cond.unlock()
        // 保留下载 .gvrcpart 残片，便于重发同一文件时从断点续传；只关句柄与字典
        ioQueue.async {
            self.withState {
                self.handles.values.forEach { try? $0.close() }
                self.handles.removeAll()
                self.partUrls.removeAll()
                self.targetNames.removeAll()
                self.targetPaths.removeAll()
                self.targetSizes.removeAll()
                self.lastUiAt.removeAll()
                self.downloadIds.removeAll()
            }
        }
        for id in staleIds {
            update(id) { $0.state = .failed; $0.message = "会话已重连，此传输已终止，请重新发送/下载（断点已保留）" }
        }
    }

    /// 会话结束时的清理：关掉所有未完成的文件句柄，唤醒上传等待并标记取消。
    func close() {
        ioQueue.async {
            self.withState {
                self.handles.values.forEach { try? $0.close() }
                self.handles.removeAll()
                self.lastUiAt.removeAll()
            }
        }
        let active = snapshotRecords().filter { $0.state == .running || $0.state == .waiting }.map { $0.id }
        lock.lock(); cancelled.formUnion(active); lock.unlock()
        cond.lock(); cond.broadcast(); cond.unlock()
    }
}
