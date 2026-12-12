# Feature spec v3: Ultra-wide stabilization and iPhone 18 Pro camera optimization

App: `booth_camera`, `D:\dev\android` (repo `joon2306/360_capture`)
Builds on: `capture_event_feature_spec.md` (draft 2) and `capture_event_feature_spec_v2.md`. Everything there still applies unless this document changes it.
Target hardware: **iPhone 18 Pro** (48MP Fusion Ultra Wide 0.5×, iOS 18+ / iOS 26)
Status: draft, 2026-12-12

## 1. Why v3

Side-by-side testing on the same 360° rig showed that LumaBooth held noticeably steadier vertical framing than `booth_camera`, especially during the first 0–4 seconds of a spin. Code inspection of `BoothCamera.swift` found four root causes:

1. `preferredVideoStabilizationMode` was never set, so AVFoundation defaulted to **`.off`**. Because the iPhone 18 Pro Ultra Wide lens has **no hardware OIS**, recordings had zero stabilization.
2. `format(for:fps:)` picked `device.formats.first` at `1920×1080` without checking `isVideoStabilizationModeSupported`, risking formats that lack extended cinematic stabilization.
3. Slow-mo `0.25×` forced `120 fps`, whereas the iPhone 18 Pro Ultra Wide lens tops out at **60 fps** for full-quality stabilized video.
4. Continuous autofocus stayed active during recording (focus only wasn't locked alongside exposure), causing focus breathing as the arm accelerated past bright backgrounds.

## 2. What changes

| # | Change | Replaces or extends |
|---|---|---|
| 1 | **Ultra-wide only:** remove the Standard/Wide lens toggle and always capture on the Ultra Wide lens (0.5×), clamped below the dual-wide switchover point so iOS never switches to the Main lens. | Replaces CS-2 lens toggle |
| 2 | **iPhone 18 Pro stabilization pipeline:** enable `.cinematicExtendedEnhanced` (with graceful fallback), pick formats by stabilization support first, and warm up stabilization before recording starts. | Extends section 10.2 of draft 2 |
| 3 | **60 fps stabilized capture & `0.5×` minimum slow-mo:** lock Ultra Wide capture to 60 fps max and set `0.5×` as the slowest speed so `.cinematicExtendedEnhanced` stays active with native 2:1 slow-mo smoothness (stability over `0.25×`). | Replaces `0.25×` in CAP-9 and `captureFpsFor` |
| 4 | **Focus lock & ultra-wide distortion correction:** lock focus at recording start (even if flash fails) and enable hardware geometric distortion correction when compatible with stabilization. | Extends FL-7 |
| 5 | **Zero startup bounce & framing diagnostics:** add a `0.3 s` pre-roll trim on top of a `0.5 s` motion confirm delay to eliminate initial arm-torque bounce, plus a stabilized safe-frame guide and live status badge in Camera settings. | Extends CS-1, CS-8, LE-5, `RenderPlan` |

---

## 3. Ultra-wide only capture

### Requirements

- **UW-1** The app always uses the **Ultra Wide (0.5×)** lens. The Standard / Wide lens selector is removed from Camera settings.
- **UW-2** To keep the back torch working (FL-1), the native camera selects `.builtInDualWideCamera` when available and supports the required stabilized format, falling back to `.builtInUltraWideCamera` only if needed.
- **UW-3** When using `.builtInDualWideCamera`, the allowed zoom range is **clamped strictly below the first lens switchover factor** (`virtualDeviceSwitchOverVideoZoomFactors.first`, e.g., capped just below 1×/2.0 native factor), so the operator can fine-tune wide framing without ever triggering a mid-spin jump to the Main lens.
- **UW-4** Existing saved `CameraSettings` that stored `standard` migrate cleanly to `wide` at the minimum wide zoom on launch.

```gherkin
Feature: Ultra-wide only capture

  Scenario: Camera settings uses Ultra Wide without a lens toggle
    When the operator opens Camera settings
    Then the Ultra Wide lens is active
    And no Standard/Wide lens toggle is shown

  Scenario: Zoom never switches away from the Ultra Wide sensor
    Given Camera settings is open on an iPhone 18 Pro using the dual-wide device
    When the operator drags the zoom slider to its maximum
    Then the camera stays on the Ultra Wide sensor
    And does not jump to the Main lens
```

---

## 4. Video stabilization pipeline (iPhone 18 Pro)

### Requirements

- **STAB-1** On the movie recording connection (`movieOutput.connection(with: .video)`), the app requests the strongest stabilization mode supported by the active format in this exact priority order:
  1. `.cinematicExtendedEnhanced` (iOS 18+)
  2. `.cinematicExtended`
  3. `.cinematic`
  4. `.standard`
- **STAB-2** **Format selection ranks stabilization first.** `format(for:fps:)` evaluates all candidate formats on the selected device that support the target FPS and picks the format supporting the highest stabilization mode in STAB-1.
  - Prefer `1920×1080` formats first when they support `.cinematicExtendedEnhanced`.
  - If no `1920×1080` format supports `.cinematicExtendedEnhanced` at the target FPS on the Ultra Wide lens, allow higher-resolution 16:9 formats (e.g., 2.8K / 4K) that do, and let `BoothRenderer` downscale to `1080×1920`.
- **STAB-3** Stabilization is applied **during `configure()` before `session.startRunning()` completes**, never inside `record()`. This ensures the gyroscope-assisted EIS buffer is already settled before frame 0 of every recording.
- **STAB-4** **60 fps stabilized capture & `0.5×` minimum speed on Ultra Wide (stability first):**
  - Because the iPhone 18 Pro Ultra Wide lens tops out at 60 fps for full-quality stabilized video, capture FPS is capped at **60 fps** (`30` for normal/rapid-only plans, `60` whenever any segment is `< 1.0×`).
  - `0.25×` is removed from `speedChoices`; the slowest selectable speed is **`0.5×`** (exact 2:1 mapping from 60 fps capture to 30 fps output, with zero frame-duplication stutter and guaranteed `.cinematicExtendedEnhanced` stabilization).
  - The default template's slow-mo segment changes from `0.25×` to `0.5×`, and any previously saved `0.25×` segments migrate cleanly to `0.5×` on load.
- **STAB-5** After starting the session, the native layer reads `connection.activeVideoStabilizationMode` and returns it (along with the actual capture FPS and resolution) in `CameraInfo`, so the UI can confirm stabilization is truly active.

```gherkin
Feature: iPhone 18 Pro video stabilization

  Scenario: Enhanced stabilization is active before recording starts
    Given the app is running on an iPhone 18 Pro
    When the Launch event screen configures the camera at 60 fps
    Then the movie connection uses cinematicExtendedEnhanced stabilization
    And stabilization is already active while the booth is armed

  Scenario: Format selection prefers stabilization over first match
    Given the Ultra Wide device exposes multiple 60 fps formats
    And the first format does not support cinematicExtendedEnhanced
    When the camera is configured
    Then a format that supports cinematicExtendedEnhanced is selected

  Scenario: Slow-mo uses 0.5x at 60 fps to guarantee enhanced stabilization
    Given the operator opens Capture settings
    Then the slowest selectable speed is 0.5x
    And when the event launches with a 0.5x segment, the camera records at 60 fps with cinematicExtendedEnhanced active

  Scenario: Saved 0.25x settings migrate cleanly
    Given a previously saved event configuration contains a 0.25x segment
    When the app loads Capture settings
    Then that segment is migrated to 0.5x
```

---

## 5. Optical stability: focus lock & distortion correction

### Requirements

- **OPT-1** **Focus lock on every recording:** When `record(...)` begins, the camera locks `focusMode = .locked` (when supported) after the 0.2 s settle window—**regardless of whether the torch succeeded or failed** (FL-6). This eliminates focus breathing during the first seconds of rotation.
- **OPT-2** When recording stops, `focusMode` is restored to `.continuousAutoFocus` alongside exposure and white balance so the next group of guests is focused before the next spin.
- **OPT-3** **Hardware geometric distortion correction:** During `configure()`, if `device.isGeometricDistortionCorrectionSupported` is true, enable `device.isGeometricDistortionCorrectionEnabled = true`—**provided** doing so does not downgrade `activeVideoStabilizationMode`. This reduces vertical edge warping of the circular 360° platform at the bottom of the frame.
- **OPT-4** If enabling geometric distortion correction causes iOS to downgrade stabilization on a given format, stabilization takes priority and distortion correction is left off.

```gherkin
Feature: Focus lock and distortion correction

  Scenario: Focus locks even if the torch is unavailable
    Given the iPhone is too hot to turn on the torch
    When the arm spins and recording starts
    Then focus, exposure, and white balance are locked for the duration of the clip
    And continuous autofocus is restored when recording stops

  Scenario: Distortion correction never downgrades stabilization
    Given the Ultra Wide camera is configured with cinematicExtendedEnhanced
    When geometric distortion correction is evaluated
    Then it is enabled only if cinematicExtendedEnhanced remains active
```

---

## 6. Framing accuracy, diagnostics & startup bounce

### Requirements

- **FRAM-1** **Stabilization crop indicator in Camera settings:** Because `.cinematicExtendedEnhanced` crops ~10% from the sensor edges relative to the unstabilized `AVCaptureVideoPreviewLayer`, Camera settings shows a subtle **stabilized safe-frame guide** (inset ~10% on each edge, toggleable or always-on with low opacity) so the operator frames the 360° platform inside the area that will actually appear in the final video.
- **FRAM-2** **Live camera status badge in Camera settings:** Displays the confirmed native state, for example:
  - `Ultra Wide · 60 fps · Enhanced Stabilization` (green/normal)
  - `Ultra Wide · 60 fps · Standard Stabilization` (amber)
  - `Ultra Wide · 60 fps · Stabilization Off` (red warning)
  Camera settings configures the preview at the event's actual target capture FPS (e.g., 60 fps instead of hardcoded `_previewFps = 30`) so the operator sees the exact stabilization mode and framing that the event will use.
- **FRAM-3** **Startup arm-flex suppression (motion confirm):** Increase `defaultMotionConfirmSeconds` from `0.3 s` to **`0.5 s`** (still adjustable `0.1–1.0 s` in Capture settings) so recording begins after the initial mechanical torque flex of the 360° arm settles.
- **FRAM-4** **Pre-roll trim for zero startup bounce:** Every recording captures an extra **`0.3 s` pre-roll** at the start (`recordingSeconds + 0.3 s`), and `RenderPlan` offsets all `sourceFrames` past those first `0.3 s` of frames (`(0.3 * captureFps).round()`, e.g., 18 frames at 60 fps). The final rendered video length stays unchanged and matches `settings.recordingSeconds`, while guaranteeing any residual arm-start bounce or EIS ramp-in at frame 0 is completely excluded.

```gherkin
Feature: Framing accuracy and diagnostics

  Scenario: Operator sees the active stabilization mode while framing
    When the operator opens Camera settings on an iPhone 18 Pro
    Then the camera configures at the event's capture FPS
    And the status badge shows "Ultra Wide · 60 fps · Enhanced Stabilization"
    And the stabilized safe-frame guide is visible over the preview

  Scenario: Pre-roll frames are trimmed to guarantee zero startup bounce
    Given Capture settings has a total recording length of 8.5 s at 60 fps
    When a spin triggers recording
    Then the native camera records 8.8 s of raw video
    And the renderer discards the first 0.3 s (18 frames)
    And the final video matches the configured 8.5 s segment plan with no startup bounce
```

---

## 7. Changes to draft 2 and v2

| Earlier spec | v3 |
|---|---|
| CS-2: Standard / Wide lens toggle | Removed. Ultra Wide (0.5×) only (UW-1 to UW-4) |
| Camera settings preview at hardcoded 30 fps | Configures at the event's actual capture FPS so stabilization mode and crop match recording (FRAM-2) |
| CAP-9 / `captureFpsFor`: `0.25×` → 120 fps | `0.25×` removed; slowest speed is `0.5×` and Ultra Wide capture caps at 60 fps to guarantee `.cinematicExtendedEnhanced` (STAB-4) |
| FL-7: Lock exposure & WB only when torch lights | Lock focus, exposure, and WB on every recording, even without torch (OPT-1, OPT-2) |
| Default `motionConfirmSeconds = 0.3 s`, no pre-roll trim | Default `0.5 s` confirm + `0.3 s` pre-roll trim in `RenderPlan` for zero startup bounce (FRAM-3, FRAM-4) |
| Stabilization not specified (defaulted to `.off`) | `.cinematicExtendedEnhanced` prioritized with format ranking and live status reporting (STAB-1 to STAB-5) |

---

## 8. Technical notes

- **Swift stabilization helper (`BoothCamera.swift`):**
  ```swift
  private static var preferredStabilizationModes: [AVCaptureVideoStabilizationMode] {
    if #available(iOS 18.0, *) {
      return [.cinematicExtendedEnhanced, .cinematicExtended, .cinematic, .standard]
    }
    return [.cinematicExtended, .cinematic, .standard]
  }
  ```
  Score each candidate `AVCaptureDevice.Format` by:
  1. Highest supported mode in `preferredStabilizationModes` (`format.isVideoStabilizationModeSupported(mode)`).
  2. Exact `1920×1080` preferred over higher-res 16:9 formats **only if** it achieves the same stabilization tier; otherwise pick the smallest 16:9 format (e.g., 2.8K/4K) that unlocks `.cinematicExtendedEnhanced`.
  3. Non-HDR SDR pixel format (`420v` / `420f`, 8-bit) preferred over 10-bit HDR to avoid tone-mapping overhead in `BoothRenderer`.
- **Zoom ceiling on `.builtInDualWideCamera` (`BoothCamera.swift`):**
  Read `device.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue`. Set `maxZoom = min(switchOver - 0.05, ...)` so `videoZoomFactor` stays strictly on the Ultra Wide constituent camera.
- **Verifying `activeVideoStabilizationMode`:**
  Set `connection.preferredVideoStabilizationMode = bestMode` inside `session.beginConfiguration() ... commitConfiguration()` (or right after attaching output, before `startRunning()`). Read `connection.activeVideoStabilizationMode` **after** `session.startRunning()` (and after applying geometric distortion correction) to verify iOS did not silently downgrade it.
- **Renderer downscale (`BoothRenderer.swift`):**
  `BoothRenderer.compose(...)` already scales and center-crops any input resolution to `1080×1920`, so higher-res stabilized capture formats (if needed on iPhone 18 Pro) require no layout changes—only a quick memory/speed check in `FrameCache` since higher-res JPEG caching uses slightly more RAM.
- **Method channel (`BoothNative.configureCamera`):**
  Extend the returned `CameraInfo` map with:
  - `stabilizationMode`: `"cinematicExtendedEnhanced" | "cinematicExtended" | "cinematic" | "standard" | "off"`
  - `captureWidth`, `captureHeight`, `actualFps`
  - `distortionCorrectionEnabled`: `bool`

---

- **Pre-roll trim (`launch_controller.dart` & `render_plan.dart`):**
  Define `const double preRollTrimSeconds = 0.3;` in `render_plan.dart`. Pass `seconds: settings.recordingSeconds + preRollTrimSeconds` to `native.record(...)`, and in `buildRenderPlan(...)` offset frame indices by `preRollFrames = (preRollTrimSeconds * captureFps).round()`, clamping against `(settings.recordingSeconds + preRollTrimSeconds) * captureFps - 1`. In reverse mode, the rewind pass still ends on `preRollFrames` (the first trimmed frame of the video), not frame `0`.

## 9. Out of scope for v3 (deferred to v4)

- **Thermal state warning:** Monitoring `ProcessInfo.processInfo.thermalState` (`.serious` / `.critical`) during long high-brightness events is deferred to v4.

