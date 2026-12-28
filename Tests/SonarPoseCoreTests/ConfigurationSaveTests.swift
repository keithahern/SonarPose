import XCTest
@testable import SonarPoseCore

final class ConfigurationSaveTests: XCTestCase {

    private func saveAndLoad(_ c: SonarConfiguration) throws -> SonarConfiguration {
        let encoder = JSONEncoder()
        let data = try encoder.encode(c)
        let decoder = JSONDecoder()
        return try decoder.decode(SonarConfiguration.self, from: data)
    }

    func testBurstOffSurvivesSaving() throws {
        var config = SonarConfiguration()
        config.noiseBurstThresholdDB = nil
        let loaded = try saveAndLoad(config)
        XCTAssertNil(loaded.noiseBurstThresholdDB)
        XCTAssertEqual(loaded, config)
    }

    func testDefaultsSurviveSaving() throws {
        let defaults = SonarConfiguration()
        XCTAssertEqual(try saveAndLoad(defaults), defaults)

        var config = SonarConfiguration()
        config.leftFrequencies = [17_100]
        config.rightFrequencies = [17_500]
        config.toneLevelDB = -25
        config.windowDuration = 0.02
        config.hopDuration = 0.01
        config.speedOfSound = 345
        config.minimumSNRDB = 12
        config.noiseFrequency = 18_000
        config.smoothing = .steady
        config.calibration = SonarCalibration(yawDegreesPerMillimeter: 0.6)
        config.pitchDriftTimeConstant = 20
        config.maxPredictionInterval = 0.03
        config.yawAutoCenterTimeConstant = 60
        config.toneWeighting = .snr
        config.toneFadeDuration = 0.1
        config.toneJoinMarginDB = 4
        config.rebaseReturningTones = true
        config.tonePauseSNRDB = 2
        config.noiseBurstThresholdDB = 8
        XCTAssertEqual(try saveAndLoad(config), config)
    }
}
