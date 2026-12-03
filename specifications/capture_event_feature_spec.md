# Feature spec: Booth Camera – event capture with speed effects, motion start, overlay, music and Fotoshare upload

App: `booth_camera` (Flutter UI with native iOS capture and processing), `D:\dev\android`
Target device: the booth iPhone (iPhone 15, iOS 26) mounted on the 360 spinning arm, using the back camera (wide angle by default)
Goal: **replace LumaBooth** on the booth iPhone
Status: draft 2, 2026-12-03

## 1. Goal

Turn the existing camera-preview app into a self-running 360 booth recorder that replaces LumaBooth.

1. Before the event, the operator connects the app to the **Fotoshare server** by scanning the pairing QR code, the same way as the Fotoshare Saver.
2. The operator positions the back camera in **Camera settings**.
3. The operator sets up the event in **Capture settings**: event name, speed effects, reverse, overlay PNG and MP3.
4. The operator taps **Launch event**.
5. From then on, each time the arm starts spinning the app:
   - records a clip;
   - builds the final video with the chosen speed effects, the overlay on top and the MP3 as the soundtrack;
   - saves it to the **iPhone gallery** and **sends it to the Fotoshare server**;
   - gets ready for the next spin.

By default the final video has the same structure and timing as the reference template
`photobooth/video_template/video_template.mp4`: normal, slow-mo, a rapid boomerang and a slow rewind, 21.4 s long.

## 2. What exists today

- `lib/main.dart` has a **Home screen** with one button, **Camera settings**.
- **Camera settings** opens the back camera with a live preview and a rule-of-thirds grid. It offers Wide angle and Standard lens choices and a zoom slider. It does not save the choice: the camera is released and the choice is lost when the screen closes.
- Only the Android platform folder exists. The iOS platform must be added (`flutter create --platforms=ios .`). The iOS app is built and installed the same way as Fotoshare (section 10.4).
- Dependencies: `camera ^0.11.2+1` only. Recording itself moves to native iOS code (section 10.1). The Flutter `camera` plugin may stay for the Android build only.

## 3. Home screen

The Home screen shows these buttons, in this order:

| Button | Opens | Enabled when |
|---|---|---|
| **Camera settings** | Live back-camera view for positioning (section 4) | Always |
| **Capture settings** | Event, effects, overlay, music and Fotoshare server settings (section 5) | Always |
| **Launch event** | Armed capture screen (section 7) | Capture settings have been saved with an event name |

It also shows a summary card for the saved setup:
- event name;
- final video length;
- overlay and MP3 file names;
- lens (Wide or Standard);
- **Fotoshare server status:** "Connected", "Not connected" or "Server not found".

When no capture settings have been saved, the card says "Set up capture settings to launch an event" and **Launch event** is disabled.

A secondary link, **Event videos**, lists the videos made by this app with their upload status (section 9.4).

## 4. Camera settings: position the back camera

Purpose: let the operator see exactly what the back camera sees, guests included, and aim the phone on the arm before launching.

Requirements:

- **CS-1** It shows a full-height live preview from the **back camera**, with the rule-of-thirds grid (kept from today).
- **CS-2** The lens choice is Wide angle or Standard, plus the zoom slider (kept from today). **Wide angle is the default** when the device has an ultra-wide lens.
- **CS-3** The preview is cropped to the **9:16 portrait frame of the final video**, so the operator sees exactly what will be recorded.
- **CS-4** An optional **Show overlay** toggle draws the saved overlay PNG on the preview. This lets the operator check that faces will not sit under the event title or the frame artwork.
- **CS-5** **Done** saves the lens and zoom. Recording uses them after **Launch event**, so what was framed here is what gets recorded.
- **CS-6** While this screen is open, motion never starts a recording. Moving the phone by hand to aim it is safe.
- **CS-7** The screen stays awake while it is open.
- **CS-8** The preview uses the same native camera session as recording (section 10.1), so the field of view in the preview matches the recording exactly.

```gherkin
Feature: Camera settings

  Scenario: Operator frames the guests with the wide back camera
    Given the device has an ultra-wide back lens
    When the operator opens Camera settings
    Then the live back-camera preview is shown in a 9:16 frame
    And "Wide angle" is selected

  Scenario: Framing is kept for the event
    Given the operator selected "Standard" and zoom 1.4 in Camera settings
    When the operator taps Done
    And later taps Launch event
    Then recording uses the Standard lens at zoom 1.4

  Scenario: Checking the overlay against the guests
    Given an overlay PNG is attached in Capture settings
    When the operator turns on "Show overlay" in Camera settings
    Then the overlay is drawn on top of the live preview

  Scenario: Handling the phone does not start a recording
    Given Camera settings is open
    When the phone is rotated by hand
    Then no recording starts
```

## 5. Capture settings

A form with the sections below. **Save** stores everything on the device so it survives an app restart. **Reset to template default** restores the effects to section 6. It leaves the event name, the overlay, the music and the server connection unchanged.

### 5.1 Event

- **CAP-1** **Event name** is required: 1–100 characters, trimmed. This matches the Fotoshare Saver's limit. **Save** is disabled while it is empty.
- **CAP-2** The event name is used:
  - in the final video's file name and its Photos album (section 9.2);
  - as the **Fotoshare event**, so videos land in `D:\360booth\album\<event name>` on the server PC. The server already makes any name safe as a folder name.
  - on the Launch event screen.
- **CAP-3** The event name is **not** drawn on the video by the app. Any text on the video comes from the overlay PNG.

### 5.2 Recording

- **CAP-4** **Recording length** shows the total real-time capture length. It is the sum of the segment lengths in 5.3, read-only (default **8.5 s**).
- **CAP-5** **Lens** shows the lens and zoom saved in Camera settings, read-only, with a link that opens Camera settings.

### 5.3 Speed effects (the timeline)

The recording is split into consecutive **segments**. Each segment has:

| Field | Values | Notes |
|---|---|---|
| Length | 0.5–10 s of real time, 0.1 s steps | Part of the recording this segment covers |
| Speed | **Slow-mo** 0.5× or 0.25× · **Normal** 1× · **Rapid** 1.5×, 2×, 3× or 4× | "How rapid" is chosen here |
| Rewind speed | Same choices | Only used when Reverse is on (5.4) |

- **CAP-6** Up to 6 segments. Segments can be added, removed and reordered, and there is always at least one.
- **CAP-7** Each segment shows its resulting length in the final video, for example "2.0 s at 0.25× → 8.0 s".
- **CAP-8** A live summary shows the **final video length** and a coloured timeline bar (slow, normal, rapid, reverse).
- **CAP-9** The capture frame rate follows from the slowest speed used: 0.25× records at 120 fps, 0.5× at 60 fps, and otherwise 30 fps. The app picks the matching high-frame-rate camera format natively, as LumaBooth does (section 10.2).

### 5.4 Reverse

- **CAP-10** **Reverse (rewind)** toggle, on by default. When it is on, after the forward pass the video plays the whole recording backwards to its first frame. It goes through the segments in reverse order, each at its own **Rewind speed**.
- **CAP-11** With Reverse on, the last frame of the final video is the first frame of the recording, so the video loops without a visible jump.
- **CAP-12** With Reverse off, rewind speeds are hidden and the video ends after the forward pass.

### 5.5 Overlay

- **CAP-13** **Attach overlay** picks a PNG from Files or Photos. Overlays are the transparent frames designed in `new_gen_photobooth/output/...`.
- **CAP-14** It must be a PNG with transparency. 1080×1920 is recommended. Any 9:16 PNG is accepted and scaled to the video size. A PNG that is not 9:16 is rejected with "Overlay must be portrait 9:16 (1080 × 1920 recommended)".
- **CAP-15** The app copies the file into its own storage, so the original can be moved or deleted afterwards.
- **CAP-16** It shows a thumbnail of the overlay on a dark background, because white text is invisible on white. There are **Replace** and **Remove** buttons.
- **CAP-17** The overlay is optional. Without one, the video has no frame.

### 5.6 Music

- **CAP-18** **Attach MP3** picks an audio file from Files (MP3 required, M4A and WAV also accepted) and copies it into app storage.
- **CAP-19** **Start at** sets the point in the song where the soundtrack begins (mm:ss, default 0:00). A **Preview** button plays the song from that point for the length of the final video.
- **CAP-20** **Volume** 0–100%, default 75% (same as the template script's 0.75 gain).
- **CAP-21** **Fade out** toggle, default on: the music fades out over the last 1.0 s.
- **CAP-22** If the song from **Start at** to its end is shorter than the final video, the app warns: "Song ends before the video – choose an earlier start". The rest of the video is silent.
- **CAP-23** Music is optional. Without it the final video is silent. Camera audio is never recorded.

### 5.7 Fotoshare server

Pairing works exactly as in the Fotoshare Saver, against the same server (Fotoshare 0.4.0 or later).

- **CAP-24** **Connect to Fotoshare** opens the QR scanner. The operator scans the pairing QR code shown at `http://127.0.0.1:8080/pair` on the booth PC.
- **CAP-25** The app sends `POST /api/pair` with `deviceName` (default "Booth Camera iPhone", editable) and the QR's `pairingToken`. It checks that the `serverId` returned matches the QR, then stores the server address, `serverId` and `deviceToken` in the iOS Keychain.
- **CAP-26** When connected, it shows the server address, "Connected", and a **Test connection** button that calls the health endpoint and shows the server version and free disk space. A **Disconnect** button removes the stored pairing.
- **CAP-27** When the PC's IP address changes, for example after the hotspot restarts, the app finds the server again by mDNS (`_fotoshare._tcp`) using the stored `serverId`, like the Saver. If it cannot find the server, it asks the operator to scan the pairing QR again.
- **CAP-28** The connection is optional. Without it, videos are saved to the iPhone gallery only.

```gherkin
Feature: Capture settings

  Scenario: Defaults match the video template
    Given capture settings have never been saved
    When the operator opens Capture settings
    Then the segments are "3.0 s Normal 1× / rewind 0.5×", "2.0 s Slow-mo 0.25× / rewind 2×" and "3.5 s Rapid 2× / rewind 2×"
    And Reverse is on
    And the recording length is 8.5 s
    And the final video length is 21.5 s

  Scenario: Event name is required
    Given the event name is empty
    Then Save is disabled

  Scenario: Choosing how rapid
    Given the third segment is 3.5 s at Rapid 2×
    When the operator changes its speed to Rapid 4×
    Then that segment shows "3.5 s at 4× → 0.9 s"
    And the final video length updates

  Scenario: Turning reverse off
    When the operator turns Reverse off
    Then rewind speeds are hidden
    And the final video length is 12.75 s with the default segments

  Scenario: Attaching an overlay
    When the operator attaches a 1080x1920 transparent PNG
    Then its thumbnail is shown on a dark background

  Scenario: Rejecting a landscape overlay
    When the operator attaches a 1920x1080 PNG
    Then the overlay is rejected with "Overlay must be portrait 9:16 (1080 × 1920 recommended)"

  Scenario: Song too short for the video
    Given the final video is 21.5 s
    And the attached MP3 is 3:00 long
    When the operator sets Start at to 2:50
    Then the warning "Song ends before the video – choose an earlier start" is shown

  Scenario: Connecting to the Fotoshare server with the pairing QR code
    Given the Fotoshare server is running on the booth PC
    When the operator taps "Connect to Fotoshare" and scans the QR code on the PC's pairing page
    Then the app shows "Connected" with the server address
    And the PC's pairing page lists "Booth Camera iPhone" as a paired device

  Scenario: Server found again after its address changed
    Given the app is paired with the server
    And the PC's IP address on the booth Wi-Fi has changed
    When the app needs the server
    Then it finds the server on the network automatically

  Scenario: Settings survive a restart
    Given the operator saved capture settings for event "Noel's 70th"
    When the app is closed and reopened
    Then the Home screen shows event "Noel's 70th" and Launch event is enabled
```

## 6. Default settings (from the video template)

These come from a frame-by-frame analysis of `video_template.mp4`: 576×1024, 30 fps, 21.37 s.

| Segment | Recording part | Speed | Rewind speed |
|---|---|---|---|
| A | 0.0–3.0 s (3.0 s) | Normal 1× | Slow-mo 0.5× |
| B | 3.0–5.0 s (2.0 s) | Slow-mo 0.25× | Rapid 2× |
| C | 5.0–8.5 s (3.5 s) | Rapid 2× | Rapid 2× |

Reverse: on. The final video is played in this order:

| # | Final video time | Plays | Effect |
|---|---|---|---|
| 1 | 0.00–3.00 s | A forward 1× | Normal |
| 2 | 3.00–11.00 s | B forward 0.25× | Slow-mo |
| 3 | 11.00–12.75 s | C forward 2× | Rapid |
| 4 | 12.75–14.50 s | C backward 2× | Rapid rewind (boomerang) |
| 5 | 14.50–15.50 s | B backward 2× | Rapid rewind |
| 6 | 15.50–21.50 s | A backward 0.5× | Slow-mo rewind, ends on the first frame |

Recording: 8.5 s at 120 fps. Final video: 21.5 s, which matches the template's 21.37 s to within 0.15 s.
Speed changes are instant cuts, with no gradual easing, the same as in the template.

## 7. Launch event: motion-triggered capture

### 7.1 States

```
Settling  →  Armed  →  Recording  →  Processing  →  Saved  →  Armed …
   3 s       waiting    recording       building      shown
             for spin   length          final video   3 s
```

- **LE-1** **Launch event** opens a full-screen capture screen showing:
  - a live preview;
  - the event name;
  - the current state, in large text;
  - the number of videos captured this session;
  - the upload status: "Uploaded 12 · Waiting 1 · Failed 0", or "Not connected to Fotoshare".
- **LE-2** **Pre-flight check:** before settling, the app checks the server connection when it is paired.
  - **Paired but the server can't be reached:** it shows "Fotoshare server not reachable – videos will be saved on the iPhone and sent when the server is back" with **Continue** and **Cancel**.
  - **Not paired:** it shows "Not connected to Fotoshare – videos will only be saved on the iPhone" with **Continue** and **Connect now**.
- **LE-3** **Settling (3 s countdown):** the operator puts the phone down and steps back. Motion is ignored.
- **LE-4** **Armed:** the app watches the gyroscope. The preview shows "Waiting for spin".
- **LE-5** **Motion start:** recording starts when the rotation rate stays above the **start threshold** for the **confirm time**:

  | Setting | Default | Range |
  |---|---|---|
  | Start threshold (rotation rate) | 0.6 rad/s (about 35°/s) | 0.2–2.0 rad/s, shown as a Low/Medium/High sensitivity slider |
  | Confirm time | 0.3 s | 0.1–1.0 s |

  These settings go in a "Motion start" section of Capture settings. Short knocks and bumps are shorter than the confirm time and do not start a recording.
- **LE-6** **Recording** lasts exactly the recording length (8.5 s by default), with a progress ring and a red indicator. It stops by time, not by motion.
- **LE-7** **Processing** builds the final video (section 8). Motion is ignored. Target: under 30 s on an iPhone 15 for the default settings.
- **LE-8** **Saved:** the video is saved to the gallery and added to the upload queue (section 9). The screen shows a thumbnail and "Saved #N" for 3 s, then returns to **Armed**.
  - Uploading runs in the background. It never blocks the next recording.
  - The arm must have dropped below the start threshold for at least 1 s before the app re-arms, so one long spin does not record twice in a row.
- **LE-9** **Manual start:** a large **Record now** button starts a recording without motion, as a fallback.
- **LE-10** **Exit:** leaving the event needs a long press (2 s) on **End event** followed by a confirmation. A brushed tap must not stop the booth. After the event ends, the upload queue keeps going while the app is open.
- **LE-11** The screen stays awake, and the app keeps the camera open for the whole event.
- **LE-12** If processing fails, the raw recording is kept (section 9.3). The screen shows "Video #N could not be finished – raw clip kept" and returns to Armed.

```gherkin
Feature: Launch event

  Scenario: Spinning the arm starts a recording
    Given the operator launched event "Noel's 70th"
    And the 3 second settling countdown has finished
    When the phone rotates faster than 0.6 rad/s for 0.3 s
    Then recording starts
    And it stops after 8.5 s

  Scenario: Motion during settling is ignored
    Given the operator just tapped Launch event
    When the phone moves during the 3 second countdown
    Then no recording starts

  Scenario: A knock does not start a recording
    Given the event is armed
    When the phone is bumped for 0.1 s
    Then no recording starts

  Scenario: The booth is ready again after each video
    Given a recording has finished
    When the final video has been saved
    And the arm has slowed below the start threshold for 1 s
    Then the screen returns to "Waiting for spin"
    And the captured count goes up by one

  Scenario: The next guest does not wait for the upload
    Given video #4 is still uploading
    When the arm spins again
    Then video #5 is recorded straight away

  Scenario: Motion is ignored while processing
    Given the app is processing a video
    When the arm spins again
    Then no new recording starts until processing has finished

  Scenario: Launching without the server
    Given the app is paired but the Fotoshare server is not reachable
    When the operator taps Launch event
    Then the app warns that videos will be sent when the server is back
    And the operator can continue

  Scenario: Ending the event needs a long press
    When the operator taps End event briefly
    Then the event keeps running
```

## 8. Final video

Pipeline for each recording, all native (section 10.1):

1. **Record** from the saved lens and zoom: portrait, 1080×1920, HEVC or H.264, at the capture frame rate (CAP-9). No audio.
2. **Re-time:** build the forward pass, then the rewind pass if Reverse is on, from the segments (section 6 shows the default). The output is a constant **30 fps**:
   - **Slow-mo** uses every captured frame. Example: 0.25× at 120 fps capture.
   - **Normal** uses every 4th frame at 120 fps capture.
   - **Rapid** skips frames to match the speed, for example every 8th frame for 2×.
   - **Reverse** uses the same frames in reverse order.
3. **Overlay:** draw the PNG over every frame, scaled to 1080×1920 with alpha blending.
4. **Music:** take the MP3 from **Start at**, cut it to the final video length, apply the volume and the fade-out, and mux it as AAC 192 kb/s.
5. **Encode:** MP4, H.264 High, 1080×1920, 30 fps, about 10 Mb/s. The result must match the template's look: footage under the overlay, music from the first frame.

```gherkin
Feature: Final video

  Scenario: Default settings produce a template-style video
    Given default capture settings with an overlay and an MP3 starting at 0:50
    When a recording finishes
    Then the final video is 1080x1920, 30 fps, about 21.5 s long
    And it plays normal, slow-mo, rapid, rapid rewind and slow-mo rewind in the order of section 6
    And the overlay is visible on every frame
    And the music starts at the song's 0:50 and fades out over the last second

  Scenario: The video loops without a jump
    Given Reverse is on
    Then the last frame of the final video matches the first frame

  Scenario: No overlay and no music
    Given no overlay and no MP3 are attached
    Then the final video has the speed effects only, with no frame and no sound
```

## 9. Saving and sending to Fotoshare

Each finished video goes to **two places**: the iPhone gallery and the Fotoshare server.

Unlike the Fotoshare Saver, this app does **not** scan the gallery, has **no event time window** and runs **no background job**. It sends only the videos it has just produced, right after saving them. Other videos in the gallery, such as photos, WhatsApp videos and old recordings, are never sent.

### 9.1 Order of operations

1. The final video is written to the app's storage.
2. It is saved to Photos (9.2).
3. It is added to the persistent upload queue (9.4), whether or not the server is reachable.
4. The app deletes its own copy of the video only when **both** the gallery save and the upload have succeeded.

### 9.2 iPhone gallery

- **OUT-1** The final video is saved to Photos in an album named after the event. This needs Photos "Add only" permission.
- **OUT-2** File name: `<event-name-slug>_<yyyyMMdd_HHmmss>.mp4`, for example `noels-70th_20261224_201533.mp4`. The same name is sent to the server as `fileName`.
- **OUT-3** The video's creation date is the time the recording started.

### 9.3 Raw clips

- **OUT-4** The raw recording is kept in app storage until its final video has been saved, then deleted. If processing fails it is kept and listed under **Event videos** with **Retry** and **Delete**.

### 9.4 Upload to the Fotoshare server

The upload uses the **same API and the same rules as the Fotoshare Saver** (`D:\dev\fotoshare\specifications\saver\03_automatic_video_upload.feature` and `server\04_video_upload_api.feature`), with no server changes:

| Step | Call |
|---|---|
| Start or resume the session | `POST /api/uploads` with `eventName`, `fileName`, `size`, `sha256`, `recordedAt` and `mediaId` |
| Send data in 4 MB chunks | `PUT /api/uploads/{id}/chunks` with `Upload-Offset` |
| Ask how much was received after an error | `GET /api/uploads/{id}` |
| Finish | `POST /api/uploads/{id}/complete` |

Every call sends `Authorization: Bearer <deviceToken>`.

- **UP-1** **`mediaId`** is a unique ID the app generates for each final video, a UUID stored with the queue entry. It is the idempotency key, so a retry never creates a duplicate on the server.
- **UP-2** **`recordedAt`** is the time the recording started, in UTC.
- **UP-3** **`eventName`** is the event name from Capture settings at the time of recording.
- **UP-4** The upload queue is stored on the device and survives an app restart or a crash. On the next launch the app resumes from the server's byte count.
- **UP-5** Retry behaviour is the same as the Saver:
  - Waiting for network: retry when the network returns.
  - Server unavailable: retry with increasing delays of up to 5 minutes.
  - Checksum mismatch (422): start the upload again from the beginning.
  - Server storage full (507): keep the video queued and show "Server storage is full – videos are kept on this phone".
  - Rejected as unreadable (415): mark it "Rejected by server" and don't retry automatically.
  - Unauthorised (401): mark it "Not paired" and ask the operator to scan the pairing QR again.
- **UP-6** Uploads go over the booth Wi-Fi only and never over mobile data (`allowsCellularAccess = false`), like the Saver.
- **UP-7** Uploading runs while the app is open, which is the whole event, because the screen stays awake. If iOS suspends the app, the queue continues the next time it is opened. There is no background location trick and no scheduled job.
- **UP-8** **Event videos** lists every video of the event with a thumbnail, time and status: "Queued", "Uploading", "Uploaded", "Waiting for network", "Server storage full", "Rejected by server", "Not paired" or "Failed". Each failed video has a **Retry** button.
- **UP-9** **Heartbeat:** while paired, the app sends `POST /api/devices/heartbeat` every few minutes with the existing fields, so the PC's pairing page and the Reader show the booth camera's status:
  - `platform`: `ios`.
  - `state`:
    - `monitoring` while an event is launched;
    - `finishing_uploads` after the event ended with uploads still queued;
    - `idle` otherwise.
  - `windows`: while an event is launched, one window for it, from the launch time to 15 minutes after the current time, renewed by each heartbeat. Otherwise empty.
  - `pendingUploads`: the number of queued videos.
- **UP-10** Videos are never deleted from or changed in the gallery after uploading.

```gherkin
Feature: Saving and sending to Fotoshare

  Background:
    Given the app is paired with the Fotoshare server
    And the event "Noel's 70th" is launched

  Scenario: A captured video goes to the gallery and to the server
    When a guest's video is recorded and processed
    Then the video is saved to the Photos album "Noel's 70th"
    And the video is uploaded to the server for the event "Noel's 70th"
    And it appears in "D:/360booth/album/Noel's 70th" on the PC
    And it is marked "Uploaded" in Event videos

  Scenario: Only videos made by the app are sent
    Given the gallery contains other videos and photos
    When the event runs
    Then only the videos produced by the app are uploaded

  Scenario: Server down during the event
    Given the server does not respond
    When 3 guest videos are recorded
    Then the 3 videos are saved to the gallery
    And they stay in the upload queue
    And they are uploaded automatically when the server is back

  Scenario: App restarted with videos still queued
    Given 2 videos are in the upload queue
    When the app is closed and opened again
    Then the 2 videos are still in the queue
    And their uploads resume from the server's byte count

  Scenario: Retry never duplicates a video
    Given the server stored a video but its reply was lost
    When the app retries the upload with the same mediaId
    Then the server keeps only one copy
    And the video is marked "Uploaded"

  Scenario: No server connection
    Given the app is not paired with Fotoshare
    When a guest's video is recorded
    Then the video is saved to the gallery only

  Scenario: Booth camera status on the pairing page
    When the booth owner opens the pairing page on the PC
    Then "Booth Camera iPhone" is listed with its status and last seen time
```

## 10. Technical design

### 10.1 Native iOS core

The camera, recording and video processing are **native Swift**, called from Flutter over a platform channel. Flutter is used only for the screens and the settings.

| Part | Native API |
|---|---|
| Live preview and recording | `AVCaptureSession` with `AVCaptureDevice` (`.builtInUltraWideCamera` or `.builtInWideAngleCamera`) and `AVCaptureMovieFileOutput`. The preview is shown in Flutter as a `Texture` or a platform view. |
| High frame rate | Choose the `AVCaptureDevice.Format` whose `videoSupportedFrameRateRanges` include the capture frame rate at 1080p, and set `activeVideoMin/MaxFrameDuration` |
| Lens and zoom | `videoZoomFactor` |
| Motion start | `CMMotionManager` gyroscope (`rotationRate`) |
| Re-time and reverse | `AVAssetReader` reads the frames, then `AVAssetWriter` writes the chosen frames in forward or reverse order with new 30 fps timestamps |
| Overlay | Core Image compositing (`CISourceOverCompositing`) on each frame before writing |
| Music | `AVMutableComposition` with an audio track from the MP3 time range, `AVMutableAudioMix` for volume and fade, exported together with the video |
| Save to Photos | `PHPhotoLibrary` with `PHAssetCreationRequest` into the event album |
| Upload | `URLSession` with `allowsCellularAccess = false`. The Saver's Dart upload code (`saver_store.dart`) can be reused for the API calls. |
| Server discovery | Bonjour `_fotoshare._tcp`, copied from the Saver's `AppDelegate.swift` |

Flutter packages that are still needed: `shared_preferences` (settings), `flutter_secure_storage` (pairing token), `mobile_scanner ^6.0.2` (pairing QR, the same version as the Saver), `file_picker` (overlay and MP3), `just_audio` (music preview) and `wakelock_plus`.

### 10.2 High-frame-rate capture

LumaBooth already records slow-mo on the booth iPhone, so **the camera supports it**. The concern in draft 1 was only about the Flutter `camera` plugin, which cannot reliably pick high-frame-rate formats. Native capture (10.1) removes that limit.

- The capture frame rate is 30 ÷ the slowest speed used: 120 fps for 0.25×, 60 fps for 0.5×.
- The app checks on start-up that the chosen lens offers a 1080p format at that frame rate. This is a safety check in case the lens is changed; it is not expected to fail on the iPhone 15.

### 10.3 Motion start

- Use the magnitude of the gyroscope's rotation-rate vector, so it works whatever angle the phone is mounted at.
- Tune the threshold on the real booth arm. The template's arm turns about once every 3 s (about 2 rad/s), well above the 0.6 rad/s default.

### 10.4 Build and install (same as Fotoshare)

The iPhone app is built and installed exactly like the Fotoshare Saver (`D:\dev\fotoshare\ios_saver_install.md`):

1. **Build:** a GitHub Actions workflow `ios-adhoc.yml`, copied from the Saver repo, runs on a free `macos-15` machine:
   1. `flutter test`;
   2. `flutter build ios --release --no-codesign`;
   3. zips `Runner.app` into an unsigned `.ipa` artifact.

   It needs a GitHub repository for this app. macOS runner minutes are free on public repositories.
2. **Download** the `.ipa` with `gh run download` into `D:\dev\android\builds\`.
3. **Install** with **AltServer** on the AltServer PC: Sideload .ipa onto the booth iPhone, signed with the free Apple ID.
4. **Refresh** in AltStore within 7 days before every event, at home with internet.

Points to keep in mind:

- **App limit:** a free Apple ID allows **3 sideloaded apps per iPhone**. Today the booth iPhone has AltStore and the Saver. Booth Camera would be the third. Because Booth Camera uploads its own videos, the **Saver is no longer needed on the booth iPhone** once Booth Camera replaces LumaBooth, which frees a slot.
- **Minimum iOS:** iOS 16, the same as the Saver, because of the QR scanner's 15.5 minimum.
- **Info.plist** needs `NSCameraUsageDescription`, `NSMotionUsageDescription`, `NSPhotoLibraryAddUsageDescription`, `NSLocalNetworkUsageDescription` and `NSBonjourServices` (`_fotoshare._tcp`).
- **Android:** keep the Android build compiling, but the iPhone is the target.

## 11. Out of scope

- Scanning the gallery, event time windows and background upload jobs. These are Saver features this app doesn't need (section 9).
- Animated overlays (WebP/APNG), live preview of effects during recording, and event text drawn by the app.
- Guest sharing, AirDrop and QR codes: the Fotoshare Reader handles these.
- Recording camera audio and mixing it with the music.
- Removing an overlay baked into an existing video (the crop step in `video_template/process_video_template_poc.js`).

## 12. Open questions

1. Should the same event name and settings be reused across days, or should each launch start a new session counter?
2. Should a copy of the raw clip be kept after success, for re-editing later with another song or overlay?
3. Should the trigger also *stop* the recording when the arm stops, or always use the fixed recording length? Current spec: fixed length.
4. Should there be several saved presets, for example "Template", "All slow-mo" and "Fast party"?
5. Should the GitHub repository for this app be public, like the Saver, so the macOS build minutes are free?
