# Booth Camera code review – 2026-12-03

Review of `D:\dev\android` against `capture_event_feature_spec.md` (draft 2).

**Verdict:** the app is well structured and covers the spec, but it needs eight fixes before its first event. The upload queue, file storage and the start of an event have bugs that could stop the booth mid-event or strand videos on the phone. One renderer call may make every video fail on the iPhone, so test it there first.

| Check | Result |
|---|---|
| `flutter analyze` | No errors or warnings, 13 info notes (deprecation and style) |
| `flutter test` | 42 of 42 pass |
| Native iPhone (Swift) code | Not compiled or run: that needs macOS |

**Status column:**
- **Checked:** I confirmed the problem in the code.
- **Reported:** the review found it and I haven't re-read the code.

The code fixes are sketches. Names may differ slightly from the real code.

## Summary

| # | Severity | Area | Finding | Status |
|---|---|---|---|---|
| 1 | Fix before an event | Upload queue | Overlapping queue saves can stop the booth | Checked |
| 2 | Fix before an event | Renderer | Frame JPEGs may come back empty, so every render fails | Probable, test on iPhone |
| 3 | Fix before an event | Upload queue | Saved file paths break after an app update | Reported |
| 4 | Fix before an event | Capture | The first spin after the countdown can be missed | Checked |
| 5 | Fix before an event | Capture | The operator can be stuck on "Checking Fotoshare…" | Reported |
| 6 | Fix soon | Upload queue | A video can stay on "Uploading" with no retry | Reported |
| 7 | Fix soon | Upload queue | Retrying from Event videos can undo upload progress | Reported |
| 8 | Fix soon | Upload queue | Pairing again does not resume "Not paired" videos | Reported |
| 9 | Minor | Renderer | Rewind asks for one frame past the end | Checked |
| 10 | Minor | Renderer | The rewind repeats a frame at each speed change | Reported |
| 11 | Minor | Upload queue | Failed checksum restarts never retry automatically | Reported |
| 12 | Minor | Build | The build workflow defaults to signed builds | Checked |

## Fix before an event

### 1. Overlapping queue saves can stop the booth

`lib/services/app_store.dart:139` · `saveQueue` · Checked

**Problem:** every save writes the same `queue.json.tmp` and then renames it. When a video finishes while another is uploading, the launch screen and the uploader save at the same moment. One rename fails, the error escapes `_record`, and the screen stays on "Building video…". No more spins are recorded.

**Fix:** run saves one at a time through a single chained Future. Also make sure `_record` always returns to Armed, even if saving the queue fails.

```dart
Future<void> _lastWrite = Future.value();

Future<void> saveQueue(List<VideoItem> items) {
  final json = jsonEncode([for (final i in items) i.toJson()]);
  final write = _lastWrite.then((_) => _write(json));
  _lastWrite = write.catchError((_) {});
  return write;
}
```

### 2. Frame JPEGs may come back empty, so every render fails

`ios/Runner/BoothRenderer.swift` · `FrameCache.jpeg` · Probable, test on iPhone

**Problem:** frames are encoded with `UIImage(ciImage:).jpegData(…)`. A UIImage made from a CIImage has no bitmap behind it, and `jpegData` often returns nil for it. If it does on the booth iPhone, every video ends with "frame encoding failed – raw clip kept".

**Fix:** encode through one shared Core Image context. It always produces data, and it is faster.

```swift
private static let context = CIContext()

private static func jpeg(_ image: CIImage) throws -> Data {
  let quality = kCGImageDestinationLossyCompressionQuality
    as CIImageRepresentationOption
  guard let data = context.jpegRepresentation(
      of: image,
      colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
      options: [quality: 0.85]) else {
    throw BoothRenderer.RenderError.writeFailed("frame encoding failed")
  }
  return data
}
```

### 3. Saved file paths break after an app update

`lib/services/app_store.dart:91` · `rawPath`, `finalPath`, `overlayPath`, `musicPath` · Reported

**Problem:** full file paths are stored in `queue.json` and the settings. iOS moves the app's folder when the app is updated or reinstalled, which happens with every AltStore build. Queued videos then retry forever as "Waiting for network", and renders lose their overlay and music.

**Fix:** store paths relative to `AppStore.root` and rebuild them when loading. For data saved by the current build, keep the part of the path after the app folder.

```dart
String toStored(String path) => p.relative(path, from: root.path);

String resolve(String stored) {
  if (!p.isAbsolute(stored)) return p.join(root.path, stored);
  // Old data: keep what follows the app folder name.
  final name = p.basename(root.path);
  final i = stored.lastIndexOf('/$name/');
  return i < 0
      ? stored
      : p.join(root.path, stored.substring(i + name.length + 2));
}
```

### 4. The first spin after the countdown can be missed

`lib/services/launch_controller.dart:132` · `_onSample` · Checked

**Problem:** motion samples reach the trigger during the 3 s countdown. If the arm is already turning, that spin uses up the trigger, so the app waits for 1 s of stillness before it will record. The guest's spin is lost. `MotionTrigger.reset()` exists but is never called.

**Fix:** ignore samples while settling, and reset the trigger when the app becomes Armed.

```dart
void _onSample(MotionSample sample) {
  if (_phase == LaunchPhase.settling) return;
  ...
}

// where the countdown ends:
_trigger.reset();
_enter(LaunchPhase.armed);
```

### 5. The operator can be stuck on "Checking Fotoshare…"

`lib/screens/launch_event_screen.dart:54` · `_preflight` · Reported

**Problem:** the pre-flight check waits for the server search with no time limit, and `PopScope(canPop: false)` blocks Back. If the server isn't on the network and the search never answers, the only way out is to kill the app.

**Fix:** give the search a time limit, and let the operator leave while the check is running.

```dart
final found = await native
    .discoverServer(serverId)
    .timeout(const Duration(seconds: 8), onTimeout: () => null);

PopScope(canPop: _phase == Phase.checking, ...)
```

## Fix soon

### 6. A video can stay on "Uploading" with no retry

`lib/services/upload_engine.dart:165` · `drain` · Reported

**Problem:** the upload loop catches only `Exception`. A `TypeError` from an unexpected server reply escapes it, and the video stays on "Uploading". No retry is scheduled until the network changes or a new video arrives.

**Fix:** catch everything and treat unknown errors as temporary, so a retry is scheduled.

```dart
} on Object catch (error) {   // was: on Exception
  await _setStatus(item, UploadStatus.queued, reason: '$error');
  _scheduleRetry(item);
}
```

### 7. Retrying from Event videos can undo upload progress

`lib/screens/event_videos_screen.dart:46` · `_retryGallery`, `_retryRender` · Reported

**Problem:** retry writes back a copy of the video record taken when the button was tapped. If the upload changed in the meantime, a finished upload is reset and sent again. In the other order, the app's own copy of the video is never deleted, so storage slowly fills.

**Fix:** add an engine method that changes only the gallery and render fields on the current record, then runs the local-copy cleanup.

```dart
await uploads.patch(item.mediaId, (current) =>
    current.copyWith(galleryState: GalleryState.saved));
// patch() uses _replace() and then _deleteLocalCopyIfDone()
```

### 8. Pairing again does not resume "Not paired" videos

`lib/services/upload_engine.dart:87` · `setPairing` · Reported

**Problem:** after a 401 a video becomes "Not paired", which the queue no longer picks up. When the operator scans the pairing QR again as the app asks, nothing uploads until each video is retried by hand.

**Fix:** when a new pairing is set, move every "Not paired" video back to Queued before draining.

```dart
if (pairing != null) {
  for (final item in _items.where(
      (i) => i.status == UploadStatus.notPaired)) {
    await _setStatus(item, UploadStatus.queued);
  }
}
await drain();
```

## Minor

### 9. Rewind asks for one frame past the end

`lib/models/render_plan.dart:74` · Checked

**Problem:** the rewind starts at `indexAt(recordingSeconds)`, which is frame 1020 of a 1020-frame clip (0–1019). The renderer already shows the last frame instead, so nothing breaks. The test "every frame index stays inside the recording" allows 1020 and hides it.

**Fix:** start the rewind on the last real frame, and use an exclusive upper bound in the test.

```dart
var sourceEnd = settings.recordingSeconds - 1 / captureFps;
```

### 10. The rewind repeats a frame at each speed change

`lib/models/render_plan.dart:70` · Reported

**Problem:** each rewind segment samples both its end and its start, and the next segment starts on that same frame. With the default settings, the frames at 5.0 s and 3.0 s each show twice, a small hitch at 14.5 s and 15.5 s.

**Fix:** leave out each segment's start frame, except in the last segment, so the video still ends on frame 0.

```dart
final isLast = segment == settings.segments.first;
final step = isLast && count > 1 ? k / (count - 1) : k / count;
frames.add(indexAt(sourceEnd - segment.seconds * step));
```

### 11. Failed checksum restarts never retry automatically

`lib/services/fotoshare_api.dart:172` · Reported

**Problem:** after three checksum mismatches the error is labelled temporary, but the video becomes "Failed", which the retry timer ignores. It waits for a manual Retry.

**Fix:** decide on one behaviour. Either mark it final, so the operator retries, or keep it Queued so the normal backoff applies.

### 12. The build workflow defaults to signed builds

`.github/workflows/ios-adhoc.yml` · Checked

**Problem:** "Sign" defaults to on, and tag builds always sign. You install unsigned builds with AltStore and have no signing secrets, so a default manual run or an `ios-v*` tag fails. The header comment also has a garbled path, `D:\devotoshare\…`, and says "Copied from the Booth Camera workflow" instead of the Saver workflow.

**Fix:** default `sign` to false, and make tag builds unsigned unless the secrets exist. Fix the comment to point at `D:/dev/fotoshare/ios_saver_install.md`.

```yaml
SIGN: ${{ github.event_name == 'workflow_dispatch' && inputs.sign }}
```
