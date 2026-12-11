import MatteKit
import Testing
@testable import MatteDemo

struct DemoSettingsTests {
    @Test func startsFromRecommendedConfigurationOfEachSource() {
        for source in MaskSource.allCases {
            let recommended = source.recommendedConfiguration
            #expect(DemoSettings(configuration: recommended).configuration == recommended, "\(source)")
        }
    }

    /// The live camera starts from the Vision person values plus the video values, and keeps them unchanged.
    @MainActor @Test func liveDefaultsCombineVisionAndVideoValues() {
        let configuration = LiveCameraModel.defaultConfiguration
        #expect(configuration.colorMaskExponent == 2.0)
        #expect(configuration.largePassScale == MatteConfiguration.video.largePassScale)
        #expect(configuration.alphaFormat == .premultiplied)
        #expect(configuration.temporalSmoothing == MatteConfiguration.video.temporalSmoothing)
        #expect(DemoSettings(configuration: configuration).configuration == configuration)
    }

    @Test func temporalSmoothingReachesTheConfiguration() {
        var settings = DemoSettings(configuration: .video)
        settings.temporalSmoothing = 0.3
        #expect(settings.configuration.temporalSmoothing == 0.3)
    }

    @Test(arguments: [MaskSource.visionForeground, .visionPerson])
    func visionUsesFullEdgeTintWithoutInwardFeather(source: MaskSource) {
        let settings = DemoSettings(configuration: source.recommendedConfiguration)
        #expect(settings.colorExponent == 2.0)
        #expect(settings.edgeTint == 1.0)
        #expect(settings.inwardFeatherMode == .off)
    }

    @Test func ownMaskUsesPhotoDefaults() {
        #expect(MaskSource.ownMask.recommendedConfiguration == .photo)
    }

    @Test(arguments: DemoSettings.ColorMethod.allCases)
    func colorMethodMaps(method: DemoSettings.ColorMethod) {
        var settings = DemoSettings()
        settings.colorMethod = method
        #expect(settings.configuration.colorEstimation == method.estimation)
        #expect(DemoSettings(configuration: settings.configuration).colorMethod == method)
    }

    @Test func edgeTintMaps() {
        #expect(DemoSettings().edgeTint == 0.5)
        var settings = DemoSettings()
        settings.edgeTint = 0.25
        #expect(settings.configuration.edgeTint == 0.25)
        #expect(DemoSettings(configuration: settings.configuration).edgeTint == 0.25)
    }

    @Test func colorExponentMaps() {
        var settings = DemoSettings()
        settings.colorExponent = 3.0
        #expect(settings.configuration.colorMaskExponent == 3.0)
    }

    @Test func inwardFeatherModesMap() {
        var settings = DemoSettings()
        settings.inwardFeatherMode = .off
        #expect(settings.configuration.edge.inwardFeather == nil)
        settings.inwardFeatherMode = .automatic
        #expect(settings.configuration.edge.inwardFeather == .automatic)
        settings.inwardFeatherMode = .custom
        settings.inwardFeatherPixels = 12.4
        #expect(settings.configuration.edge.inwardFeather == .pixels(12.0))
    }

    @Test func zeroPixelInwardFeatherReadsAsOff() {
        var configuration = MatteConfiguration.photo
        configuration.edge.inwardFeather = .pixels(0.0)
        #expect(DemoSettings(configuration: configuration).inwardFeatherMode == .off)
    }

    @Test func guidedFilterMaps() {
        var settings = DemoSettings()
        #expect(settings.configuration.maskRefinement == nil)
        settings.usesGuidedFilter = true
        #expect(settings.configuration.maskRefinement == .guidedFilter(radius: nil, epsilon: DemoSettings.defaultGuidedEpsilon))
        settings.usesAutomaticGuidedRadius = false
        settings.guidedRadius = 20.0
        #expect(settings.configuration.maskRefinement == .guidedFilter(radius: 20, epsilon: DemoSettings.defaultGuidedEpsilon))
    }

    @Test func guidedFilterKeepsEpsilonOfBaseConfiguration() {
        var configuration = MatteConfiguration.photo
        configuration.maskRefinement = .guidedFilter(radius: 8, epsilon: 0.01)
        let settings = DemoSettings(configuration: configuration)
        #expect(settings.usesGuidedFilter)
        #expect(!settings.usesAutomaticGuidedRadius)
        #expect(settings.configuration.maskRefinement == .guidedFilter(radius: 8, epsilon: 0.01))
    }

    @Test func edgeShiftAndFeatherMap() {
        var settings = DemoSettings()
        settings.edgeShift = -2.5
        settings.feather = 4.0
        #expect(settings.configuration.edge.shift == -2.5)
        #expect(settings.configuration.edge.feather == 4.0)
    }

    @Test(arguments: DemoSettings.LargePassScale.allCases)
    func largePassScaleMaps(scale: DemoSettings.LargePassScale) {
        var settings = DemoSettings()
        settings.largePassScale = scale
        #expect(settings.configuration.largePassScale == scale.rawValue)
    }

    @Test func largePassScaleReadsNearestCase() {
        #expect(DemoSettings.LargePassScale.nearest(to: 0.6) == .half)
        #expect(DemoSettings.LargePassScale.nearest(to: 0.3) == .quarter)
        #expect(DemoSettings.LargePassScale.nearest(to: 0.9) == .full)
    }

    @Test func keepsValuesWithoutControls() {
        var configuration = MatteConfiguration.photo
        configuration.smallBlurSize = 9
        configuration.largeBlurSize = .pixels(51)
        configuration.alphaFormat = .premultiplied
        var settings = DemoSettings(configuration: configuration)
        settings.colorExponent = 2.5
        #expect(settings.configuration.smallBlurSize == 9)
        #expect(settings.configuration.largeBlurSize == .pixels(51))
        #expect(settings.configuration.alphaFormat == .premultiplied)
    }

    @MainActor
    @Test func resetRestoresRecommendedSettings() {
        let model = DemoModel()
        model.source = .visionPerson
        model.settings.colorExponent = 4.0
        model.settings.usesGuidedFilter = true
        model.resetSettings()
        #expect(model.settings.configuration == MaskSource.visionPerson.recommendedConfiguration)
    }

    @MainActor
    @Test func changingSourceLoadsItsRecommendedSettings() {
        let model = DemoModel()
        model.settings.colorExponent = 4.0
        model.source = .ownMask
        #expect(model.settings.configuration == MatteConfiguration.photo)
    }
}
