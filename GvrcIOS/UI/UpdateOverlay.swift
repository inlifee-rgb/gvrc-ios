import SwiftUI
import UIKit

struct UpdateOverlay: View {
    let update: PendingUpdate
    let onLater: () -> Void

    private var downloadURL: URL? { update.page ?? update.url }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 42))
                    .foregroundColor(Theme.accent)
                Text(update.title)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundColor(Theme.ink)
                HStack(spacing: 6) {
                    Text("v" + update.version)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.muted)
                    Text(update.forced ? "强制更新" : "可选更新")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(update.forced ? Theme.red : Theme.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(update.forced ? Theme.redSoft : Theme.accentSoft)
                        .clipShape(Capsule())
                }
                if !update.notes.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(update.notes, id: \.self) { note in
                                Text("• " + note)
                                    .font(.system(size: 13))
                                    .foregroundColor(Theme.ink.opacity(0.86))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .frame(maxHeight: 180)
                }
                Text(update.forced ? "此版本为强制更新，完成更新后才能继续使用。" : "发现新版本，可立即更新或稍后再说。")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.muted)
                    .multilineTextAlignment(.center)
                Button(action: openDownload) {
                    Text("立即更新")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(Theme.accent)
                        .cornerRadius(12)
                }
                .buttonStyle(PlainButtonStyle())
                if !update.forced {
                    Button(action: onLater) {
                        Text("稍后")
                            .font(.system(size: 14))
                            .foregroundColor(Theme.ink)
                            .frame(maxWidth: .infinity)
                            .frame(height: 38)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
                Text("iOS 为未签名 IPA：跳转 GitHub 下载新版后，用 AltStore / SideStore 等工具安装。")
                    .font(.system(size: 10))
                    .foregroundColor(Theme.muted)
                    .multilineTextAlignment(.center)
            }
            .padding(20)
            .frame(maxWidth: 360)
            .background(Color.white)
            .cornerRadius(22)
            .padding(.horizontal, 24)
        }
    }

    private func openDownload() {
        if let u = downloadURL {
            UIApplication.shared.open(u, options: [:], completionHandler: nil)
        }
    }
}
