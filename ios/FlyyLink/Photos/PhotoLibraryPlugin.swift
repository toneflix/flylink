import FlyyLinkKit
import Foundation
import Photos
import UIKit
import UniformTypeIdentifiers

/// Lets computers browse the iPhone's photos and videos, newest first, and download them in full. Mirrors PhotosPlugin.kt.
final class PhotoLibraryPlugin: PhonePlugin {
    let incoming: Set<String> = [PacketType.photosRequest, PacketType.photosDownload]
    let outgoing: Set<String> = [PacketType.photos, PacketType.photosFile, PacketType.shareRequest]
    let features: Set<PhoneFeature> = [.photos]

    private static let thumbnailSize = CGSize(width: 240, height: 240)

    /// Thumbnails take a moment each, so pages are built off the link's thread, one at a time.
    private let worker = DispatchQueue(label: "photos.worker", qos: .userInitiated)
    private let files = FileManager.default

    /// The library's ids for the numbers computers know photos by. Only used on `worker`.
    private var identifiers: [Int64: String] = [:]

    /// True with full access, or with only the photos the user picked.
    static var hasAccess: Bool {
        [.authorized, .limited].contains(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    /// Requests are answered in order on `worker`, which first asks for access the first time a computer looks.
    func onPacket(_ packet: NetworkPacket, from device: Device) {
        worker.async {
            guard self.waitForAccess() else { return }

            if let request = Photos.request(packet) {
                device.send(self.page(request))
            } else if let download = Photos.download(packet) {
                self.send(download, to: device)
            }
        }
    }

    /// Shows the system prompt if the user hasn't answered yet, and waits for the answer. Blocks.
    private func waitForAccess() -> Bool {
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined else { return Self.hasAccess }

        let answered = DispatchSemaphore(value: 0)
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in answered.signal() }
        answered.wait()

        return Self.hasAccess
    }

    /// One page of photos taken before `request.before`, with small thumbnails.
    private func page(_ request: Photos.Request) -> NetworkPacket {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = Int(request.count) + 1

        let media = NSPredicate(format: "(mediaType == %ld OR mediaType == %ld) AND creationDate != nil", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        if let before = request.before {
            let date = Date(timeIntervalSince1970: Double(before) / 1000)
            options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [media, NSPredicate(format: "creationDate < %@", date as NSDate)])
        } else {
            options.predicate = media
        }

        let assets = PHAsset.fetchAssets(with: options)
        var photos: [PhonePhoto] = []

        assets.enumerateObjects { asset, index, stop in
            guard index < Int(request.count) else {
                stop.pointee = true
                return
            }

            photos.append(self.describe(asset))
        }

        return Photos.pagePacket(photos, more: assets.count > Int(request.count))
    }

    private func describe(_ asset: PHAsset) -> PhonePhoto {
        let id = Self.number(for: asset.localIdentifier)
        let resource = Self.original(of: asset)
        let date = asset.creationDate ?? Date(timeIntervalSince1970: 0)

        identifiers[id] = asset.localIdentifier

        return PhonePhoto(
            id: id,
            name: resource?.originalFilename ?? "photo-\(id)",
            date: Int64(date.timeIntervalSince1970 * 1000),
            mimeType: Self.mimeType(of: resource, isVideo: asset.mediaType == .video),
            width: Int64(asset.pixelWidth),
            height: Int64(asset.pixelHeight),
            thumbnail: thumbnail(asset)
        )
    }

    private func thumbnail(_ asset: PHAsset) -> String? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false

        var image: UIImage?
        PHImageManager.default().requestImage(for: asset, targetSize: Self.thumbnailSize, contentMode: .aspectFill, options: options) { result, _ in
            image = result
        }

        return image?.jpegData(compressionQuality: 0.7)?.base64EncodedString()
    }

    /// Sends the full photo or video: to view on the computer, or as a normal shared file for its Downloads.
    /// Photos to view go as JPEG, which every computer can open.
    private func send(_ request: Photos.Download, to device: Device) {
        guard let asset = asset(for: request.id), let resource = Self.original(of: asset) else { return }

        let isVideo = asset.mediaType == .video
        let folder = files.temporaryDirectory.appendingPathComponent("PhotoExports", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)

        let exported = request.preview && !isVideo
            ? exportJpeg(asset, name: resource.originalFilename, into: folder)
            : exportOriginal(resource, into: folder)
        guard let url = exported, let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, let source = try? FileHandle(forReadingFrom: url) else {
            try? files.removeItem(at: folder)
            return
        }

        let packet = request.preview
            ? Photos.filePacket(Photos.File(id: request.id, name: url.lastPathComponent, mimeType: isVideo ? Self.mimeType(of: resource, isVideo: true) : "image/jpeg"))
            : Share.filePacket(name: url.lastPathComponent, size: Int64(size), lastModifiedMillis: asset.creationDate.map { Int64($0.timeIntervalSince1970 * 1000) })

        let cleanUp: (Error?) -> Void = { [files] _ in
            try? source.close()
            try? files.removeItem(at: folder)
        }
        if !device.sendWithPayload(packet, size: Int64(size), source: source, completion: cleanUp) {
            cleanUp(nil)
        }
    }

    private func exportOriginal(_ resource: PHAssetResource, into folder: URL) -> URL? {
        let target = folder.appendingPathComponent(Share.safeName(resource.originalFilename))
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true

        let done = DispatchSemaphore(value: 0)
        var failed = false
        PHAssetResourceManager.default().writeData(for: resource, toFile: target, options: options) { error in
            failed = error != nil
            done.signal()
        }
        done.wait()

        return failed ? nil : target
    }

    private func exportJpeg(_ asset: PHAsset, name: String, into folder: URL) -> URL? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.version = .current

        var data: Data?
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { result, _, _, _ in
            data = result
        }

        guard let data, let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.9) else { return nil }

        let base = (Share.safeName(name) as NSString).deletingPathExtension
        let target = folder.appendingPathComponent("\(base.isEmpty ? "photo" : base).jpg")
        return (try? jpeg.write(to: target)) == nil ? nil : target
    }

    private func asset(for id: Int64) -> PHAsset? {
        if let identifier = identifiers[id] {
            return PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject
        }

        var found: PHAsset?
        PHAsset.fetchAssets(with: nil).enumerateObjects { asset, _, stop in
            if Self.number(for: asset.localIdentifier) == id {
                found = asset
                stop.pointee = true
            }
        }
        if let found { identifiers[id] = found.localIdentifier }
        return found
    }

    /// The photo or video as it was taken, before any edits.
    private static func original(of asset: PHAsset) -> PHAssetResource? {
        let resources = PHAssetResource.assetResources(for: asset)
        let wanted: PHAssetResourceType = asset.mediaType == .video ? .video : .photo

        return resources.first { $0.type == wanted } ?? resources.first
    }

    private static func mimeType(of resource: PHAssetResource?, isVideo: Bool) -> String {
        resource.flatMap { UTType($0.uniformTypeIdentifier)?.preferredMIMEType } ?? (isVideo ? "video/quicktime" : "image/jpeg")
    }

    /// A positive number that stays the same for an identifier across launches (64-bit FNV-1a).
    static func number(for identifier: String) -> Int64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in identifier.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }

        return Int64(bitPattern: hash & 0x7FFF_FFFF_FFFF_FFFF) | 1
    }
}
