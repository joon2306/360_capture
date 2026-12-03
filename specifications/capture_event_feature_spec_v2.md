# Feature spec v2: Flash while recording, review after each video, leaving an event without ending it, in-app gallery

App: `booth_camera`, `D:\dev\android` (repo `joon2306/360_capture`)
Builds on: `capture_event_feature_spec.md` (draft 2). Everything there still applies unless this document changes it.
Status: draft, 2026-12-03

## 1. What changes

| # | Change | Replaces or extends |
|---|---|---|
| 1 | The flash (torch) is **always on while recording** and turns off when recording ends. This lights the guests, and tells the operator that recording has finished. | New |
| 2 | After each video is built, the app **opens it in the in-app gallery viewer** for review. **Back** returns to the Launch event screen. | Replaces the 3 s "Saved" screen (LE-8) |
| 3 | The Launch event screen gets a **Back** icon at the top that leaves the screen **without ending the event**. | Extends LE-10 |
| 4 | A **Gallery** button opens an in-app gallery of the event's videos. Tapping a video plays it. | Replaces the **Event videos** list (UP-8), which becomes part of the gallery |

## 2. Flash while recording

### Requirements

- **FL-1** When a recording starts, motion-triggered or **Record now**, the back flash turns on as a continuous light (torch). It stays on for the whole recording length.
- **FL-2** The torch turns off **at the moment recording stops**. Then it gives **two short blinks** (0.15 s on, 0.15 s off, twice) as an unmistakable "done" signal for the operator. The blinks happen after the recording has stopped, so they never appear in the video.
- **FL-3** The torch is never on outside recording and the done blinks: not during settling, armed, processing, review or Camera settings.
- **FL-4** **Flash brightness** is set in a "Flash" section of Capture settings: 10–100%, default **100%**. There is no on/off switch, because the flash is always used. The lowest setting still gives the done signal.
- **FL-5** Camera settings has a **Test flash** button. It turns the torch on at the saved brightness for 2 s, so the operator can check the light on the guests while framing.
- **FL-6** If the torch can't be turned on, the recording still goes ahead without light, and the Launch event screen shows "Flash unavailable – recording without light". Causes include the iPhone being too hot, which iOS limits, low battery, and a lens without a torch. The torch must never stop or delay a recording.
- **FL-7** Exposure is set **after** the torch is on. The camera locks auto-exposure and white balance about 0.2 s after the torch turns on, so the first frames are not over-bright while the camera adjusts. Recording starts once exposure has settled, at most 0.3 s after the trigger. The recording length is unchanged.

### Technical notes

- `AVCaptureDevice.setTorchModeOn(level:)` sets the brightness (FL-4). Check `isTorchAvailable` and catch errors (FL-6).
- **Check on the iPhone 15:** the torch must work while the **ultra-wide** lens records at 120 fps. If the ultra-wide `AVCaptureDevice` has no torch (`hasTorch == false`), switch capture to the **`.builtInDualWideCamera` virtual device**. It has a torch and covers the ultra-wide view at zoom 0.5×. The lens choice and zoom shown in Camera settings stay the same for the operator.
- The torch drains the battery and heats the phone. During long events the booth iPhone should be on power.

```gherkin
Feature: Flash while recording

  Scenario: The flash lights the whole recording
    Given the event "Noel's 70th" is armed
    When the arm spins and recording starts
    Then the back flash turns on
    And it stays on until recording stops 8.5 s later

  Scenario: The flash tells the operator recording is done
    When a recording stops
    Then the flash turns off
    And it blinks twice
    And the blinks are not in the recorded video

  Scenario: The flash is off at all other times
    Given the event is armed and waiting for a spin
    Then the flash is off

  Scenario: Recording without the flash
    Given the iPhone is too hot to turn on the torch
    When the arm spins
    Then the recording still starts
    And the screen shows "Flash unavailable – recording without light"

  Scenario: Checking the light while framing
    When the operator taps "Test flash" in Camera settings
    Then the flash turns on at the saved brightness for 2 seconds
```

## 3. Review after each video

### Requirements

- **PV-1** When a video has been built, the app opens it in the **gallery viewer** (section 5.3), the same screen as tapping it in the gallery. It plays immediately, with sound, on a loop.
- **PV-2** Saving to Photos and uploading to Fotoshare run in the background while the video is reviewed, as before (section 9 of draft 2). The viewer shows their status live.
- **PV-3** While the review is open, **the booth is not armed**: a spin does not start a recording.
- **PV-4** **Back** (the top-left icon or the iOS back swipe) closes the viewer and returns **directly to the Launch event screen**, not to the gallery grid. The Launch event screen then runs the **3 s settling countdown** (LE-3) and re-arms. This gives the operator time to put the phone back on the arm.
- **PV-5** If the video could not be built, the viewer opens on that entry. It shows the thumbnail of the raw clip, the message "Video #N could not be finished – raw clip kept", and **Retry**. Back returns to the Launch event screen in the same way.
- **PV-6** **Delete** in the viewer, during review, removes a bad take:
  - it asks for confirmation;
  - it removes the video from Photos (iOS asks the operator to confirm);
  - it removes it from the upload queue if not yet uploaded;
  - it shows "Deleted. If it was already uploaded, remove it in the Reader app."

  The app does not delete videos from the server.
- **PV-7** The captured count on the Launch event screen counts videos still in the event. A deleted take is subtracted.

```gherkin
Feature: Review after each video

  Background:
    Given the event "Noel's 70th" is launched

  Scenario: The new video opens for review
    When a guest's video has been recorded and built
    Then the gallery viewer opens on that video
    And it plays with sound on a loop
    And its Photos and upload status update while it plays

  Scenario: Back returns to the Launch event screen
    Given a new video is being reviewed
    When the operator taps Back
    Then the Launch event screen opens
    And the 3 second settling countdown starts
    And then the screen shows "Waiting for spin"

  Scenario: No recording while reviewing
    Given a new video is being reviewed
    When the arm spins
    Then no recording starts

  Scenario: Deleting a bad take
    Given video #7 is being reviewed
    When the operator taps Delete and confirms
    Then video #7 is removed from Photos and from the upload queue
    And the captured count goes down by one

  Scenario: A video that could not be built
    When a recording's video could not be built
    Then the viewer shows "Video #N could not be finished – raw clip kept" with Retry
```

## 4. Leaving the Launch event screen without ending the event

### Requirements

- **NAV-1** The Launch event screen has a **Back** icon (←) at the top left. Tapping it returns to the Home screen **without ending the event**. No confirmation is needed. The iOS back swipe does the same.
- **NAV-2** While the operator is away from the Launch event screen, the event is **paused**:
  - motion never starts a recording, and the torch stays off;
  - videos already recording or building finish and are saved as normal;
  - uploads continue;
  - the heartbeat keeps reporting the event as running (`monitoring`), so the PC does not show it as stopped.
- **NAV-3** While an event is paused, the Home screen shows a banner, "Event running: Noel's 70th · 12 videos", with **Resume**. **Launch event** is replaced by **Resume event**.
- **NAV-4** **Resume** reopens the Launch event screen with the same event: same session, same captured count, no pre-flight dialog. It starts with the 3 s settling countdown.
- **NAV-5** While an event is paused, the operator can open Camera settings to reposition the camera, and Capture settings. Any changes apply from the next recording after Resume, with these exceptions:
  - the **event name** is locked while an event is running, so one event's videos never split across two albums or server folders;
  - Capture settings shows "End the event to change its name".
- **NAV-6** The event still ends only through **End event**: a 2 s long press plus confirmation (LE-10), on the Launch event screen.
- **NAV-7** If the app is closed or killed while an event is running, it reopens on the Home screen with the event paused, and Resume is available. The event state is saved on the device.

```gherkin
Feature: Leaving the Launch event screen

  Scenario: Back keeps the event running
    Given the event "Noel's 70th" is launched with 12 videos
    When the operator taps the Back icon on the Launch event screen
    Then the Home screen shows "Event running: Noel's 70th · 12 videos" with Resume
    And the event has not ended

  Scenario: No recording while away from the Launch event screen
    Given the operator is on the Home screen with the event paused
    When the arm spins
    Then no recording starts
    And the flash stays off

  Scenario: Repositioning the camera mid-event
    Given the event is paused
    When the operator changes the zoom in Camera settings
    And taps Resume
    Then recording uses the new zoom
    And the captured count continues from 12

  Scenario: The event name is locked during an event
    Given the event is paused
    When the operator opens Capture settings
    Then the event name cannot be edited
    And the screen shows "End the event to change its name"

  Scenario: The event survives an app restart
    Given the event "Noel's 70th" is running
    When the app is closed and reopened
    Then the Home screen shows the event with Resume
```

## 5. In-app gallery

The gallery replaces the **Event videos** list of draft 2 (UP-8). Everything that list did, such as upload status and Retry, moves into the gallery.

### 5.1 Where the Gallery button is

- **GAL-1** On the **Launch event** screen, in the top bar next to the event name. Opening the gallery from there pauses the event (NAV-2). Back from the gallery grid returns to the Launch event screen, which starts the 3 s settling countdown.
- **GAL-2** On the **Home** screen, replacing the "Event videos" link.

### 5.2 Gallery grid

- **GAL-3** It shows the videos of the **current event**, or of the last event when none is running. Newest first, as a grid of portrait thumbnails: 3 per row on a phone.
- **GAL-4** Each thumbnail shows the video number, the time, the length (for example "0:21") and a small status mark:
  - uploaded ✓;
  - uploading or queued;
  - waiting, with the reason on the viewer;
  - failed or rejected, in red;
  - not in Photos, in amber.
- **GAL-5** A header shows the event name, the count, and an upload summary: "Uploaded 12 · Waiting 1 · Failed 0". An **Event** picker switches to earlier events recorded on this iPhone.
- **GAL-6** Empty state: "No videos yet – spin the arm to record the first one."

### 5.3 Video viewer

- **GAL-7** Full-screen portrait playback of the final video, with its overlay and music, exactly as guests receive it. It shows play/pause, a scrub bar, the elapsed and total time and a mute toggle. Playback **loops**.
- **GAL-8** Swiping left or right moves to the next or previous video of the event, except during review after a recording (PV-4), where Back must lead straight back to the Launch event screen.
- **GAL-9** An info row shows:
  - the video number and the recording time;
  - the Photos status ("In Photos" / "Not in Photos – Retry");
  - the upload status with its reason, and **Retry** when it failed;
  - the file name.
- **GAL-10** Actions: **Retry upload**, **Retry Photos**, **Retry render** (only shown when they apply) and **Delete** (PV-6).
- **GAL-11** **Where the video plays from:**
  - The app deletes its own copy once the video is both in Photos and uploaded (OUT-4). The viewer then plays it **from Photos**.
  - When the video is saved, the app stores the Photos asset's local identifier with the video's record.
  - The viewer uses the app's copy while it exists, and otherwise the Photos asset.
  - If neither exists, for example because it was deleted in the Photos app, the entry shows "This video is no longer in Photos". It offers **Remove from list**.
- **GAL-12** Only videos made by this app are shown, as with uploading. The gallery is not a Photos browser.

```gherkin
Feature: In-app gallery

  Background:
    Given the event "Noel's 70th" has 12 videos

  Scenario: Opening the gallery from the Launch event screen
    Given the Launch event screen is open
    When the operator taps Gallery
    Then the 12 videos are shown newest first with their upload status
    And the event is paused

  Scenario: Back from the gallery re-arms the booth
    Given the gallery was opened from the Launch event screen
    When the operator taps Back
    Then the Launch event screen opens with the 3 second settling countdown

  Scenario: Watching a video
    When the operator taps video #5
    Then video #5 plays full screen with its overlay and music on a loop

  Scenario: Watching a video whose app copy was cleaned up
    Given video #3 is in Photos and uploaded, so the app's own copy was deleted
    When the operator opens video #3
    Then it plays from Photos

  Scenario: Retrying a failed upload from the viewer
    Given video #9 shows "Failed"
    When the operator opens it and taps Retry upload
    Then video #9 is queued for upload again

  Scenario: A video removed from Photos
    Given video #2 was deleted in the Photos app and the app has no copy
    When the operator opens video #2
    Then the viewer shows "This video is no longer in Photos" with Remove from list

  Scenario: Earlier events
    When the operator picks the event "Smith Wedding" in the Event picker
    Then the videos of "Smith Wedding" are shown
```

## 6. Changes to draft 2

| Draft 2 | v2 |
|---|---|
| LE-8: show "Saved #N" for 3 s, then re-arm | Open the video in the viewer. Re-arm, with settling, after Back (PV-1, PV-4) |
| LE-10: End event is the only way out | Back leaves without ending. End event still ends it (NAV-1, NAV-6) |
| UP-8: Event videos list | Replaced by the gallery (section 5) |
| OUT-4: delete the app's copy after Photos save and upload | Unchanged. The viewer plays from Photos instead (GAL-11) |
| Photos permission: Add only | **Full access** is needed to play videos from Photos and to delete takes. The app already asks for read/write access. |
| Launch event states | `Settling → Armed → Recording (torch on) → Processing → Review` (the event is paused here) `→ Settling → Armed …` |

## 7. Technical notes

- **Event lifetime:** today the `LaunchController` lives inside the Launch event screen and is ended when the screen closes. For NAV-1 to NAV-7 it has to move to `AppServices`, so it outlives the screen. It needs a `paused` phase that motion cannot leave. The running event (name, session id, start time, count) is saved in preferences for NAV-7.
- **Torch:** add `torchOn(level)`, `torchOff()` and `blink(times)` to `BoothCamera`. Turn the torch on inside the recording call, before `startRecording`, so a single native call controls the timing.
- **Photos identifier:** `PHAssetCreationRequest.placeholderForCreatedAsset.localIdentifier` is returned by `saveToPhotos`, stored as `photosAssetId` on `VideoItem`, and resolved for playback with `PHImageManager.requestAVAsset(forVideo:)`.
- **Playback:** the `video_player` plugin (AVPlayer) for files. For Photos assets, a native method returns a playable file URL from `requestAVAsset`. Alternatively, a native `AVPlayerLayer` platform view can play both.
- **Delete:** `PHAssetChangeRequest.deleteAssets`. iOS shows its own confirmation, which can't be skipped.
- **Thumbnails:** reuse the `.thumb.jpg` written by the renderer. Keep the thumbnail when the app's video copy is deleted, so the grid never needs Photos to draw.

## 8. Open questions

1. During review, should the booth re-arm on its own after a set time, for example 30 s, in case the operator walks away? v2 as written waits for Back.
2. Should the done signal also include a sound or vibration, for when the operator isn't looking at the flash?
3. Should **Delete** also delete the video from the Fotoshare server? That needs a new authenticated delete call; the Reader already can.
4. How far back should the Event picker go: all events on this iPhone, or only the last 30 days?
