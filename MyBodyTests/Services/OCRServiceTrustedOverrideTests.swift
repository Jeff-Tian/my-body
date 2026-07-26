import XCTest
@testable import MyBody

/// Regression tests for the "运动处方基础体重" trusted-override bug
/// (report: 身高168 体重67.6kg 被识别成 30kg, iOS 18 & 26 均复现).
///
/// Root cause: `extractWeightFromExercisePrescription` was introduced
/// (commit ef6fc94, "Pattern F") under the assumption that the
/// "基础体重：X kg" printed inside the 运动处方 (exercise prescription)
/// paragraph always equals the subject's actual weight. That assumption
/// breaks on reports where the prescription section prints a **default /
/// template value** (e.g. `基础体重：30 kg`) that differs from the
/// measured weight in the 身体成分 bar-chart row (67.6 kg).
///
/// The old implementation **unconditionally overrode** the chart-row value
/// with the prescription value — so 67.6 → 30.
///
/// These tests feed hand-crafted `TextBox` arrays straight into
/// `parseBoxes` (no Vision involved, fully deterministic) to lock in the
/// corrected cross-validation behaviour.
final class OCRServiceTrustedOverrideTests: XCTestCase {

    // MARK: - Builders

    /// Build a TextBox with normalized coordinates (Vision coordinate space:
    /// origin at bottom-left, 0~1). `cy` measured from bottom.
    private func box(
        _ text: String,
        cx: CGFloat,
        cy: CGFloat,
        w: CGFloat = 0.10,
        h: CGFloat = 0.018
    ) -> OCRService.TextBox {
        OCRService.TextBox(
            text: text,
            box: CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
        )
    }

    /// Minimal box set modelling the failing report:
    ///  - 体重 bar-chart row at cy=0.70 showing the real value `67.6 kg`
    ///    plus its printed reference range `52.8~71.4` (typical for 168cm).
    ///  - 运动处方 paragraph down at cy=0.30 printing `基础体重：30 kg`.
    private func makeBoxes_prescriptionSays30_chartSays676() -> [OCRService.TextBox] {
        [
            // ── 体重 bar-chart row (cy≈0.70) ─────────────────────────
            box("体重",        cx: 0.10, cy: 0.700, w: 0.06),
            box("67.6 kg",     cx: 0.30, cy: 0.700, w: 0.09),
            box("52.8~71.4",   cx: 0.55, cy: 0.700, w: 0.12),

            // ── 运动处方 paragraph (cy≈0.30) ─────────────────────────
            box("每项运动所消耗的能量（基础体重：",
                cx: 0.20, cy: 0.300, w: 0.30),
            box("30 kg /持续时间：30分钟/单位：大卡）",
                cx: 0.55, cy: 0.300, w: 0.34),
        ]
    }

    /// Variant where the prescription value MATCHES the chart value
    /// (the scenario Pattern F was originally designed for, IMG_2245).
    private func makeBoxes_prescriptionSays68_chartSays681() -> [OCRService.TextBox] {
        [
            box("体重",        cx: 0.10, cy: 0.700, w: 0.06),
            box("68.1 kg",     cx: 0.30, cy: 0.700, w: 0.09),
            box("53.4~72.3",   cx: 0.55, cy: 0.700, w: 0.12),

            box("每项运动所消耗的能量（基础体重：68.1 kg /持续时间：30分钟）",
                cx: 0.35, cy: 0.300, w: 0.55),
        ]
    }

    /// Variant where the chart row is unreadable (Vision returned junk) and
    /// only the prescription carries the truth — Pattern F's original
    /// rescue scenario. The override must still apply here.
    private func makeBoxes_onlyPrescriptionHasWeight() -> [OCRService.TextBox] {
        [
            box("体重",        cx: 0.10, cy: 0.700, w: 0.06),
            box("52.8~71.4",   cx: 0.55, cy: 0.700, w: 0.12),
            // no usable chart value — axis ticks only
            box("40",          cx: 0.30, cy: 0.700, w: 0.03, h: 0.010),
            box("55",          cx: 0.38, cy: 0.700, w: 0.03, h: 0.010),
            box("70",          cx: 0.46, cy: 0.700, w: 0.03, h: 0.010),

            box("每项运动所消耗的能量（基础体重：67.6 kg /持续时间：30分钟）",
                cx: 0.35, cy: 0.300, w: 0.55),
        ]
    }

    // MARK: - Tests

    /// The reported bug: prescription prints a template default (30 kg)
    /// while the chart row carries the real weight (67.6 kg). The chart
    /// value must win — the prescription is only a rescue source, not an
    /// unconditional override.
    func test_parseBoxes_prescriptionConflictsWithChart_chartWins() {
        let service = OCRService()
        let report = service.parseBoxes(makeBoxes_prescriptionSays30_chartSays676())

        XCTAssertEqual(
            report.weight ?? .nan, 67.6, accuracy: 0.05,
            "chart-row value 67.6 must win over conflicting prescription default 30"
        )
    }

    /// Pattern F's original rescue case: prescription agrees with chart.
    /// Result must stay correct (no regression on IMG_2245-like input).
    func test_parseBoxes_prescriptionAgreesWithChart_valuePreserved() {
        let service = OCRService()
        let report = service.parseBoxes(makeBoxes_prescriptionSays68_chartSays681())

        XCTAssertEqual(
            report.weight ?? .nan, 68.1, accuracy: 0.05,
            "agreeing prescription value must not disturb the chart value"
        )
    }

    /// Pattern F's rescue case: chart row has no readable value, only the
    /// prescription carries the truth. The prescription must still be used.
    func test_parseBoxes_chartUnreadable_prescriptionRescues() {
        let service = OCRService()
        let report = service.parseBoxes(makeBoxes_onlyPrescriptionHasWeight())

        XCTAssertEqual(
            report.weight ?? .nan, 67.6, accuracy: 0.05,
            "when chart row is unreadable, prescription value must rescue the field"
        )
    }
}
