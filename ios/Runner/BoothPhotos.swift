import AVFoundation
import Photos

/// Saves finished videos to the Photos album named after the event (OUT-1 to
/// OUT-3), and finds, plays and removes them again (v2 sections 3 and 5).
///
/// Read and write access is requested rather than add-only. Add-only can
/// create an album but cannot find it again, so every video would open a new
/// album. The app only ever reads the event album it made, and the viewer needs
/// read access to play a video from Photos.
enum BoothPhotos {
  /// Saves the video and replies with the Photos local identifier, which the
  /// app keeps so it can play or remove the video later (v2 section 7). Nil
  /// when the save failed or access was refused.
  static func save(path: String, album: String, recordedAt: Date, completion: @escaping (String?) -> Void) {
    PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
      guard status == .authorized || status == .limited else {
        completion(nil)
        return
      }
      let url = URL(fileURLWithPath: path)
      var identifier: String?
      PHPhotoLibrary.shared().performChanges({
        guard let creation = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) else {
          return
        }
        creation.creationDate = recordedAt
        guard let placeholder = creation.placeholderForCreatedAsset else { return }
        identifier = placeholder.localIdentifier
        if let existing = fetchAlbum(named: album) {
          PHAssetCollectionChangeRequest(for: existing)?.addAssets([placeholder] as NSArray)
        } else {
          PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: album)
            .addAssets([placeholder] as NSArray)
        }
      }) { success, _ in
        completion(success ? identifier : nil)
      }
    }
  }

  enum PhotosError: LocalizedError {
    case noAccess
    case playbackFailed

    var code: String {
      switch self {
      case .noAccess: return "photos_no_access"
      case .playbackFailed: return "photos_playback_failed"
      }
    }

    var errorDescription: String? {
      switch self {
      case .noAccess: return "Allow full Photos access to delete or play this video."
      case .playbackFailed: return "This video could not be loaded from Photos."
      }
    }
  }

  private static let playbackQueue = DispatchQueue(label: "booth.photos.playback", qos: .utility)
  private static var cacheGeneration = UUID()
  private static var playbackFolder: URL {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("booth/playback", isDirectory: true)
  }
  private static var legacyPlaybackFolder: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("booth/playback", isDirectory: true)
  }

  /// Removes the asset (PV-6). iOS shows its own confirmation. Only a fetch
  /// with full Photos access can establish that the asset is already gone.
  static func delete(localIdentifier: String, completion: @escaping (Result<Bool, PhotosError>) -> Void) {
    guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else {
      completion(.failure(.noAccess))
      return
    }
    guard let asset = fetchAsset(localIdentifier) else {
      removeCachedPlayback(localIdentifier) { completion(.success(true)) }
      return
    }
    PHPhotoLibrary.shared().performChanges({
      PHAssetChangeRequest.deleteAssets([asset] as NSArray)
    }) { success, _ in
      if success {
        removeCachedPlayback(localIdentifier) { completion(.success(true)) }
      } else if PHPhotoLibrary.authorizationStatus(for: .readWrite) != .authorized {
        completion(.failure(.noAccess))
      } else {
        completion(.success(false))
      }
    }
  }

  /// Returns nil only when Photos confirms that the asset no longer exists.
  static func playbackPath(localIdentifier: String, completion: @escaping (Result<String?, PhotosError>) -> Void) {
    playbackQueue.async {
      guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else {
        completion(.failure(.noAccess))
        return
      }
      guard let asset = fetchAsset(localIdentifier) else {
        completion(.success(nil))
        return
      }
      let cached = cacheFile(localIdentifier, in: playbackFolder)
      if FileManager.default.fileExists(atPath: cached.path) {
        completion(.success(cached.path))
        return
      }

      let generation = cacheGeneration
      let options = PHVideoRequestOptions()
      options.isNetworkAccessAllowed = true
      PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
        playbackQueue.async {
          guard generation == cacheGeneration else {
            completion(.failure(.playbackFailed))
            return
          }
          guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else {
            completion(.failure(.noAccess))
            return
          }
          guard fetchAsset(localIdentifier) != nil else {
            completion(.success(nil))
            return
          }
          guard let avAsset else {
            completion(.failure(.playbackFailed))
            return
          }
          if let urlAsset = avAsset as? AVURLAsset, urlAsset.url.isFileURL,
             FileManager.default.fileExists(atPath: urlAsset.url.path) {
            completion(.success(urlAsset.url.path))
            return
          }
          exportPlayable(avAsset, identifier: localIdentifier, to: cached, completion: completion)
        }
      }
    }
  }

  // Called on playbackQueue. Publish completed exports only, and discard work
  // that overlaps a cache clear or a Photos deletion.
  private static func exportPlayable(
    _ asset: AVAsset, identifier: String, to output: URL,
    completion: @escaping (Result<String?, PhotosError>) -> Void
  ) {
    let files = FileManager.default
    if files.fileExists(atPath: output.path) {
      completion(.success(output.path))
      return
    }
    do {
      try files.createDirectory(at: playbackFolder, withIntermediateDirectories: true)
    } catch {
      completion(.failure(.playbackFailed))
      return
    }
    guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
      completion(.failure(.playbackFailed))
      return
    }
    let temporary = playbackFolder.appendingPathComponent("export-\(UUID().uuidString).mp4")
    let generation = cacheGeneration
    export.outputURL = temporary
    export.outputFileType = .mp4
    export.exportAsynchronously {
      playbackQueue.async {
        defer { try? files.removeItem(at: temporary) }
        guard generation == cacheGeneration, export.status == .completed else {
          completion(.failure(.playbackFailed))
          return
        }
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else {
          completion(.failure(.noAccess))
          return
        }
        guard fetchAsset(identifier) != nil else {
          completion(.success(nil))
          return
        }
        do {
          if !files.fileExists(atPath: output.path) {
            try files.moveItem(at: temporary, to: output)
          }
          completion(.success(output.path))
        } catch {
          completion(.failure(.playbackFailed))
        }
      }
    }
  }

  static func clearPlaybackCache(completion: @escaping () -> Void) {
    playbackQueue.async {
      cacheGeneration = UUID()
      for folder in [playbackFolder, legacyPlaybackFolder] {
        try? FileManager.default.removeItem(at: folder)
      }
      completion()
    }
  }

  private static func removeCachedPlayback(_ identifier: String, completion: @escaping () -> Void) {
    playbackQueue.async {
      for folder in [playbackFolder, legacyPlaybackFolder] {
        try? FileManager.default.removeItem(at: cacheFile(identifier, in: folder))
      }
      completion()
    }
  }

  private static func cacheFile(_ identifier: String, in folder: URL) -> URL {
    let safeName = identifier.replacingOccurrences(of: "/", with: "_")
    return folder.appendingPathComponent("\(safeName).mp4")
  }

  private static func fetchAsset(_ localIdentifier: String) -> PHAsset? {
    PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject
  }

  private static func fetchAlbum(named name: String) -> PHAssetCollection? {
    let options = PHFetchOptions()
    options.predicate = NSPredicate(format: "title = %@", name)
    return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options)
      .firstObject
  }
}
