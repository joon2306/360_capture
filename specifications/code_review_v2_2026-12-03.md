# Booth Camera v2 code review – 2026-12-03

Review of the uncommitted v2 code in `D:\dev\android` against `capture_event_feature_spec_v2.md`: flash while recording, review after each video, pausing the event with Back, and the in-app gallery.

**Verdict:** all the v2 features are implemented, but three bugs should be fixed before testing, because a normal recording would hit them:
- almost every finished video breaks in the gallery;
- one spin can start two recordings;
- pausing can leave the camera running.

The wide lens may also fail at 120 fps now that it uses the dual-wide camera for its torch, which needs checking on the iPhone.

| Check | Result |
|---|---|
| `flutter analyze` | No errors or warnings, 14 info notes |
| `flutter test` | 73 of 73 pass, on two full runs. The flaky re-pairing test from the last review is fixed. |
| Committed or built | No. The torch, Photos playback and delete code have not been compiled or run on the iPhone. |

**Status column:**
- **Checked:** I confirmed the problem in the code.
- **Reported:** the review found it and I haven't re-read the code.
- **Risk:** it depends on how the iPhone behaves and has to be tested there.

The code fixes are sketches. Names may differ slightly from the real code.

## What works

- **Torch timing follows the spec:**
  - it goes on before recording starts;
  - exposure and white balance lock after 0.2 s;
  - it goes off when recording stops;
  - the two blinks run only after the clip is saved, so they're never in the video;
  - a torch that fails doesn't stop the recording.
- **The launch controller moved to `AppServices`**, with `review` and `paused` phases. The running event is saved on the device (`active_event.dart`), so it survives a restart.
- **The Photos asset ID is stored** on each video (`photosAssetId`). The viewer uses it to play videos whose app copy was deleted, and the gallery replaces the Event videos list.

## Summary

| # | Severity | Area | Finding | Status |
|---|---|---|---|---|
| 1 | Fix before testing | Gallery | Finished videos break in the gallery once they're uploaded and in Photos | Checked |
| 2 | Fix before testing | Capture | One spin can start two recordings | Checked |
| 3 | Fix before testing | Event pause | Pausing during settling, recording or rendering leaves the booth running | Checked |
| 4 | Important | Camera | The wide lens may fail at 120 fps on the dual-wide camera | Risk, test on iPhone |
| 5 | Important | Gallery | The gallery can crash when opened before a new event's first video | Reported |
| 6 | Important | Photos | Delete can report success while the video is still in Photos | Reported |
| 7 | Minor | Capture | "FLASH ON" shows even when the torch failed | Reported |
| 8 | Minor | Photos | Copies made for Photos playback are never deleted | Reported |

## Fix before testing

### 1. Finished videos break in the gallery once they're uploaded and in Photos

`lib/models/video_item.dart:97` (`rendered`), used in `lib/models/gallery.dart:65` and `:90`, and in `lib/screens/video_viewer_screen.dart:241` · Checked

**Problem:** `rendered` is `finalPath != null`, so it really means "the app still has its own copy". The upload engine deletes that copy once the video is in Photos and uploaded (OUT-4), which is the normal case. From then on the video:
- shows an endless spinner in the viewer, and never reaches Photos playback (GAL-11);
- is marked "Could not be finished" in the grid (`markFor`);
- is skipped by the upload summary, so the header says "Uploaded 0" (`UploadSummary.of`);
- gets the wrong retry buttons in the viewer.

**Fix:** add a `built` getter that stays true after the copy is cleaned up. Use it in the gallery and viewer. Keep `rendered` only where a local file is really needed, such as uploading.

```dart
/// The render succeeded, even if the app's own copy was cleaned up later.
bool get built =>
    !renderFailed &&
    (finalPath != null || savedToGallery || photosAssetId != null);
```

```dart
// gallery.dart
if (!item.built) continue;                                  // UploadSummary.of
if (item.renderFailed || !item.built) return MarkKind.notFinished; // markFor

// video_viewer_screen.dart
if (!item.built && !item.renderFailed) { /* still building */ }
```

### 2. One spin can start two recordings

`lib/services/launch_controller.dart:251` · `_record` · Checked

**Problem:** `_record` awaits `store.saveActiveEvent` before it sets `_phase = LaunchPhase.recording`. During that write the phase is still `armed`, so a second spin or a **Record now** tap starts a second recording. The native side answers "busy", a video number is used up, a false error shows, and the booth can go back to armed while the first recording is still running. The previous code switched phase first, so this is a regression.

**Fix:** switch to recording synchronously, before any await, and refuse to start unless armed.

```dart
Future<void> _record() async {
  final event = _event;
  if (_disposed || event == null || _phase != LaunchPhase.armed) return;
  _phase = LaunchPhase.recording;
  notifyListeners();

  final number = event.lastNumber + 1;
  _event = event.copyWith(lastNumber: number);
  try {
    await store.saveActiveEvent(_event);
  } on Object {
    // Not fatal: the queue entry also keeps the number.
  }
  ...
}
```

### 3. Pausing during settling, recording or rendering leaves the booth running

`lib/services/launch_controller.dart:120`, `:198`, `:309`, `:325` · `_pauseNow`, `_end`, `_beginSettle`, `resume` · Checked (late phase change)

**Problem:** `_pauseNow` and `_end` set the phase only **after** awaiting the motion cancel and `stopCamera()`. That causes three faults:

| When | What happens |
|---|---|
| Back pressed during the first ~0.5 s of settling | The camera finishes starting after `stopCamera` ran. The check at line 198 still sees `settling`, so motion is subscribed and the countdown starts. 3 s later the booth arms itself while Home shows "paused", and the camera stays on. |
| Back or Gallery pressed during a recording or render | The pause-request branches (lines 309 and 325) only set `_phase = paused`. The camera, the motion stream and the timer keep running, possibly for hours. That drains the battery and breaks NAV-2. |
| Back, then Resume straight away | `resume()` runs while the phase is still `armed` and does nothing. Then the old pause finishes and sets `paused`. The reopened screen is stuck on Paused. |

**Fix:** mark the phase first, always pause through one routine, check the phase again after the camera starts, and have `resume()` wait for any pause still in progress. Do the same in `_end`.

```dart
Future<void>? _pausing;

Future<void> _pauseNow() => _pausing ??= () async {
  _phase = LaunchPhase.paused;       // before any await
  _timer?.cancel();
  _timer = null;
  notifyListeners();
  await _motion?.cancel();
  _motion = null;
  await _stopCamera();
}().whenComplete(() => _pausing = null);

// _beginSettle, after configureCamera returns:
if (_phase != LaunchPhase.settling) {
  await _stopCamera();
  return;
}

// _record and _afterWithoutVideo, when a pause was requested:
await _pauseNow();                   // was: _phase = LaunchPhase.paused;

// resume():
await _pausing;
if (_phase == LaunchPhase.paused) await _beginSettle();
```

## Important

### 4. The wide lens may fail at 120 fps on the dual-wide camera

`ios/Runner/BoothCamera.swift:61` · `configure` · Risk, test on iPhone

**Problem:** the ultra-wide camera usually has no torch, so "Wide angle" now uses the `.builtInDualWideCamera` virtual device to get one. Virtual multi-camera devices often lack the 1080p high-frame-rate formats that slow-mo needs. If the iPhone 15's dual-wide camera has no 1080p 120 fps format, `applyFormat` throws "no format", the camera can't start on Wide angle, and every recording fails.

**Fix:** use the dual-wide camera only if it has a format at the needed frame rate. Otherwise use the ultra-wide camera without flash, which the spec allows (FL-6), and the app shows "Flash unavailable".

```swift
if lens == "wide" {
  if let dualWide, Self.supports(dualWide, fps: fps) {
    device = dualWide                 // torch available
  } else if let ultraWide {
    device = ultraWide                // no torch: FL-6
  } else if let standard {
    device = standard
  } else {
    throw CameraError.noCamera
  }
}

static func supports(_ device: AVCaptureDevice, fps: Int) -> Bool {
  device.formats.contains { format in
    let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
    return size.width >= 1920 && format.videoSupportedFrameRateRanges
      .contains { $0.maxFrameRate >= Double(fps) }
  }
}
```

**Test on the iPhone:** record on Wide angle with the default settings (0.25×, 120 fps) and check both the flash and the slow-mo.

### 5. The gallery can crash when opened before a new event's first video

`lib/screens/gallery_screen.dart:142` · Reported

**Problem:** opening the gallery from Launch event passes the running event's id as the selected event. The event picker is built from the videos already in the queue, so a new event with no videos isn't in it. When earlier events exist, the dropdown gets a selected value that isn't one of its items. That's an assertion error and a red screen in debug, and an empty selection in release.

**Fix:** only select it when it's listed, or add the running event to the list.

```dart
initialValue: events.any((e) => e.id == selected) ? selected : null,
```

### 6. Delete can report success while the video is still in Photos

`ios/Runner/BoothPhotos.swift:46` · `delete`, `playbackPath` · Reported

**Problem:** when `fetchAsset` returns nil, `delete` treats the video as already gone and replies true. But it also returns nil when Photos access is denied, or hasn't been asked for in this run. The app then removes the queue entry and the files while the video stays in the Photos album. `playbackPath` has the same gap and wrongly shows "This video is no longer in Photos".

**Fix:** check Photos access first, and reply with an error when access isn't granted. The Dart side then shows "Allow full Photos access to delete or play this video".

```swift
let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
guard status == .authorized else {
  completion(.failure(PhotosError.noAccess))
  return
}
```

## Minor

### 7. "FLASH ON" shows even when the torch failed

`lib/screens/launch_event_screen.dart:269` · Reported

**Problem:** the "FLASH ON" label shows for the whole recording, because the torch result arrives only with the finished clip. When the torch failed, the operator sees "FLASH ON" with no light, and "Flash unavailable" only afterwards.

**Fix:** have the native side report whether the torch lit when recording starts, for example with an event on the motion or camera channel, and show the label only then. Otherwise show a neutral "Recording" label.

### 8. Copies made for Photos playback are never deleted

`ios/Runner/BoothPhotos.swift:83` · `exportPlayable` · Reported

**Problem:** when Photos can't hand over a plain file, `exportPlayable` writes a full-quality mp4 to `Documents/booth/playback`. Nothing deletes these copies, not on Delete and not when the event ends. They also go into the iPhone backup.

**Fix:** export to the Caches folder, which isn't backed up and which iOS can clear. Delete the copy in `delete(localIdentifier:)` and when the event ends.

```swift
let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
let folder = caches.appendingPathComponent("playback", isDirectory: true)
```
