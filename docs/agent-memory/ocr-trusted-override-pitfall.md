# OCR "可信覆盖" 陷阱（2026-07-26）

## 事故

用户报告：身高 168cm、体重 67.6 kg 的 InBody 230 报告，被 App 识别成 **30 kg**。
iOS 18 和 iOS 26 都复现（模型版本已固定 `VNRecognizeTextRequestRevision3`，行为确定）。

## 根因

`OCRService.extractWeightFromExercisePrescription`（Pattern F，commit ef6fc94）
从"运动处方"段落抽 `基础体重：X kg`，并**无条件覆盖**柱状图主路径的解析结果。

**错误假设**：运动处方里的"基础体重"总等于被测者实际体重。

**现实**：某些 InBody 报告模板/型号在运动处方段落印刷**默认/模板值**（如
`基础体重：30 kg`），与被测者体重完全无关。这张报告就是这种情况——
柱状图主路径其实正确解析出 67.6，但被运动处方的 30 覆盖。

## 教训

**"可信来源"不能盲目可信。** 任何 override 逻辑都要回答："当可信来源和
主路径冲突时，谁对谁错？"——必须有**独立的第三方证据**来仲裁。

## 修复（三态 + 范围仲裁）

冲突时用体重行的**印刷正常范围**（如 `52.8~71.4`）做第三方仲裁：
- 只有一个候选落在范围内 → 信它
- 都在 / 都不在 / 没有印刷范围 → 退回采信运动处方（印刷体平均仍比柱状图稳）

两个真实场景同时满足：
- IMG_2245：chart=238(轴刻度) vs 处方=68.1，范围 53.4~72.3 → 信 68.1 ✅
- 本次报告：chart=67.6 vs 处方=30(模板)，范围 52.8~71.4 → 信 67.6 ✅

## 回归测试

`MyBodyTests/Services/OCRServiceTrustedOverrideTests.swift` —— 用纯构造的
`TextBox` 数组（不依赖 Vision、不依赖 HEIC fixture）覆盖三个场景：
1. 冲突时 chart 赢（本次 bug）
2. 一致时值保留
3. chart 不可读时处方救援（IMG_2245 原始）

**手法值得复用**：`OCRService.TextBox` 是 internal + `parseBoxes` 可直接喂
box 数组，因此解析层的 bug 可以用纯逻辑测试重现，不需要真图。

## 相关

- 同一张报告的"体脂肪=30、体脂率=30、身体水分=24"是**独立的**柱状图
  轴刻度/跨行渗透问题，与本次修复无关，需用真图跑
  `make test-ocr-dump OCR_DUMP_IMAGE_PATH=<原图>` 进一步诊断。
- `docs/ocr-learning-roadmap.md` 可能有更长期的 OCR 学习路线。
