import Foundation
import Testing

@testable import ViewfinderNikon

@Suite("Shooting math")
struct ShootingMathTests {
    @Test func imageAreasFollowNikonsPublishedSizes() {
        #expect(abs(ZRImageArea.fxStills.width - 35.9) < 1e-9)
        #expect(abs(ZRImageArea.fxStills.height - 23.93) < 0.01)  // 4032 px at 35.9/6048 mm
        #expect(abs(ZRImageArea.fxVideo.height - 20.19) < 0.01)
        #expect(abs(ZRImageArea.dxVideo.width - 23.65) < 0.01)
        #expect(abs(ShootingMath.cropFactor(.dxVideo) - 1.522) < 0.01)
        #expect(abs(ShootingMath.cropFactor(.fxVideo) - 1.003) < 0.001)
        #expect(ZRImageArea.forRecording(width: 6048, height: 3402, dx: false) == .fxVideo)
        #expect(ZRImageArea.forRecording(width: 3840, height: 2160, dx: true) == .dxVideo)
    }

    @Test func depthOfFieldMatchesTheThinLensFormula() throws {
        let dof = try #require(
            ShootingMath.depthOfField(focalLength: 50, aperture: 2.8, distance: 3000, circleOfConfusion: 0.03))
        #expect(abs(dof.hyperfocal - 29_811.9) < 0.5)
        #expect(abs(dof.near - 2_729.5) < 0.5)
        #expect(abs((dof.far ?? 0) - 3_330.1) < 0.5)
        // Beyond the hyperfocal distance the far limit is infinity.
        let far = try #require(
            ShootingMath.depthOfField(focalLength: 24, aperture: 8, distance: 5000, circleOfConfusion: 0.03))
        #expect(far.far == nil && far.total == nil)
        #expect(ShootingMath.depthOfField(focalLength: 50, aperture: 2.8, distance: 40, circleOfConfusion: 0.03) == nil)
        #expect(abs(ShootingMath.circleOfConfusion(for: .fxStills) - 0.0288) < 0.0005)
    }

    @Test func shutterAngleAndExposure() {
        #expect(abs(ShootingMath.seconds(shutterAngle: 180, framesPerSecond: 24) - 1.0 / 48) < 1e-12)
        #expect(abs(ShootingMath.shutterAngle(seconds: 1.0 / 50, framesPerSecond: 25) - 180) < 1e-9)
        #expect(abs(ShootingMath.stops(opticalDensity: 0.9) - 2.99) < 0.01)
        // One stop smaller aperture doubles the time.
        let t = ShootingMath.equivalentSeconds(
            seconds: 1.0 / 50, aperture: 2.8, iso: 800, ndStops: 0, toAperture: 2.8 * 2.0.squareRoot(), iso: 800, ndStops: 0)
        #expect(abs(t - 1.0 / 25) < 1e-9)
        // Removing three stops of ND and dropping ISO 3 stops balances out.
        let same = ShootingMath.equivalentSeconds(
            seconds: 1.0 / 50, aperture: 4, iso: 6400, ndStops: 3, toAperture: 4, iso: 800, ndStops: 0)
        #expect(abs(same - 1.0 / 50) < 1e-12)
        #expect(abs(ShootingMath.exposureValue(aperture: 1, seconds: 1, iso: 100)) < 1e-12)
    }

    @Test func flickerFreeShutters() {
        #expect(ShootingMath.flickerFreeAngles(framesPerSecond: 25, mainsHertz: 50).map { $0.rounded() } == [90, 180, 270, 360])
        #expect(ShootingMath.flickerFreeAngles(framesPerSecond: 24, mainsHertz: 60).map { $0.rounded() } == [72, 144, 216, 288, 360])
        let at24on50 = ShootingMath.flickerFreeAngles(framesPerSecond: 24, mainsHertz: 50)
        #expect(at24on50.count == 4 && abs(at24on50[1] - 172.8) < 1e-9)
        #expect(ShootingMath.isFlickerFree(seconds: 1.0 / 50, mainsHertz: 50))
        #expect(!ShootingMath.isFlickerFree(seconds: 1.0 / 48, mainsHertz: 50))
        #expect(ShootingMath.isFlickerFree(seconds: 1.0 / 60, mainsHertz: 60))
    }

    @Test func recordingTimeAndStorage() {
        // 128 GB at 800 Mb/s: 128 × 8000 / 800 / 60 ≈ 21.3 minutes.
        #expect(abs(ShootingMath.recordingMinutes(gigabytes: 128, megabitsPerSecond: 800) - 21.333) < 0.01)
        #expect(abs(ShootingMath.gigabytes(minutes: 10, megabitsPerSecond: 800) - 60) < 1e-9)
    }

    @Test func panningAndCoverage() {
        let aov = ShootingMath.angleOfView(focalLength: 50, across: ZRImageArea.fxVideo.width)
        #expect(abs(aov - 39.5) < 0.1)
        let pan = ShootingMath.panningDegreesPerSecond(focalLength: 50, area: .fxVideo, framesPerSecond: 24)
        #expect(abs(pan - aov / 7) < 1e-9)
        #expect(abs(ShootingMath.panningDegreesPerSecond(focalLength: 50, area: .fxVideo, framesPerSecond: 48) - 2 * pan) < 1e-9)
        // A DX lens's ~28 mm circle covers the DX area but not FX video.
        #expect(ShootingMath.coverage(imageCircle: 28.4, area: .dxVideo) >= 1)
        #expect(ShootingMath.coverage(imageCircle: 28.4, area: .fxVideo) < 1)
    }
}
