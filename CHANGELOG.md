# Changelog

## [Unreleased]

### zh-Hans
- 修复了照片识别流程中主线程死锁导致 app 被 iOS 看门狗强制终止（0x8BADF00D）的严重问题：读取 EXIF 拍摄时间改为后台异步执行。
- 新增 OCR 超时保护机制（10 秒），超时后允许跳过当前照片继续识别，并提供可复制的诊断信息。

### en-US
- Fixed a critical main-thread deadlock that caused the iOS watchdog to force-kill the app (0x8BADF00D) during photo recognition: EXIF capture-date reading is now performed asynchronously off the main thread.
- Added a 10-second OCR timeout guard that lets users skip the stuck photo and copy diagnostic details.

## [1.0] - 2026-07-12

### zh-Hans
- 在关于页面新增检查更新按钮。  
- 更新了发布内容。

### en-US
- Added a "Check for Updates" button in the About page.  
- Updated release notes for clarity.

## [1.0] - 2026-07-04

### zh-Hans
- 写入体重数据时可记录具体测量时间。
- 增强了日期识别功能。
- 优化趋势页面加载逻辑，修复了 iOS 26 上的闪退问题。
- 允许用户选择多张照片。
- 扫描照片时自动过滤已处理的照片。
- 重新识别过程支持断点续扫，并保持屏幕常亮。
- 优化了缩略图逻辑。

### en-US
- Users can now input specific measurement times when logging weight data.  
- Enhanced date recognition for improved accuracy.  
- Optimized loading logic for the trends page, fixing crashes on iOS 26.  
- Multiple photo selection is now allowed.  
- Scanning will filter out already processed photos.  
- The re-recognition process is now included in the resume scanning feature.  
- The screen will stay on during the re-recognition process.  
- Thumbnail logic has been improved for better performance.

## [1.0] - 2026-06-28

### zh-Hans
- 在设置页面添加了日志入口。
- 更新了版本变化。
- 修复了移动照片到身记相册的功能。
- 选择单张照片后，确保再次触发扫描识别流程。
- 选择单张照片后，避免进入全相册扫描。

### en-US
- Added a log entry in the settings page.  
- Updated version changes for better clarity.  
- Fixed the issue with moving photos to the album.  
- Ensured scanning recognition process triggers again for previously selected photos.  
- Prevented entering full album scan after selecting a single photo.

## [1.0] - 2026-06-21

### zh-Hans
- 允许删除 iCloud 照片。
- 改进导航和记录选择功能。
- 增强图表交互和数据点导航。

### en-US
- You can now delete iCloud photos directly from the app.  
- Navigation and record selection functionality has been improved.  
- Chart interaction and data point navigation have been enhanced.

## [1.0] - 2026-06-14

### zh-Hans
- 增强了扫描和识别阶段的检查点功能。
- 新增了冻结扫描窗口功能。
- 添加了照片扫描检查点功能。

### en-US
- Improved checkpointing for scan and recognition phases.  
- Introduced a frozen scan window feature.  
- Added photo scan checkpointing functionality.

## [1.0] - 2026-05-30

### zh-Hans
- 增强重新识别功能并改善OCR验证逻辑。
- 添加可缩放照片视图以提升全屏照片交互体验。
- 修复手势释放时的闪烁问题。
- 记录全屏照片视图的缩放/平移决策。

### en-US
- Enhanced re-recognition functionality and improved OCR validation logic.  
- Added ZoomablePhoto view for better image interaction in FullPhotoView.  
- Resolved flickering issue on gesture release.  
- Improved alert presentation and updated changelog.

## [1.0] - 2026-05-24

### zh-Hans
- 增加健康数据写入功能，支持体重同步和健康报告重解析。
- 实现单图导入功能，提供便捷的菜单操作。
- 更新应用名称为“身记”，并增强OCR修正功能。
- 添加隐私政策页面，并在设置中集成隐私视图。
- 增加多语言本地化支持和使用指南。
- 提供联系信息的支持页面，方便用户获取帮助。

### en-US
- Added HealthKit integration for weight synchronization and user control settings.
- Implemented single-photo import functionality with a menu-based interface.
- Enhanced OCR correction features for improved diagnostics and misread handling.
- Added a support page with contact information and usage guidelines.
- Renamed the app from "我的身体" to "身记" for a fresh identity.
- Introduced multi-language localization support for a wider audience.
- Implemented a PrivacyView in Settings with an updated privacy policy.

