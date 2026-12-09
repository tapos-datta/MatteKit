import CoreImage
import Testing
@testable import MatteDemo

@MainActor
struct DemoModelTests {
    @Test func ownMaskProducesResult() async throws {
        let model = DemoModel()
        let scene = SyntheticImages.scene(width: 300, height: 400)
        model.source = .ownMask
        model.ownMask = scene.mask
        model.photo = scene.image
        await model.processNow()

        let result = try #require(model.result)
        #expect(model.status == .idle)
        #expect(result.refined.width == 300)
        #expect(result.plain.width == 300)
        #expect(result.mask.height == 400)
        #expect(result.metrics.maskTime != nil)
        #expect(result.metrics.peakMemory > 0)
    }

    @Test func settingChangeReusesMask() async throws {
        let model = DemoModel()
        let scene = SyntheticImages.scene(width: 300, height: 400)
        model.source = .ownMask
        model.ownMask = scene.mask
        model.photo = scene.image
        await model.processNow()
        model.settings.colorExponent = 3.0
        await model.processNow()

        let result = try #require(model.result)
        #expect(result.metrics.maskTime == nil)
        #expect(result.matte.mask.extent.width == 300)
    }

    @Test func ownMaskSourceWithoutMaskAsksForOne() async {
        let model = DemoModel()
        model.source = .ownMask
        model.photo = SyntheticImages.scene(width: 300, height: 400).image
        await model.processNow()
        #expect(model.result == nil)
        guard case .message(let text) = model.status else {
            Issue.record("Expected a message, got \(model.status)")
            return
        }
        #expect(text.contains("mask"))
    }

    @Test func visionSourceExplainsSimulatorLimit() async {
        guard !MaskSource.isVisionAvailable else { return }
        let model = DemoModel()
        model.photo = SyntheticImages.scene(width: 300, height: 400).image
        await model.processNow()
        guard case .message(let text) = model.status else {
            Issue.record("Expected a message, got \(model.status)")
            return
        }
        #expect(text.contains("Simulator"))
    }
}
