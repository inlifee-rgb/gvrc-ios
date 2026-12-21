import Foundation

struct FavoriteDevice: Codable, Identifiable {
    var name: String = ""
    var deviceId: String = ""
    var password: String = ""

    var id: String { deviceId + "|" + name }
}

struct RecentDevice: Codable, Identifiable {
    var name: String = ""
    var deviceId: String = ""
    var timeUnix: Int64 = 0

    var id: String { deviceId + "|" + String(timeUnix) }
}

struct QualityPreset: Identifiable {
    let key: String
    let title: String
    let desc: String
    let fps: Int
    let kbps: Int

    var id: String { key }
}

enum QualityPresets {
    static let all: [QualityPreset] = [
        QualityPreset(key: "smooth", title: "流畅", desc: "24 fps · 1.2 Mbps · 省流量，适合手机流量/弱网（默认）", fps: 24, kbps: 1200),
        QualityPreset(key: "balanced", title: "均衡", desc: "30 fps · 4 Mbps · 清晰度与流畅度平衡（推荐）", fps: 30, kbps: 4000),
        QualityPreset(key: "hd", title: "高清", desc: "60 fps · 8 Mbps · 高帧率，适合动作/游戏画面", fps: 60, kbps: 8000)
    ]

    static func byKey(_ key: String?) -> QualityPreset {
        all.first(where: { $0.key == key }) ?? all[0]
    }
}

enum Prefs {
    private static let kFav = "gvrc.favorites"
    private static let kRecent = "gvrc.recent"
    private static let kQuality = "gvrc.quality"

    static func loadFavorites() -> [FavoriteDevice] {
        guard let data = UserDefaults.standard.data(forKey: kFav) else { return [] }
        return (try? JSONDecoder().decode([FavoriteDevice].self, from: data)) ?? []
    }

    static func saveFavorites(_ list: [FavoriteDevice]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: kFav)
        }
    }

    static func loadRecent() -> [RecentDevice] {
        guard let data = UserDefaults.standard.data(forKey: kRecent) else { return [] }
        return (try? JSONDecoder().decode([RecentDevice].self, from: data)) ?? []
    }

    static func saveRecent(_ list: [RecentDevice]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: kRecent)
        }
    }

    static func loadQuality() -> String {
        UserDefaults.standard.string(forKey: kQuality) ?? "smooth"
    }

    static func saveQuality(_ key: String) {
        UserDefaults.standard.set(key, forKey: kQuality)
    }
}
