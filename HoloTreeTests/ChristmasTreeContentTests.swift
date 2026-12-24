import Foundation
import simd
import XCTest
@testable import HoloTree

final class ChristmasTreeContentTests: XCTestCase {
    func testTreeThemePalettesAreComplete() {
        for theme in TreeTheme.allCases {
            XCTAssertFalse(theme.displayName.isEmpty)
            XCTAssertFalse(theme.ornamentColors.isEmpty)
            XCTAssertFalse(theme.lightColors.isEmpty)
            XCTAssertGreaterThanOrEqual(theme.giftPalettes.count, 5)
            XCTAssertGreaterThan(simd_length(theme.starEmissive), 1.0)
        }
    }

    func testLightingModeShaderIndicesAreUnique() {
        let indices = Set(TreeLightingMode.allCases.map(\.shaderModeIndex))
        XCTAssertEqual(indices.count, TreeLightingMode.allCases.count)
    }

    func testTreeStatisticsAndSafePhysicalBounds() {
        let stats = ChristmasTreeContent.buildTreeStatistics(theme: .classic)
        XCTAssertGreaterThanOrEqual(stats.tierCount, 8)
        XCTAssertGreaterThanOrEqual(stats.bulbCount, 80)
        XCTAssertGreaterThanOrEqual(stats.ornamentCount, 30)
        XCTAssertGreaterThanOrEqual(stats.giftCount, 5)
        XCTAssertGreaterThanOrEqual(stats.snowCount, 150)

        let bounds = ChristmasTreeContent.approximateTreeBounds()
        XCTAssertEqual(bounds.min.y, 0.0, accuracy: 0.002)
        XCTAssertGreaterThanOrEqual(bounds.max.y, 0.056)
        XCTAssertLessThanOrEqual(bounds.max.y, 0.072)
        XCTAssertLessThanOrEqual(abs(bounds.min.x), 0.028)
        XCTAssertLessThanOrEqual(abs(bounds.max.x), 0.028)
        XCTAssertLessThanOrEqual(abs(bounds.min.z), 0.028)
        XCTAssertLessThanOrEqual(abs(bounds.max.z), 0.028)
    }

    func testManualFoldOverridePreservesSplitAndPosture() {
        var geometry = FoldedStageGeometry()
        geometry.manualFoldOverride = true
        geometry.hingeAngleDegrees = 115.0
        geometry.splitFraction = 0.48
        XCTAssertEqual(geometry.evaluatePosture(gravity: SIMD3<Float>(0, 1, 0)), .valid)
        XCTAssertEqual(geometry.splitFraction, 0.48, accuracy: 1e-5)
    }

    func testCalibrationSettingsManualFoldCodableRoundTrip() throws {
        var settings = CalibrationSettings()
        settings.manualFoldOverride = true
        settings.manualHingeAngleDegrees = 124.5
        settings.manualSplitFraction = 0.52

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(CalibrationSettings.self, from: data)
        XCTAssertTrue(decoded.manualFoldOverride)
        XCTAssertEqual(decoded.manualHingeAngleDegrees, 124.5, accuracy: 1e-6)
        XCTAssertEqual(decoded.manualSplitFraction, 0.52, accuracy: 1e-6)
    }
}
