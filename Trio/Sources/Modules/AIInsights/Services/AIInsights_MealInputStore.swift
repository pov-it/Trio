import AVFoundation
import Foundation
import UIKit

extension AIInsights {
    /// What was given to FoodFinder for one estimate, and what it answered before any edit.
    struct MealInput: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        /// `FoodAnalysisResult.id` of the meal.
        var mealID: UUID
        var createdAt: Date
        /// The input added ingredients to a meal that already had an estimate.
        var isAddition: Bool
        /// Text typed with the photos or video, or the whole input of a text estimate.
        var description: String?
        var model: String?
        var photoEngine: String?
        var rawResponse: String?
        var estimate: [GalleryFoodSnapshot]
        /// File names in the folder of the meal. A video that was removed for space is still named here.
        var photos: [String] = []
        var videos: [String] = []
    }

    /// Keeps the original photos, videos and text of FoodFinder estimates: one folder per meal, one JSON file per input.
    final class MealInputStore: @unchecked Sendable {
        static let shared = MealInputStore()
        static let directoryName = "FoodFinderMealInputs"
        /// Videos beyond this are removed, oldest first. Photos and text are kept.
        static let maxVideoBytes = 2_000_000_000

        private let directory: URL
        private let maxVideoBytes: Int
        /// Runs on the writing queue; the default matches the photo kept in the gallery.
        private let preparePhoto: @Sendable (Data) -> Data
        private let queue = DispatchQueue(label: "trio.ai.mealinputs.io", qos: .utility)

        init(
            directory: URL? = nil,
            maxVideoBytes: Int = MealInputStore.maxVideoBytes,
            preparePhoto: @escaping @Sendable (Data) -> Data = { MealGalleryStore.makePhotoJPEG(from: $0) ?? $0 }
        ) {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directory = directory ?? base.appendingPathComponent(Self.directoryName, isDirectory: true)
            self.maxVideoBytes = maxVideoBytes
            self.preparePhoto = preparePhoto
        }

        func url(of file: String, mealID: UUID) -> URL {
            directory.appendingPathComponent(mealID.uuidString, isDirectory: true).appendingPathComponent(file)
        }

        /// Writes in the background. The JSON file comes last, so an input is only listed once its media are there.
        func save(_ input: MealInput, photos: [Data], video: Data?, videoMimeType: String) {
            queue.async { [self] in
                do {
                    try write(input, photos: photos, video: video, videoMimeType: videoMimeType)
                    if video != nil { try pruneVideos() }
                } catch {
                    debug(.storage, "FoodFinder meal inputs: save failed: \(error)")
                }
            }
        }

        /// Every readable input, oldest first, after pending writes.
        func inputs() -> [MealInput] {
            queue.sync {
                files().filter { $0.pathExtension == "json" }
                    .compactMap { try? MealEventStore.makeDecoder().decode(MealInput.self, from: Data(contentsOf: $0)) }
                    .sorted { $0.createdAt < $1.createdAt }
            }
        }

        private func write(_ input: MealInput, photos: [Data], video: Data?, videoMimeType: String) throws {
            var input = input
            let folder = directory.appendingPathComponent(input.mealID.uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (index, photo) in photos.enumerated() {
                let name = "\(input.id.uuidString)-\(index + 1).jpg"
                try autoreleasepool { preparePhoto(photo) }.write(to: folder.appendingPathComponent(name), options: .atomic)
                input.photos.append(name)
            }
            if let video {
                let name = "\(input.id.uuidString).\(Self.fileExtension(forMimeType: videoMimeType))"
                try video.write(to: folder.appendingPathComponent(name), options: .atomic)
                input.videos.append(name)
            }
            try MealEventStore.makeEncoder().encode(input)
                .write(to: folder.appendingPathComponent("\(input.id.uuidString).json"), options: .atomic)
        }

        private func pruneVideos() throws {
            let videos = try files().filter { ["mov", "mp4"].contains($0.pathExtension) }.map { url in
                let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                return (url: url, bytes: values.fileSize ?? 0, date: values.contentModificationDate ?? .distantPast)
            }
            var total = videos.reduce(0) { $0 + $1.bytes }
            for video in videos.sorted(by: { $0.date < $1.date }) where total > maxVideoBytes {
                try FileManager.default.removeItem(at: video.url)
                total -= video.bytes
            }
        }

        private func files() -> [URL] {
            let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            return folders.flatMap { folder in
                (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            }
        }

        static func fileExtension(forMimeType mimeType: String) -> String {
            mimeType == "video/quicktime" ? "mov" : "mp4"
        }
    }

    enum MealVideoStill {
        /// A frame of the clip, so a meal that was only filmed also has a picture in the gallery.
        static func jpeg(from video: Data, mimeType: String) async -> Data? {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(MealInputStore.fileExtension(forMimeType: mimeType))
            defer { try? FileManager.default.removeItem(at: url) }
            guard (try? video.write(to: url)) != nil else { return nil }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: MealGalleryStore.maxPhotoSide, height: MealGalleryStore.maxPhotoSide)
            guard let frame = try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image else { return nil }
            return UIImage(cgImage: frame).jpegData(compressionQuality: MealGalleryStore.photoQuality)
        }
    }
}
