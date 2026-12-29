import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

enum TransferPickerKind: Identifiable {
    case photos, files
    var id: Int { self == .photos ? 1 : 2 }
}

/// 0.8.14：真文件传输页（对齐 UU 远程图三与 REA rpc_file_transfer.proto）
/// 三入口：发送照片&视频 / 发送文件 / 从电脑下载文件到手机；
/// 传输中 / 已接收 / 已发送 + 进度 + 暂停/取消 + 被控端目录浏览与目录管理。
struct FileTransferPage: View {
    @ObservedObject var manager: FileTransferManager
    let onClose: () -> Void

    @State private var tab = 0            // 0=传输中 1=已接收 2=已发送 3=浏览被控端目录
    @State private var editSelection: DirectorySelection?
    @State private var deleteSelection: DirectorySelection?
    @State private var shareUrl: URL? = nil

    private func selection(_ entry: RemoteEntry? = nil) -> DirectorySelection {
        DirectorySelection(peer: manager.peer, path: manager.dirPath, entry: entry)
    }

    private var active: [TransferRecord] {
        manager.records.filter { $0.state == .waiting || $0.state == .running || $0.state == .paused }
    }
    private var received: [TransferRecord] {
        manager.records.filter { $0.dir == .receive && ($0.state == .done || $0.state == .failed || $0.state == .cancelled) }
    }
    private var sent: [TransferRecord] {
        manager.records.filter { $0.dir == .send && ($0.state == .done || $0.state == .failed || $0.state == .cancelled) }
    }

    var body: some View {
        GeometryReader { space in
            page(compact: space.size.height < 375)
        }
        .alert("从电脑永久删除？", isPresented: Binding(
            get: { deleteSelection != nil }, set: { if !$0 { deleteSelection = nil } }
        ), presenting: deleteSelection) { selected in
            Button("取消", role: .cancel) {}
            Button("永久删除", role: .destructive) {
                guard let item = selected.entry,
                      selected.isCurrent(peer: manager.peer, path: manager.dirPath, entries: manager.entries, busy: manager.busyDir)
                else { manager.dirMessage = "目录状态已变，请重新选择"; return }
                manager.delete(item)
            }
        } message: { selected in
            if let item = selected.entry {
                Text(item.isDir ? "将删除「\(item.name)」及其中所有内容，无法撤销。" : "将删除「\(item.name)」，无法撤销。")
            }
        }
        .sheet(item: $editSelection) { selected in
            DirectoryNameSheet(manager: manager, selection: selected)
        }
        .sheet(isPresented: Binding(get: { shareUrl != nil }, set: { if !$0 { shareUrl = nil } })) {
            if let u = shareUrl { ShareSheet(url: u) }
        }
    }

    private var closeButton: some View {
        Button(action: onClose) {
            ZStack {
                Circle().fill(Glass.field).frame(width: 30, height: 30)
                Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundColor(Glass.ink)
            }
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle()).accessibilityLabel("关闭文件传输")
    }

    private func page(compact: Bool) -> some View {
        VStack(spacing: 0) {
            if !compact {
                HStack(spacing: 10) {
                    Image(systemName: "folder.badge.arrow.up.and.down")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(Glass.accent)
                    Text("文件传输").font(.system(size: 18, weight: .bold)).foregroundColor(Glass.ink)
                    Spacer(minLength: 0)
                    closeButton
                }
                .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 4)
            }

            HStack(spacing: compact ? 4 : 8) {
                EntryButton(compact: compact, title: "发送照片&视频", icon: "photo.on.rectangle.angled", tint: Glass.accent) {
                    // 0.8.21：直接从顶层控制器 present 系统选择器，不再塞进 SwiftUI .sheet（避免 host proxy 释放闪退）
                    let peer = manager.peer
                    SystemPickerHost.present(kind: .photos, onPick: { items in
                        manager.upload(sources: items, selectedPeer: peer)
                        tab = 0
                    }, onCancel: {})
                }
                EntryButton(compact: compact, title: "发送文件", icon: "doc.fill", tint: Glass.green) {
                    let peer = manager.peer
                    SystemPickerHost.present(kind: .files, onPick: { items in
                        manager.upload(sources: items, selectedPeer: peer)
                        tab = 0
                    }, onCancel: {})
                }
                EntryButton(compact: compact, title: "从电脑下载", icon: "arrow.down.to.line", tint: Color(hex: 0x3B82F6)) {
                    tab = 3
                    if !manager.busyDir { manager.requestDir("") }
                }
                if compact { closeButton }
            }
            .padding(.leading, 12).padding(.trailing, compact ? 4 : 12)
            .padding(.bottom, compact ? 0 : 10)

            // 页签（UI v2：分段控件）
            HStack(spacing: 2) {
                TabChip(title: "传输中\(active.isEmpty ? "" : " \(active.count)")", active: tab == 0) { tab = 0 }
                TabChip(title: "已接收", active: tab == 1) { tab = 1 }
                TabChip(title: "已发送", active: tab == 2) { tab = 2 }
                TabChip(title: "电脑目录", active: tab == 3) { tab = 3; if manager.entries.isEmpty && !manager.busyDir { manager.requestDir(manager.dirPath) } }
            }
            .padding(3)
            .background(Glass.field)
            .cornerRadius(11)
            .padding(.horizontal, 14)
            .padding(.bottom, compact ? 0 : 8)

            // 内容区
            ZStack {
                if tab == 3 {
                    dirBrowser(compact: compact)
                } else {
                    let list = tab == 0 ? active : (tab == 1 ? received : sent)
                    if list.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: tab == 1 ? "tray.and.arrow.down" : (tab == 2 ? "paperplane" : "arrow.triangle.2.circlepath"))
                                .font(.system(size: 30))
                                .foregroundColor(Glass.muted.opacity(0.6))
                            Text(tab == 0 ? "暂无进行中的传输" : (tab == 1 ? "还没有从电脑接收的文件" : "还没有发送到电脑的文件"))
                                .font(.system(size: 13))
                                .foregroundColor(Glass.muted)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 8) {
                                ForEach(list) { r in
                                    transferRow(r)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.bottom, 10)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !compact || !manager.dirMessage.isEmpty {
                VStack(spacing: 3) {
                    if !compact {
                        Text("电脑接收目录：下载\\GVRC 接收 · 本机接收目录：GVRC 接收")
                            .font(.system(size: 11)).foregroundColor(Glass.muted)
                    }
                    if !manager.dirMessage.isEmpty {
                        Text(manager.dirMessage)
                            .font(.system(size: 11)).foregroundColor(Glass.accent)
                            .lineLimit(compact ? 1 : 2)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, compact ? 1 : 8)
            }
        }
    }

    // MARK: - 传输记录行

    private func transferRow(_ r: TransferRecord) -> some View {
        let pct = r.size > 0 ? min(100.0, Double(r.got) * 100.0 / Double(r.size)) : 0
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: r.dir == .send ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                    .foregroundColor(r.dir == .send ? Glass.green : Glass.accent)
                    .font(.system(size: 18))
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.name)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Glass.ink)
                        .lineLimit(1)
                    Text("\(r.message) · \(formatBytes(r.got))/\(r.size > 0 ? formatBytes(r.size) : "?")")
                        .font(.system(size: 11))
                        .foregroundColor(Glass.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if r.state == .running || r.state == .waiting || r.state == .paused {
                    Button {
                        if r.state == .paused { manager.resume(r.id) } else { manager.pause(r.id) }
                    } label: {
                        Image(systemName: r.state == .paused ? "play.fill" : "pause.fill")
                            .font(.system(size: 12)).foregroundColor(Glass.ink)
                            .frame(width: 28, height: 28).background(Glass.field).cornerRadius(8)
                    }
                    .buttonStyle(PlainButtonStyle())
                    Button {
                        manager.cancel(r.id)
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 11)).foregroundColor(Glass.red)
                            .frame(width: 28, height: 28).background(Glass.field).cornerRadius(8)
                    }
                    .buttonStyle(PlainButtonStyle())
                } else if r.dir == .receive && r.state == .done && !r.localPath.isEmpty {
                    Button {
                        shareUrl = URL(fileURLWithPath: r.localPath)
                    } label: {
                        Image(systemName: "square.and.arrow.up").font(.system(size: 12)).foregroundColor(Glass.accent)
                            .frame(width: 28, height: 28).background(Glass.field).cornerRadius(8)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
            if r.state == .running || r.state == .paused {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Glass.field).frame(height: 4)
                        Capsule().fill(r.state == .paused ? Glass.muted : Glass.accent)
                            .frame(width: max(4, g.size.width * CGFloat(pct / 100.0)), height: 4)
                    }
                }
                .frame(height: 4)
            }
        }
        .padding(10)
        .background(Glass.card)
        .cornerRadius(12)
    }

    // MARK: - 被控端目录浏览器

    private func dirBrowser(compact: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { manager.goUp() } label: {
                    Image(systemName: "arrow.up.left").font(.system(size: 13)).foregroundColor(Glass.ink)
                        .frame(width: 38, height: 36).background(Glass.field).cornerRadius(8)
                }
                .buttonStyle(PlainButtonStyle()).accessibilityLabel("上级目录")
                .disabled(manager.dirPath.isEmpty || manager.busyDir)
                Text(manager.dirPath.isEmpty ? "此电脑" : manager.dirPath)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Glass.muted)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    editSelection = selection()
                } label: {
                    Image(systemName: "folder.badge.plus").font(.system(size: 14)).foregroundColor(Glass.accent)
                        .frame(width: 38, height: 36).background(Glass.field).cornerRadius(8)
                }
                .buttonStyle(PlainButtonStyle()).accessibilityLabel("新建文件夹")
                .disabled(manager.dirPath.isEmpty || manager.busyDir)
                .opacity(manager.dirPath.isEmpty || manager.busyDir ? 0.45 : 1)
                Button { manager.requestDir(manager.dirPath) } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 12)).foregroundColor(Glass.ink)
                        .frame(width: 38, height: 36).background(Glass.field).cornerRadius(8)
                }
                .buttonStyle(PlainButtonStyle()).accessibilityLabel("刷新目录").disabled(manager.busyDir)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, compact ? 1 : 4)

            if manager.busyDir {
                ProgressView().padding(.vertical, 20)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(manager.entries) { e in
                            HStack(spacing: 9) {
                                Image(systemName: e.name == ".." ? "arrow.up.left" : (e.isDir ? "folder.fill" : "doc.fill"))
                                    .font(.system(size: 17))
                                    .foregroundColor(e.isDir ? Glass.accent : Glass.muted)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(e.name)
                                        .font(.system(size: 14))
                                        .foregroundColor(Glass.ink)
                                        .lineLimit(1)
                                    if !e.isDir && e.name != ".." {
                                        Text(formatBytes(UInt64(max(0, e.size))))
                                            .font(.system(size: 11))
                                            .foregroundColor(Glass.muted)
                                    }
                                }
                                Spacer(minLength: 4)
                                if e.isDir {
                                    Button {
                                        manager.requestDir(e.path)
                                    } label: {
                                        Image(systemName: "chevron.right").font(.system(size: 12)).foregroundColor(Glass.chevron)
                                            .frame(width: 38, height: 36).contentShape(Rectangle())
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                } else {
                                    Button {
                                        manager.download(e)
                                        tab = 0
                                    } label: {
                                        Text("下载").font(.system(size: 12, weight: .semibold))
                                            .foregroundColor(.white)
                                            .padding(.horizontal, 10).padding(.vertical, 5)
                                            .background(Glass.accent).cornerRadius(8)
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                }
                                if e.name != ".." {
                                    Menu {
                                        Button("重命名") { editSelection = selection(e) }
                                        Button("删除", role: .destructive) { deleteSelection = selection(e) }
                                    } label: {
                                        Image(systemName: "ellipsis.circle").font(.system(size: 15)).foregroundColor(Glass.muted)
                                            .frame(width: 38, height: 36).contentShape(Rectangle())
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, compact ? 2 : 8)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if e.isDir { manager.requestDir(e.path) }
                            }
                            if e.name != manager.entries.last?.name {
                                Rectangle().fill(Glass.border).frame(height: 0.5).padding(.leading, 46)
                            }
                        }
                    }
                    .padding(.bottom, 10)
                }
            }
        }
    }

    private func formatBytes(_ n: UInt64) -> String {
        if n < 1024 { return "\(n) B" }
        if n < 1024 * 1024 { return String(format: "%.1f KB", Double(n) / 1024) }
        if n < 1024 * 1024 * 1024 { return String(format: "%.1f MB", Double(n) / (1024 * 1024)) }
        return String(format: "%.2f GB", Double(n) / (1024 * 1024 * 1024))
    }
}

private struct DirectorySelection: Identifiable {
    let id = UUID()
    let peer: String
    let path: String
    let entry: RemoteEntry?

    func isCurrent(peer: String, path: String, entries: [RemoteEntry], busy: Bool) -> Bool {
        guard !busy, !path.isEmpty, peer == self.peer, path == self.path else { return false }
        guard let item = entry else { return true }
        return item.name != ".." && entries.contains { candidate in
            candidate.path == item.path && candidate.isDir == item.isDir &&
                candidate.size == item.size && candidate.mtime == item.mtime
        }
    }

    func problem(_ value: String, entries: [RemoteEntry]) -> String? {
        if value.isEmpty { return nil }
        if value.utf16.count > 255 { return "名称最多 255 个字符" }
        if value.hasSuffix(".") { return "名称不能以句点结尾" }
        if value.unicodeScalars.contains(where: { $0.value < 32 || "\\/:*?\"<>|".unicodeScalars.contains($0) }) {
            return "名称含有不可用字符"
        }
        if let entry = entry, value.caseInsensitiveCompare(entry.name) == .orderedSame { return nil }
        if entries.contains(where: { $0.name.caseInsensitiveCompare(value) == .orderedSame }) {
            return "此名称已存在"
        }
        return nil
    }

    func canSubmit(_ value: String, entries: [RemoteEntry]) -> Bool {
        guard !value.isEmpty, problem(value, entries: entries) == nil else { return false }
        guard let entry = entry else { return true }
        return value.caseInsensitiveCompare(entry.name) != .orderedSame
    }
}

private struct DirectoryNameSheet: View {
    @ObservedObject var manager: FileTransferManager
    let selection: DirectorySelection
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String
    @State private var sent = false

    init(manager: FileTransferManager, selection: DirectorySelection) {
        self.manager = manager
        self.selection = selection
        _draft = State(initialValue: selection.entry?.name ?? "")
    }

    private var name: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var current: Bool {
        selection.isCurrent(peer: manager.peer, path: manager.dirPath, entries: manager.entries, busy: manager.busyDir)
    }
    private var issue: String? {
        if !current { return "目录状态已变，请返回后重新选择" }
        return selection.problem(name, entries: manager.entries)
    }
    private var ready: Bool {
        !sent && current && selection.canSubmit(name, entries: manager.entries)
    }

    private func submit() {
        guard ready else { return }
        sent = true
        if let item = selection.entry { manager.rename(item, to: name) }
        else { manager.mkdir(name) }
        dismiss()
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(issue ?? "名称")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(issue == nil ? Glass.ink : Glass.red)
                    V2Field(
                        placeholder: selection.entry == nil ? "新文件夹名" : "新名称",
                        text: $draft,
                        sessionStyle: true,
                        invalid: issue != nil,
                        actionTitle: "确定",
                        dialogLabel: "名称",
                        plainKeyboard: true,
                        onAction: { submit() }
                    )
                    .frame(maxWidth: .infinity).frame(height: 48)
                    Text(selection.path)
                        .font(.system(size: 12)).foregroundColor(Glass.muted)
                        .lineLimit(2).truncationMode(.middle)
                }
                .padding(16).frame(maxWidth: 580)
                .frame(maxWidth: .infinity)
            }
            .background(Glass.bg.ignoresSafeArea())
            .navigationTitle(selection.entry == nil ? "新建文件夹" : "重命名")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("确定", action: submit).disabled(!ready) }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
        .tint(Glass.accent)
    }
}


// MARK: - 子组件

private struct EntryButton: View {
    let compact: Bool
    let title: String
    let icon: String
    let tint: Color
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Group {
                if compact {
                    HStack(spacing: 4) {
                        Image(systemName: icon).font(.system(size: 14)).foregroundColor(tint)
                        Text(title).font(.system(size: 12, weight: .medium)).foregroundColor(Glass.ink)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }.frame(height: 38)
                } else {
                    VStack(spacing: 7) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10).fill(tint.opacity(0.16))
                            Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundColor(tint)
                        }
                        .frame(width: 36, height: 36)
                        Text(title).font(.system(size: 11, weight: .medium)).foregroundColor(Glass.ink)
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }.padding(.vertical, 12)
                }
            }
            .frame(maxWidth: .infinity)
            .background(Glass.card)
            .cornerRadius(14)
        }
        .buttonStyle(PlainButtonStyle())
    }
}

private struct TabChip: View {
    let title: String
    let active: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                .foregroundColor(active ? Glass.ink : Glass.muted)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(active ? Color.white.opacity(0.18) : Color.clear)
                .cornerRadius(9)
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - 系统相册 / 文件选择器

/// 0.8.21：系统相册 / 文件选择器改为由当前顶层 UIViewController 直接 present。
/// 旧实现把 UIDocumentPickerViewController / PHPickerViewController 塞进 SwiftUI `.sheet` 的
/// UIViewControllerRepresentable 里：sheet 的 hosting controller 在转场/刷新中被 SwiftUI 回收时，
/// DocumentManager 服务会向已释放的 host proxy 发消息，抛 NSInternalInconsistencyException
/// （"DocumentManager service tried to send a message to a deallocated host proxy"）直接闪退。
/// 现在由本对象强持有 picker 直到 dismiss 完成，选择结果仍在后台导出到临时目录再回主线程上传。
final class SystemPickerHost: NSObject, PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
    private var onPick: (([UploadItem]) -> Void)?
    private var onCancel: (() -> Void)?
    private var activePicker: UIViewController?
    private static var current: SystemPickerHost?

    static func present(kind: TransferPickerKind,
                        onPick: @escaping ([UploadItem]) -> Void,
                        onCancel: @escaping () -> Void) {
        DispatchQueue.main.async {
            // 已有选择器在展示时忽略重复点击，避免旧 host 被覆盖后提前释放
            guard current == nil, let top = topViewController() else { onCancel(); return }
            let host = SystemPickerHost()
            host.onPick = onPick
            host.onCancel = onCancel
            current = host
            let vc: UIViewController
            if kind == .photos {
                var cfg = PHPickerConfiguration()
                cfg.selectionLimit = 20
                cfg.filter = nil
                let p = PHPickerViewController(configuration: cfg)
                p.delegate = host
                vc = p
            } else {
                // 0.8.16：asCopy=false + 安全作用域后台导出，避免整文件读进内存
                let d = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: false)
                d.allowsMultipleSelection = true
                d.delegate = host
                vc = d
            }
            host.activePicker = vc
            top.present(vc, animated: true)
        }
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap { $0.windows }
        let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first
        var top = window?.rootViewController
        while let p = top?.presentedViewController, !p.isBeingDismissed {
            top = p
        }
        return top
    }

    private static func exportToTemp(_ src: URL, name: String) -> UploadItem? {
        let dst = FileTransferManager.tempDirectory.appendingPathComponent(UUID().uuidString + "_" + name)
        do {
            try FileManager.default.copyItem(at: src, to: dst)
            return UploadItem(name: name, url: dst, temp: true)
        } catch {
            try? FileManager.default.removeItem(at: dst)
            return nil
        }
    }

    private func finish() {
        activePicker = nil
        onPick = nil
        onCancel = nil
        if SystemPickerHost.current === self { SystemPickerHost.current = nil }
    }

    // MARK: - PHPickerViewControllerDelegate

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true) { [weak self] in
            guard let self = self else { return }
            guard !results.isEmpty else {
                let cb = self.onCancel
                self.finish()
                cb?()
                return
            }
            let group = DispatchGroup()
            let lock = NSLock()
            var out: [UploadItem] = []
            for (i, r) in results.enumerated() {
                group.enter()
                let prov = r.itemProvider
                let type: String = prov.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
                    ? UTType.movie.identifier
                    : (prov.hasItemConformingToTypeIdentifier(UTType.image.identifier) ? UTType.image.identifier : "public.data")
                prov.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                    if let u = url {
                        let ext = type == UTType.movie.identifier ? "mov" : (type == UTType.image.identifier ? "jpg" : "bin")
                        let name = "照片或视频_\(i + 1).\(ext)"
                        if let item = SystemPickerHost.exportToTemp(u, name: name) {
                            lock.lock(); out.append(item); lock.unlock()
                        }
                    }
                    group.leave()
                }
            }
            group.notify(queue: .main) { [weak self] in
                guard let self = self else { return }
                let cb = self.onPick
                let items = out
                self.finish()
                cb?(items)
            }
        }
    }

    // MARK: - UIDocumentPickerDelegate

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        controller.dismiss(animated: true) { [weak self] in
            guard let self = self else { return }
            DispatchQueue.global(qos: .utility).async {
                var out: [UploadItem] = []
                for u in urls {
                    let scoped = u.startAccessingSecurityScopedResource()
                    if let item = SystemPickerHost.exportToTemp(u, name: u.lastPathComponent) {
                        out.append(item)
                    }
                    if scoped { u.stopAccessingSecurityScopedResource() }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    let picked = self.onPick
                    let cancelled = self.onCancel
                    let items = out
                    self.finish()
                    if items.isEmpty { cancelled?() } else { picked?(items) }
                }
            }
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        let cb = onCancel
        finish()
        controller.dismiss(animated: true)
        cb?()
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
