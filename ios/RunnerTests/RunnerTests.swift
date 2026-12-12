import AVFoundation
import Flutter
import Testing
import UIKit
@testable import Runner

struct RunnerTests {

  @Test func stabilizationPriorityRanksEnhancedHighest() {
    let modes: Set<AVCaptureVideoStabilizationMode> = [
      .standard,
      .cinematic,
      .cinematicExtended,
    ]
    #expect(BoothCamera.bestStabilizationMode(supportedModes: modes) == .cinematicExtended)

    if #available(iOS 18.0, *) {
      let withEnhanced = modes.union([.cinematicExtendedEnhanced])
      #expect(
        BoothCamera.bestStabilizationMode(supportedModes: withEnhanced)
          == .cinematicExtendedEnhanced
      )
    }

    #expect(BoothCamera.bestStabilizationMode(supportedModes: []) == .off)
  }

  @Test func formatSelectionPrefersStabilizationOverFirstMatchAnd1080p() {
    let f1080Standard = BoothCamera.FormatCandidate(
      id: "1080-std",
      width: 1920,
      height: 1080,
      supportedModes: [.standard, .cinematic],
      isSDR: true
    )
    let f28kEnhanced = BoothCamera.FormatCandidate(
      id: "2.8k-enh",
      width: 2816,
      height: 1584,
      supportedModes: [.standard, .cinematic, .cinematicExtended],
      isSDR: true
    )
    let f4kEnhanced = BoothCamera.FormatCandidate(
      id: "4k-enh",
      width: 3840,
      height: 2160,
      supportedModes: [.standard, .cinematic, .cinematicExtended],
      isSDR: true
    )
    let f1080EnhancedHDR = BoothCamera.FormatCandidate(
      id: "1080-enh-hdr",
      width: 1920,
      height: 1080,
      supportedModes: [.standard, .cinematic, .cinematicExtended],
      isSDR: false
    )
    let f1080EnhancedSDR = BoothCamera.FormatCandidate(
      id: "1080-enh-sdr",
      width: 1920,
      height: 1080,
      supportedModes: [.standard, .cinematic, .cinematicExtended],
      isSDR: true
    )

    // Higher stabilization tier beats 1080p with lower tier.
    #expect(BoothCamera.selectBestFormat(from: [f1080Standard, f4kEnhanced])?.id == "4k-enh")

    // When no 1080p format supports the top tier, smallest high-res 16:9 format beats 4K.
    #expect(
      BoothCamera.selectBestFormat(from: [f1080Standard, f4kEnhanced, f28kEnhanced])?.id
        == "2.8k-enh"
    )

    // Among formats with the same top stabilization tier, 1080p beats 4K, and SDR beats HDR.
    #expect(
      BoothCamera.selectBestFormat(from: [f4kEnhanced, f1080EnhancedHDR, f1080EnhancedSDR])?.id
        == "1080-enh-sdr"
    )
  }

  @Test func zoomCeilingClampsStrictlyBelowDualWideSwitchover() {
    #expect(BoothCamera.clampedMaxZoom(deviceMaxZoom: 5.0, switchOverZoomFactor: 2.0) == 1.95)
    #expect(BoothCamera.clampedMaxZoom(deviceMaxZoom: 12.0, switchOverZoomFactor: nil) == 10.0)
    #expect(BoothCamera.clampedMaxZoom(deviceMaxZoom: 1.5, switchOverZoomFactor: 2.0) == 1.5)
    // Lower-bound guard: never return less than minZoom even if switchOverZoomFactor is tiny.
    #expect(
      BoothCamera.clampedMaxZoom(
        deviceMinZoom: 1.0,
        deviceMaxZoom: 5.0,
        switchOverZoomFactor: 0.9
      ) == 1.0
    )
  }

  @Test func distortionCorrectionDisabledWhenStabilizationDowngrades() {
    #expect(
      BoothCamera.shouldKeepDistortionCorrection(
        beforeMode: .cinematicExtended,
        afterMode: .standard
      ) == false
    )
    if #available(iOS 18.0, *) {
      #expect(
        BoothCamera.shouldKeepDistortionCorrection(
          beforeMode: .cinematicExtendedEnhanced,
          afterMode: .cinematicExtended
        ) == false
      )
    }
    #expect(
      BoothCamera.shouldKeepDistortionCorrection(
        beforeMode: .cinematicExtended,
        afterMode: .cinematicExtended
      ) == true
    )
  }

  @Test func stabilizationModeNamesMatchMethodChannelContract() {
    #expect(BoothCamera.stabilizationModeName(.cinematicExtended) == "cinematicExtended")
    #expect(BoothCamera.stabilizationModeName(.cinematic) == "cinematic")
    #expect(BoothCamera.stabilizationModeName(.standard) == "standard")
    #expect(BoothCamera.stabilizationModeName(.off) == "off")
    if #available(iOS 18.0, *) {
      #expect(
        BoothCamera.stabilizationModeName(.cinematicExtendedEnhanced)
          == "cinematicExtendedEnhanced"
      )
    }
  }
}
