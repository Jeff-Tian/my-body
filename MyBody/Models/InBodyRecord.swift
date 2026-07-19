import Foundation
import SwiftData

@Model
final class InBodyRecord {
    var id: UUID
    var scanDate: Date
    var scanTime: String?

    // MARK: - Body Composition
    var weight: Double?
    var skeletalMuscle: Double?
    var bodyFatMass: Double?
    var totalBodyWater: Double?
    var leanBodyMass: Double?

    // MARK: - Obesity Analysis
    var bmi: Double?
    var bodyFatPercent: Double?
    var whr: Double?

    // MARK: - Other Metrics
    var bmr: Double?
    var inbodyScore: Int?
    var visceralFatLevel: Int?
    var dailyCalorie: Double?

    // MARK: - Segmental Muscle (kg)
    var segMuscleLeftArm: Double?
    var segMuscleRightArm: Double?
    var segMuscleTrunk: Double?
    var segMuscleLeftLeg: Double?
    var segMuscleRightLeg: Double?

    // MARK: - Segmental Fat (%)
    var segFatLeftArm: Double?
    var segFatRightArm: Double?
    var segFatTrunk: Double?
    var segFatLeftLeg: Double?
    var segFatRightLeg: Double?

    // MARK: - Photo
    @Attribute(.externalStorage) var photoData: Data?
    @Attribute(.externalStorage) var thumbnailData: Data?
    var photoAssetIdentifier: String?
    /// 照片拍摄时间，从 PHAsset 的 EXIF 元数据中提取并持久化。
    var photoCaptureDate: Date?

    // MARK: - OCR provenance
    /// 解析时每个字段命中的 OCR 原始 box 文本，JSON 编码的 `[字段名: 原始文本]`。
    /// 用户修改值时用它回溯 OCR 到底看到了什么，从而把 (字段, 原始文本) → 新值
    /// 写入 `OCRCorrection`，实现"越用越准"的本地反馈环。
    var ocrRawTextsJSON: Data?

    var createdAt: Date

    init(
        id: UUID = UUID(),
        scanDate: Date = Date(),
        scanTime: String? = nil,
        weight: Double? = nil,
        skeletalMuscle: Double? = nil,
        bodyFatMass: Double? = nil,
        totalBodyWater: Double? = nil,
        leanBodyMass: Double? = nil,
        bmi: Double? = nil,
        bodyFatPercent: Double? = nil,
        whr: Double? = nil,
        bmr: Double? = nil,
        inbodyScore: Int? = nil,
        visceralFatLevel: Int? = nil,
        dailyCalorie: Double? = nil,
        segMuscleLeftArm: Double? = nil,
        segMuscleRightArm: Double? = nil,
        segMuscleTrunk: Double? = nil,
        segMuscleLeftLeg: Double? = nil,
        segMuscleRightLeg: Double? = nil,
        segFatLeftArm: Double? = nil,
        segFatRightArm: Double? = nil,
        segFatTrunk: Double? = nil,
        segFatLeftLeg: Double? = nil,
        segFatRightLeg: Double? = nil,
        photoData: Data? = nil,
        thumbnailData: Data? = nil,
        photoAssetIdentifier: String? = nil,
        photoCaptureDate: Date? = nil,
        ocrRawTextsJSON: Data? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.scanDate = scanDate
        self.scanTime = scanTime
        self.weight = weight
        self.skeletalMuscle = skeletalMuscle
        self.bodyFatMass = bodyFatMass
        self.totalBodyWater = totalBodyWater
        self.leanBodyMass = leanBodyMass
        self.bmi = bmi
        self.bodyFatPercent = bodyFatPercent
        self.whr = whr
        self.bmr = bmr
        self.inbodyScore = inbodyScore
        self.visceralFatLevel = visceralFatLevel
        self.dailyCalorie = dailyCalorie
        self.segMuscleLeftArm = segMuscleLeftArm
        self.segMuscleRightArm = segMuscleRightArm
        self.segMuscleTrunk = segMuscleTrunk
        self.segMuscleLeftLeg = segMuscleLeftLeg
        self.segMuscleRightLeg = segMuscleRightLeg
        self.segFatLeftArm = segFatLeftArm
        self.segFatRightArm = segFatRightArm
        self.segFatTrunk = segFatTrunk
        self.segFatLeftLeg = segFatLeftLeg
        self.segFatRightLeg = segFatRightLeg
        self.photoData = photoData
        self.thumbnailData = thumbnailData
        self.photoAssetIdentifier = photoAssetIdentifier
        self.photoCaptureDate = photoCaptureDate
        self.ocrRawTextsJSON = ocrRawTextsJSON
        self.createdAt = createdAt
    }

    /// 解码 `ocrRawTextsJSON` 为 `[字段名: OCR 原始文本]`。
    var ocrRawTexts: [String: String] {
        get {
            guard let data = ocrRawTextsJSON,
                  let dict = try? JSONDecoder().decode([String: String].self, from: data)
            else { return [:] }
            return dict
        }
        set {
            ocrRawTextsJSON = try? JSONEncoder().encode(newValue)
        }
    }

    var formattedDate: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: scanDate)
    }

    var formattedDateTime: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        if let time = scanTime {
            return "\(formattedDate) \(time)"
        }
        return formatter.string(from: scanDate)
    }

    /// 将 `scanDate`（仅日期部分）与 `scanTime`（如 "14:30"）合并为完整 `Date`。
    /// 若 `scanTime` 为 nil 或无法解析，则回退到 `scanDate`（时间部分为 00:00）。
    var dateTimeForHealthKit: Date {
        guard let time = scanTime else { return scanDate }
        let calendar = Calendar.current
        let dateComponents = calendar.dateComponents([.year, .month, .day], from: scanDate)
        // scanTime 格式可能是 "HH:mm" 或 "HH:mm:ss"
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return scanDate }
        let hour = min(max(parts[0], 0), 23)
        let minute = min(max(parts[1], 0), 59)
        let second = parts.count >= 3 ? min(max(parts[2], 0), 59) : 0
        var combined = dateComponents
        combined.hour = hour
        combined.minute = minute
        combined.second = second
        return calendar.date(from: combined) ?? scanDate
    }

    /// 拍摄时间的友好显示字符串（如 "2025-03-15 14:30:01"）。
    var formattedPhotoCaptureDate: String? {
        guard let date = photoCaptureDate else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }
}
