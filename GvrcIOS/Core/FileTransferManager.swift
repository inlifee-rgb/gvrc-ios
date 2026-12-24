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
    private var activeUpload = false
    private var handles: [UInt32: FileHandle] = [:]
    private var partUrls: [UInt32: URL] = [:]
    private var targetNames: [UInt32: String] = [:]
    private var targetPaths: [UInt32: String] = [:]
    private var targetSizes: [UInt32: UInt64] = [:]
    private var downloadIds = Set<UInt32>()
    private var nextReqId: UInt32 = 1
    private var lastUiAt: UInt64 = 0
    private let ioQueue = DispatchQueue(label: "gvrc.fileio", qos: .utility)

    /// 本机下载落盘目录（Documents/GVRC 接收），可通过系统「文件」App 查看并分享。
    static var receiveDirectory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("GVRC 接收", isDirectory: true)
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
        engine.onFileResult = { [weak self] ok, msg in
            // 上传方向：Host 落盘结果（下载方向由 handleFinish 自行落盘，Host 不回传此消息）
            self?.sendFileResult(ok: ok, message: msg)
        }
    }

    deinit {
        handles.values.forEach { try? $0.close() }
    }

    // MARK: - 状态更新（一律主线程）

    private func update(_ id: UInt32, _ block: @escaping (inout TransferRecord) -> Void) {
        DispatchQueue.main.async {
            guard let idx = self.records.firstIndex(where: { $0.id == id }) else { return }
            block(&self.records[idx])
        }
    }

    private func addRecord(_ r: TransferRecord) {
        DispatchQueue.main.async {
            self.records.insert(r, at: 0)
            if self.records.count > 120 { self.records.removeLast(self.records.count - 120) }
        }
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

    /// 选择的文件（相册 / 文档）统一走这里；在后台线程逐等 FileAccept 并分片发送。
    func upload(files: [(name: String, data: Data)]) {
        guard let eng = engine else { return }
        for (idx, f) in files.enumerated() {
            let id = UInt32.random(in: 1...0x7FFFFFFF)
            let rec = TransferRecord(id: id, name: f.name, size: UInt64(f.data.count),
                                     dir: .send, state: .waiting, message: "等待被控端确认…",
                                     remotePath: "下载\\GVRC 接收")
            addRecord(rec)
            targetNames[id] = f.name
            let data = f.data
            let delay = Double(idx) * 0.15
            ioQueue.async { [weak self] in
                guard let self = self else { return }
                if delay > 0 { Thread.sleep(forTimeInterval: delay) }
                self.sendOne(id: id, name: f.name, data: data, engine: eng)
            }
        }
    }

    private func sendOne(id: UInt32, name: String, data: Data, engine: SessionEngine) {
        let size = UInt64(data.count)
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

        update(id) { $0.state = .running; $0.got = from; $0.message = "正在发送…" }
        let chunk = Msg.fileChunkMax
        var off = Int(from)
        var seq: UInt32 = 0
        var lastPct = -1
        while off < data.count {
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
            let end = min(off + chunk, data.count)
            let part = [UInt8](data[off..<end])
            engine.sendFileChunk(id: id, seq: seq, data: part)
            off = end
            seq += 1
            let pct = Int(Double(off) * 100.0 / Double(max(data.count, 1)))
            if pct != lastPct && (pct % 5 == 0 || pct == 100) {
                lastPct = pct
                update(id) { $0.got = UInt64(off); $0.message = "正在发送… \(pct)%" }
            }
            Thread.sleep(forTimeInterval: 0.001)
        }
        engine.sendFileFinish(id: id)
        update(id) { $0.got = size; $0.message = "已发送，等待被控端落盘…" }
    }

    /// 会话内原「发送文件」入口兼容。
    func sendFileResult(ok: Bool, message: String) {
        DispatchQueue.main.async { self.dirMessage = message }
        if let match = records.first(where: { $0.dir == .send && $0.state == .running }) {
            update(match.id) { $0.state = ok ? .done : .failed; $0.message = message }
        }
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
                if a.name == ".." { return true }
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
        let id = UInt32.random(in: 1...0x7FFFFFFF)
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
        downloadIds.insert(id)
        targetNames[id] = safeName
        targetPaths[id] = entry.path
        partUrls[id] = part
        addRecord(TransferRecord(id: id, name: safeName, size: 0, got: offset,
                                 dir: .receive, state: .waiting, message: "请求被控端文件…",
                                 remotePath: entry.path, localPath: final.path))
        eng.requestDownload(id: id, fromOffset: offset, path: entry.path)
    }

    private func handleAccept(id: UInt32, value: UInt64) {
        if downloadIds.contains(id) {
            // 下载方向：FileAccept 的 value 是「文件总大小」
            targetSizes[id] = value
            let part = partUrls[id] ?? FileTransferManager.receiveDirectory
                .appendingPathComponent((targetNames[id] ?? "file.bin") + ".gvrcpart")
            partUrls[id] = part
            if !FileManager.default.fileExists(atPath: part.path) {
                FileManager.default.createFile(atPath: part.path, contents: nil)
            }
            if let fh = try? FileHandle(forWritingTo: part) {
                fh.seekToEndOfFile()
                handles[id] = fh
            }
            update(id) { $0.size = value; $0.state = .running; $0.message = "正在接收…" }
        } else {
            // 上传方向：通知 sendOne 的等待条件
            cond.lock()
            accepts[id] = value
            cond.signal()
            cond.unlock()
        }
    }

    private func handleChunk(id: UInt32, seq: UInt32, data: [UInt8]) {
        guard let fh = handles[id] else { return }
        ioQueue.sync {
            fh.write(Data(data))
        }
        let got = (try? fh.offset()) ?? 0
        let total = targetSizes[id] ?? 0
        let now = SessionEngine.nowMs()
        if now &- lastUiAt >= 120 {
            lastUiAt = now
            update(id) {
                $0.got = UInt64(got)
                if total > 0 { $0.message = "正在接收… \(min(100, Int(Double(got) * 100 / Double(total))))%" }
            }
        }
    }

    private func handleFinish(id: UInt32) {
        let fh = handles.removeValue(forKey: id)
        try? fh?.close()
        guard let part = partUrls[id], let name = targetNames[id] else { return }
        let final = part.deletingLastPathComponent().appendingPathComponent(name)
        let got = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.uint64Value ?? 0
        let total = targetSizes[id] ?? got
        if got != total {
            try? FileManager.default.removeItem(at: part)
            engine?.sendFileDone(id: id, ok: false, message: "大小不一致（收到 \(got)，应为 \(total)）")
            update(id) { $0.state = .failed; $0.message = "大小不一致（\(got)/\(total)）" }
            return
        }
        if FileManager.default.fileExists(atPath: final.path) {
            try? FileManager.default.removeItem(at: final)
        }
        do {
            try FileManager.default.moveItem(at: part, to: final)
            engine?.sendFileDone(id: id, ok: true, message: final.path)
            update(id) { $0.state = .done; $0.got = got; $0.localPath = final.path; $0.message = "已保存到「GVRC 接收」" }
        } catch {
            engine?.sendFileDone(id: id, ok: false, message: "落盘失败：\(error.localizedDescription)")
            update(id) { $0.state = .failed; $0.message = "落盘失败：\(error.localizedDescription)" }
        }
    }

    // MARK: - 传输控制

    func pause(_ id: UInt32) {
        guard let r = records.first(where: { $0.id == id }) else { return }
        lock.lock()
        if r.dir == .send { paused.insert(id) }
        lock.unlock()
        if r.dir == .receive { engine?.sendFilePause(id: id, paused: true) }
        update(id) { $0.state = .paused; $0.message = "已暂停" }
    }

    func resume(_ id: UInt32) {
        guard let r = records.first(where: { $0.id == id }) else { return }
        lock.lock(); paused.remove(id); lock.unlock()
        if r.dir == .receive { engine?.sendFilePause(id: id, paused: false) }
        update(id) { $0.state = .running; $0.message = "继续传输…" }
    }

    func cancel(_ id: UInt32) {
        guard let r = records.first(where: { $0.id == id }) else { return }
        lock.lock(); cancelled.insert(id); paused.remove(id); lock.unlock()
        engine?.sendFileCancel(id: id)
        if let fh = handles.removeValue(forKey: id) { try? fh.close() }
        if let part = partUrls[id] { try? FileManager.default.removeItem(at: part) }
        cond.lock(); cond.signal(); cond.unlock()
        update(id) { $0.state = .cancelled; $0.message = "已取消" }
    }

    /// 会话结束时的清理：关掉所有未完成的文件句柄。
    func close() {
        handles.values.forEach { try? $0.close() }
        handles.removeAll()
        lock.lock()
        cancelled.formUnion(records.filter { $0.state == .running || $0.state == .waiting }.map { $0.id })
        lock.unlock()
        cond.lock(); cond.broadcast(); cond.unlock()
    }
}
