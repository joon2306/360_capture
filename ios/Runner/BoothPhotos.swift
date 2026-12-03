import Photos

/// Saves finished videos to the Photos album named after the event (OUT-1 to
/// OUT-3).
///
/// Read and write access is requested rather than add-only. Add-only can
/// create an album but cannot find it again, so every video would open a new
/// album. The app only ever reads the event album it made.
enum BoothPhotos {
  static func save(path: String, album: String, recordedAt: Date, completion: @escaping (Bool) -> Void) {
    PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
      guard status == .authorized || status == .limited else {
        completion(false)
        return
      }
      let url = URL(fileURLWithPath: path)
      var saved = false
      PHPhotoLibrary.shared().performChanges({
        guard let creation = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) else {
          return
        }
        creation.creationDate = recordedAt
        guard let placeholder = creation.placeholderForCreatedAsset else { return }
        if let existing = fetchAlbum(named: album) {
          PHAssetCollectionChangeRequest(for: existing)?.addAssets([placeholder] as NSArray)
        } else {
          PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: album)?
            .addAssets([placeholder] as NSArray)
        }
        saved = true
      }) { success, _ in
        completion(success && saved)
      }
    }
  }

  private static func fetchAlbum(named name: String) -> PHAssetCollection? {
    let options = PHFetchOptions()
    options.predicate = NSPredicate(format: "title = %@", name)
    return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options)
      .firstObject
  }
}
