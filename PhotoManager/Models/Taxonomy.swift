import Foundation

enum Taxonomy {
    static let categories: [String] = [
        "单人人像", "多人合照", "自拍", "风景自然", "城市建筑",
        "美食餐饮", "宠物动物", "植物花卉", "物品静物", "交通工具",
        "文档证件", "发票小票", "屏幕截图", "表情包或网图", "其他"
    ]

    static let scenes: [String] = [
        "室内", "户外", "海边/水域", "山林/公园", "街道",
        "餐厅/咖啡馆", "居家", "办公/学校", "商场/展会", "车内/交通", "其他"
    ]

    static let activities: [String] = [
        "旅行度假", "聚餐聚会", "节日庆典", "日常随拍",
        "工作学习", "购物消费", "演出活动", "运动健身", "其他"
    ]

    static let lightings: [String] = [
        "白天", "日落/黄昏", "夜晚/夜景", "阴雨", "室内灯光", "不明"
    ]

    static let qualities: [String] = [
        "清晰", "轻微模糊", "严重模糊/废片", "过曝/过暗", "疑似误拍"
    ]

    static let imageExtensions: Set<String> = [
        ".jpg", ".jpeg", ".png", ".webp", ".gif", ".bmp",
        ".tif", ".tiff", ".heic", ".heif",
        ".nef", ".cr2", ".arw", ".dng", ".raf", ".orf", ".rw2"
    ]

    static let rawExtensions: Set<String> = [
        ".nef", ".cr2", ".arw", ".dng", ".raf", ".orf", ".rw2", ".heic", ".heif"
    ]

    static let reliableDateSources: Set<String> = ["exif", "filename", "unix_ts"]

    static func dateSourceLabel(_ raw: String) -> String {
        switch raw {
        case "exif": return "EXIF真实时间"
        case "filename": return "文件名日期"
        case "unix_ts": return "文件名时间戳"
        case "borrowed_from_primary": return "借用主图时间"
        case "mtime": return "文件修改时间"
        default: return raw.isEmpty ? "未知" : raw
        }
    }

    static func dupRoleLabel(_ raw: String) -> String {
        switch raw {
        case "unique": return "唯一"
        case "primary": return "主图(高清)"
        case "exact_dup": return "完全重复副本"
        case "low_res_dup": return "低清副本"
        case "similar_dup": return "高度相似副本"
        default: return raw.isEmpty ? "唯一" : raw
        }
    }

    /// Normalize model output against canonical enum list to prevent category drift.
    static func normalize(_ raw: String, allowed: [String], fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return fallback }
        if allowed.contains(trimmed) { return trimmed }
        if let partial = allowed.first(where: { trimmed.contains($0) || $0.contains(trimmed) }) {
            return partial
        }
        return fallback
    }

    static func normalizeCategory(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if categories.contains(trimmed) { return trimmed }
        switch trimmed {
        case "办公/学校", "工作学习", "文档": return "文档证件"
        case "车内/交通": return "交通工具"
        case "居家", "室内", "日常随拍": return "物品静物"
        case "节日庆典", "演出活动", "运动健身": return "多人合照"
        default:
            return normalize(trimmed, allowed: categories, fallback: "其他")
        }
    }
}
