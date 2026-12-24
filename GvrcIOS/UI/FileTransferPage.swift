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
    @State private var picker: TransferPickerKind? = nil
    @State private var dirInput: String = ""
    @State private var showDirDialog = false
    @State private var dirAction: DirAction = .mkdir
    @State private var renameTarget: RemoteEntry? = nil
    @State private var shareUrl: URL? = nil

    enum DirAction { case mkdir, rename }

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
        VStack(spacing: 0) {
            // 标题栏
            HStack(spacing: 10) {
                Image(systemName: "folder.badge.arrow.up.and.down")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(Glass.accent)
                Text("文件传输")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(Glass.ink)
                Spacer(minLength: 0)
                Button(action: onClose) {
                    ZStack {
                        Circle().fill(Glass.field)
                        Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundColor(Glass.ink)
                    }
                    .frame(width: 30, height: 30)
                }
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 12)

            // 三大真入口（对齐 UU 图三）
            HStack(spacing: 8) {
                EntryButton(title: "发送照片&视频", icon: "photo.on.rectangle.angled", tint: Glass.accent) {
                    picker = .photos
                }
                EntryButton(title: "发送文件", icon: "doc.fill", tint: Glass.green) {
                    picker = .files
                }
                EntryButton(title: "从电脑下载", icon: "arrow.down.to.line", tint: Color(hex: 0x3B82F6)) {
                    tab = 3
                    manager.requestDir("")
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)

            // 页签
            HStack(spacing: 0) {
                TabChip(title: "传输中\(active.isEmpty ? "" : " \(active.count)")", active: tab == 0) { tab = 0 }
                TabChip(title: "已接收", active: tab == 1) { tab = 1 }
                TabChip(title: "已发送", active: tab == 2) { tab = 2 }
                TabChip(title: "电脑目录", active: tab == 3) { tab = 3; if manager.entries.isEmpty { manager.requestDir(manager.dirPath) } }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)

            // 内容区
            ZStack {
                if tab == 3 {
                    dirBrowser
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

            // 底部路径说明（对齐 UU / REA）
            VStack(spacing: 3) {
                Text("PC 端接收目录：下载\\GVRC 接收 · 手机端接收目录：GVRC 接收")
                    .font(.system(size: 11))
                    .foregroundColor(Glass.muted)
                if !manager.dirMessage.isEmpty {
                    Text(manager.dirMessage)
                        .font(.system(size: 11))
                        .foregroundColor(Glass.accent)
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .sheet(item: $picker) { kind in
            FilePickerSheet(kind: kind) { items in
                manager.upload(sources: items)
                tab = 0
                picker = nil
            } onCancel: { picker = nil }
        }
        .alert("目录操作", isPresented: $showDirDialog) {
            TextField(dirAction == .mkdir ? "新文件夹名" : "新名称", text: $dirInput)
            Button("取消", role: .cancel) { dirInput = "" }
            Button("确定") {
                let v = dirInput.trimmingCharacters(in: .whitespacesAndNewlines)
                if !v.isEmpty {
                    if dirAction == .mkdir { manager.mkdir(v) }
                    else if let t = renameTarget { manager.rename(t, to: v) }
                }
                dirInput = ""; renameTarget = nil
            }
        } message: {
            Text(dirAction == .mkdir ? "在被控端当前目录下新建文件夹" : "重命名被控端文件/文件夹")
        }
        .sheet(isPresented: Binding(get: { shareUrl != nil }, set: { if !$0 { shareUrl = nil } })) {
            if let u = shareUrl { ShareSheet(url: u) }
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

    private var dirBrowser: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { manager.goUp() } label: {
                    Image(systemName: "arrow.up.left").font(.system(size: 13)).foregroundColor(Glass.ink)
                        .frame(width: 30, height: 28).background(Glass.field).cornerRadius(8)
                }
                .buttonStyle(PlainButtonStyle())
                Text(manager.dirPath.isEmpty ? "此电脑" : manager.dirPath)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Glass.muted)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    dirAction = .mkdir; dirInput = ""; showDirDialog = true
                } label: {
                    Image(systemName: "folder.badge.plus").font(.system(size: 14)).foregroundColor(Glass.accent)
                        .frame(width: 30, height: 28).background(Glass.field).cornerRadius(8)
                }
                .buttonStyle(PlainButtonStyle())
                Button { manager.requestDir(manager.dirPath) } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 12)).foregroundColor(Glass.ink)
                        .frame(width: 30, height: 28).background(Glass.field).cornerRadius(8)
                }
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)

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
                                            .frame(width: 28, height: 28)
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
                                        Button("重命名") { dirAction = .rename; renameTarget = e; dirInput = e.name; showDirDialog = true }
                                        Button("删除", role: .destructive) { manager.delete(e) }
                                    } label: {
                                        Image(systemName: "ellipsis.circle").font(.system(size: 15)).foregroundColor(Glass.muted)
                                            .frame(width: 28, height: 28)
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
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

// MARK: - 子组件

private struct EntryButton: View {
    let title: String
    let icon: String
    let tint: Color
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(tint.opacity(0.16))
                    Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundColor(tint)
                }
                .frame(width: 36, height: 36)
                Text(title).font(.system(size: 11, weight: .medium)).foregroundColor(Glass.ink).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Glass.field)
            .cornerRadius(12)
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
                .font(.system(size: 13, weight: active ? .semibold : .regular))
                .foregroundColor(active ? .white : Glass.muted)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(active ? Glass.accent : Glass.field)
                .cornerRadius(9)
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - 系统相册 / 文件选择器

private struct FilePickerSheet: UIViewControllerRepresentable {
    let kind: TransferPickerKind
    let onPick: ([UploadItem]) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick, onCancel: onCancel) }

    func makeUIViewController(context: Context) -> UIViewController {
        if kind == .photos {
            var cfg = PHPickerConfiguration()
            cfg.selectionLimit = 20
            cfg.filter = nil
            let vc = PHPickerViewController(configuration: cfg)
            vc.delegate = context.coordinator
            return vc
        } else {
            // 0.8.16：asCopy=false + 安全作用域后台导出，避免整文件读进内存
            let vc = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: false)
            vc.allowsMultipleSelection = true
            vc.delegate = context.coordinator
            return vc
        }
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    /// 文件系统级复制到临时目录（不占内存），上传完成后由 FileTransferManager 删除。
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

    final class Coordinator: NSObject, PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
        let onPick: ([UploadItem]) -> Void
        let onCancel: () -> Void
        init(onPick: @escaping ([UploadItem]) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick; self.onCancel = onCancel
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard !results.isEmpty else { onCancel(); return }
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
                        if let item = FilePickerSheet.exportToTemp(u, name: name) {
                            lock.lock(); out.append(item); lock.unlock()
                        }
                    }
                    group.leave()
                }
            }
            group.notify(queue: .main) { self.onPick(out) }
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            controller.dismiss(animated: true)
            DispatchQueue.global(qos: .utility).async {
                var out: [UploadItem] = []
                for u in urls {
                    let scoped = u.startAccessingSecurityScopedResource()
                    if let item = FilePickerSheet.exportToTemp(u, name: u.lastPathComponent) {
                        out.append(item)
                    }
                    if scoped { u.stopAccessingSecurityScopedResource() }
                }
                DispatchQueue.main.async { self.onPick(out) }
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            controller.dismiss(animated: true)
            onCancel()
        }
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
