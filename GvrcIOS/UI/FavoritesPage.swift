import SwiftUI

struct FavoritesPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    PageHeader(
                        title: "收藏设备",
                        subtitle: "经常连接的电脑可以收藏，下次无需再输入设备 ID。"
                    )
                    Button {
                        model.editFavorite(index: -1, initial: nil)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
                            Text("添加").font(.system(size: 14, weight: .semibold))
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle(height: 36, fillWidth: false))
                }
                .padding(.bottom, 4)

                if model.favorites.isEmpty {
                    EmptyCard(
                        title: "还没有收藏设备",
                        desc: "把常连的电脑收藏起来，保存备注名、设备 ID 与验证码，下次一键连接。",
                        actionText: "添加收藏设备"
                    ) {
                        model.editFavorite(index: -1, initial: nil)
                    }
                } else {
                    ForEach(model.favorites.indices, id: \.self) { index in
                        let fav = model.favorites[index]
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 12) {
                                IconBox(systemName: "star.fill", size: 44, iconSize: 20)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(fav.name)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundColor(Theme.ink)
                                        .lineLimit(1)
                                    Text(favoriteSubtitle(fav))
                                        .font(.system(size: 11))
                                        .foregroundColor(Theme.muted)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Button {
                                    model.editFavorite(index: index, initial: fav)
                                } label: {
                                    Image(systemName: "square.and.pencil")
                                        .font(.system(size: 16))
                                        .foregroundColor(Theme.muted)
                                        .frame(width: 34, height: 34)
                                }
                                Button {
                                    model.confirmDeleteFavorite(index: index)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 16))
                                        .foregroundColor(Theme.muted)
                                        .frame(width: 34, height: 34)
                                }
                            }
                            Button("连接") {
                                model.connectFavorite(fav)
                            }
                            .buttonStyle(PrimaryButtonStyle(height: 42))
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .card()
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }

    private func favoriteSubtitle(_ fav: FavoriteDevice) -> String {
        let idPart = DeviceIds.isValid(fav.deviceId) ? "ID \(DeviceIds.format(fav.deviceId))" : fav.deviceId
        return idPart + (fav.password.isEmpty ? " · 未保存验证码" : " · 已保存验证码")
    }
}
