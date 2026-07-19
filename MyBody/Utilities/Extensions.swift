import SwiftUI
import Photos
import ImageIO
import MobileCoreServices

extension Color {
    static let appGreen = Color(red: 46/255, green: 204/255, blue: 113/255)
    static let appGreenLight = Color(red: 46/255, green: 204/255, blue: 113/255).opacity(0.15)
    static let appOrange = Color(red: 243/255, green: 156/255, blue: 18/255)
    static let appRed = Color(red: 231/255, green: 76/255, blue: 60/255)
    static let appBackground = Color(.systemGroupedBackground)
    static let cardBackground = Color(.systemBackground)
}

extension Double {
    var formatted1: String { String(format: "%.1f", self) }
    var formatted0: String { String(format: "%.0f", self) }
    var formatted2: String { String(format: "%.2f", self) }
}

extension View {
    func cardStyle() -> some View {
        self
            .padding()
            .background(Color.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.05), radius: 8, x: 0, y: 2)
    }
}

extension Date {
    var shortString: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: self)
    }

    var mediumString: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy年M月d日"
        return f.string(from: self)
    }
}

extension PHAsset {
    /// 从 PHAsset 的 EXIF 元数据中提取拍摄时间（`DateTimeOriginal`）。
    /// 若无法获取，返回 nil。
    var exifCaptureDate: Date? {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Date?

        PHImageManager.default().requestImageData(
            for: self,
            options: nil
        ) { data, _, _, _ in
            defer { semaphore.signal() }
            guard let data = data,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
                  let dateTimeString = exif[kCGImagePropertyExifDateTimeOriginal] as? String else {
                return
            }
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
            result = formatter.date(from: dateTimeString)
        }

        // 同步等待结果（在后台线程调用，不会阻塞主线程）
        semaphore.wait()
        return result
    }

    /// 从 PHAsset 获取完整图片数据（允许 iCloud 下载），用于回填 photoData。
    /// 在后台线程调用，返回 UIImage 的 JPEG 数据。
    func fullImageData() -> Data? {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Data?

        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isSynchronous = true
        options.isNetworkAccessAllowed = true

        PHImageManager.default().requestImageData(
            for: self,
            options: options
        ) { data, _, _, _ in
            result = data
            semaphore.signal()
        }

        semaphore.wait()
        return result
    }
}
