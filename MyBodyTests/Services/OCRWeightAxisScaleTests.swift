import XCTest
@testable import MyBody

/// Regression test for the "weight read as 30 kg" bug.
///
/// Symptom (reported 2026-07-26): a report whose body-weight column clearly
/// shows 67.6 kg is parsed as 30 kg.
///
/// Root cause: the InBody 230 weight row has **no printed reference range**
/// (unlike skeletalMuscle / bodyFatMass which carry `53.4~72.3` etc.). The
/// row only contains the bar-chart axis ticks `30 55 80 105 130` and the
/// measured value `67.6 kg`. Because `rowRange == nil`:
///   - `narrowed` collapses to the wide `expected` (20...250),
///   - `Pattern D` hard-tighten does NOT fire (it requires `rowRange != nil`),
///   - the axis tick `30` enters the `inExpected` pool,
///   - `pickHighestScoring` only gives axis ticks a -5 penalty, but when the
///     measured-value box is missing/weak the tick can still win with a
///     non-negative score.
///
/// These tests construct synthetic TextBox layouts that mirror the real
/// InBody 230 weight row geometry and assert the parser rejects the axis
/// tick 30 in favor of 67.6 (or returns nil when 67.6 is genuinely absent,
/// rather than silently substituting 30).
final class OCRWeightAxisScaleTests: XCTestCase {

    private func makeBox(_ text: String, cx: Double, cy: Double, w: Double = 0.04, h: Double = 0.018) -> OCRService.TextBox {
        OCRService.TextBox(
            text: text,
            box: CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
        )
    }

    // MARK: - Scenario A: measured value 67.6 kg is present alongside axis ticks

    /// Mirrors the real InBody 230 weight row:
    ///   `体重`  [30] [55] [80] [105] [130]  [67.6 kg]
    /// The axis ticks are evenly-spaced integers; 67.6 kg sits to the right
    /// of the last tick, carries a `kg` unit, and is a decimal.
    func test_weightRow_withAxisTicksAndMeasuredValue_picksMeasuredValue() {
        let cy = 0.78
        let boxes: [OCRService.TextBox] = [
            // label
            makeBox("体重", cx: 0.06, cy: cy, w: 0.05, h: 0.020),
            // axis ticks (evenly spaced integers, ascending)
            makeBox("30",  cx: 0.20, cy: cy),
            makeBox("55",  cx: 0.30, cy: cy),
            makeBox("80",  cx: 0.40, cy: cy),
            makeBox("105", cx: 0.50, cy: cy),
            makeBox("130", cx: 0.60, cy: cy),
            // measured value — rightmost, with unit, decimal
            makeBox("67.6 kg", cx: 0.78, cy: cy, w: 0.06, h: 0.024)
        ]

        let service = OCRService()
        let report = service.parseBoxes(boxes)

        XCTAssertEqual(
            report.weight ?? .nan, 67.6, accuracy: 0.05,
            "weight should be 67.6 kg (the measured value), not 30 (an axis tick)"
        )
    }

    // MARK: - Scenario A2: measured value's number and unit are split into two boxes

    /// The real-world failure (reported 2026-07-26): Vision splits the
    /// measured value into a pure-number box `67.6` and a separate `kg` box.
    /// The number box now scores the same as an axis tick on the "unit"
    /// dimension (both lack `kg` in-text), so the leftmost axis tick `30`
    /// — which is an integer and may sit at a similar height — can out-score
    /// 67.6. The parser must still prefer the decimal 67.6 over the integer
    /// axis tick 30.
    func test_weightRow_splitNumberAndUnit_stillPicksMeasuredValue() {
        let cy = 0.78
        let boxes: [OCRService.TextBox] = [
            makeBox("体重", cx: 0.06, cy: cy, w: 0.05, h: 0.020),
            // axis ticks
            makeBox("30",  cx: 0.20, cy: cy),
            makeBox("55",  cx: 0.30, cy: cy),
            makeBox("80",  cx: 0.40, cy: cy),
            makeBox("105", cx: 0.50, cy: cy),
            makeBox("130", cx: 0.60, cy: cy),
            // measured value split: number box (no unit in text) + unit box
            makeBox("67.6", cx: 0.74, cy: cy, w: 0.05, h: 0.024),
            makeBox("kg",   cx: 0.80, cy: cy, w: 0.03, h: 0.024)
        ]

        let service = OCRService()
        let report = service.parseBoxes(boxes)

        XCTAssertEqual(
            report.weight ?? .nan, 67.6, accuracy: 0.05,
            "weight should be 67.6 even when the unit is split into a separate box; must not fall back to the axis tick 30"
        )
    }

    // MARK: - Scenario A3: measured value is a pure integer (e.g. 68 kg) competing with axis ticks

    /// Some reports print weight as a whole number (68 kg). When the unit
    /// is split off, 68 is an integer just like the axis ticks 30/55/80/105/130.
    /// The only differentiator is position (rightmost) and the adjacent `kg`
    /// box. The parser must still pick 68, not 30.
    func test_weightRow_integerMeasuredValueWithSplitUnit_picksMeasuredValue() {
        let cy = 0.78
        let boxes: [OCRService.TextBox] = [
            makeBox("体重", cx: 0.06, cy: cy, w: 0.05, h: 0.020),
            makeBox("30",  cx: 0.20, cy: cy),
            makeBox("55",  cx: 0.30, cy: cy),
            makeBox("80",  cx: 0.40, cy: cy),
            makeBox("105", cx: 0.50, cy: cy),
            makeBox("130", cx: 0.60, cy: cy),
            makeBox("68",  cx: 0.74, cy: cy, w: 0.04, h: 0.024),
            makeBox("kg",  cx: 0.80, cy: cy, w: 0.03, h: 0.024)
        ]

        let service = OCRService()
        let report = service.parseBoxes(boxes)

        XCTAssertEqual(
            report.weight ?? .nan, 68.0, accuracy: 0.05,
            "integer measured value 68 (with split kg) must beat axis tick 30"
        )
    }

    // MARK: - Scenario B: measured value is absent — parser must NOT substitute an axis tick

    /// When the measured-value box is missing (OCR dropped it), the parser
    /// must return nil for weight rather than silently substituting the
    /// leftmost axis tick (30). Substituting a plausible-but-wrong value is
    /// worse than reporting "unrecognized" — the UI prompts a rescan / manual
    /// entry, while a wrong 30 kg gets written to HealthKit.
    func test_weightRow_axisTicksOnly_noMeasuredValue_returnsNilNotAxisTick() {
        let cy = 0.78
        let boxes: [OCRService.TextBox] = [
            makeBox("体重", cx: 0.06, cy: cy, w: 0.05, h: 0.020),
            makeBox("30",  cx: 0.20, cy: cy),
            makeBox("55",  cx: 0.30, cy: cy),
            makeBox("80",  cx: 0.40, cy: cy),
            makeBox("105", cx: 0.50, cy: cy),
            makeBox("130", cx: 0.60, cy: cy)
            // NOTE: no measured-value box — OCR failed to capture 67.6 kg
        ]

        let service = OCRService()
        let report = service.parseBoxes(boxes)

        XCTAssertNil(
            report.weight,
            "when the measured value is absent, weight must be nil, not an axis tick (30)"
        )
        XCTAssertTrue(
            report.failedFields.contains("weight"),
            "weight should be flagged as a failed field when no measured value is found"
        )
    }

    // MARK: - Scenario C: axis tick 30 is the ONLY in-range candidate — must still be rejected

    /// Pathological case: only the label and a single axis tick `30` survive
    /// OCR. 30 falls inside `expected: 20...250`, so the old logic would
    /// happily return it. A lone integer with no unit, no decimal, and no
    /// sibling ticks is still not a measured value — it is almost certainly
    /// an axis label. The parser must reject it.
    func test_weightRow_singleAxisTickOnly_rejectsTick() {
        let cy = 0.78
        let boxes: [OCRService.TextBox] = [
            makeBox("体重", cx: 0.06, cy: cy, w: 0.05, h: 0.020),
            makeBox("30", cx: 0.20, cy: cy)
        ]

        let service = OCRService()
        let report = service.parseBoxes(boxes)

        XCTAssertNil(
            report.weight,
            "a lone axis tick (30) with no unit/decimal must not be reported as weight"
        )
    }
}
