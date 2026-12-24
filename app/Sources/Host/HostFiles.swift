// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import Foundation
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// The photos and files the person picks for the app, and the sheet to share one of a server's (`pickFiles` and
/// `shareFile` of web/host.mjs).
@MainActor
final class HostFiles: NSObject {
    struct File: Equatable {
        let name: String
        let mime: String
        let data: Data
    }

    typealias Picked = @MainActor (Result<[File], HostFailure>) -> Void
    typealias Shared = @MainActor (Result<Bool, HostFailure>) -> Void

    /// Of all the files picked at once, which cross to the page in memory. Far over the 10 MB a message may bring to a
    /// server: the app itself says that one is too large.
    private static let maxPickedBytes = 100 * 1024 * 1024
    private static let maxSharedBytes = 500 * 1024 * 1024

    /// Puts a screen over the page's; whether there was one to put it over. Tests take the screen instead.
    var present: @MainActor (UIViewController) -> Bool = HostFiles.presentOverTop
    private let http: HostHTTP
    private var picked: Picked?
    /// The screen to pick on, until something is picked there or it is closed.
    private var picking: UIViewController?

    init(http: HostHTTP) {
        self.http = http
    }

    // MARK: Picking

    /// Asks where from, photos or files, then shows the system's screen for it.
    func pick(_ completion: @escaping Picked) {
        guard picked == nil else {
            completion(.failure(HostFailure("ファイルを選ぶ画面は、もう開いています")))
            return
        }
        picked = completion
        let alert = UIAlertController(title: "ファイルを選ぶ", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "写真", style: .default) { [weak self] _ in
            self?.pickPhotos()
        })
        alert.addAction(UIAlertAction(title: "ファイル", style: .default) { [weak self] _ in
            self?.pickDocuments()
        })
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel) { [weak self] _ in
            self?.finish(.success([]))
        })
        show(alert)
    }

    /// Not private, nor is the next: tests cannot press the alert's buttons.
    func pickPhotos() {
        // The picker runs outside the app, which gets only what is picked: it asks for no permission.
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 0
        configuration.preferredAssetRepresentationMode = .compatible
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        // Swiped away, it tells its own delegate nothing.
        picker.presentationController?.delegate = self
        show(picker)
    }

    func pickDocuments() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        picker.presentationController?.delegate = self
        show(picker)
    }

    private func show(_ picker: UIViewController) {
        picking = picker
        if !present(picker) {
            finish(.failure(HostFailure("ファイルを選ぶ画面を出せません")))
        }
    }

    private func finish(_ result: Result<[File], HostFailure>) {
        let completion = picked
        picked = nil
        picking = nil
        completion?(result)
    }

    private func read(_ files: @MainActor () async throws -> [File]) async {
        do {
            finish(.success(try await files()))
        } catch {
            finish(.failure(error as? HostFailure ?? HostFailure("ファイルを読めません：\(error.localizedDescription)")))
        }
    }

    static func photos(_ providers: [NSItemProvider]) async throws -> [File] {
        var files: [File] = []
        for provider in providers {
            let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }.filter { $0.conforms(to: .image) }
            guard let type = types.first(where: { !isHEIC($0) }) ?? types.first else {
                throw HostFailure("写真を読めません")
            }
            let data: Data = try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                    if let data {
                        continuation.resume(returning: data)
                    } else {
                        continuation.resume(throwing: error ?? HostFailure("写真を読めません"))
                    }
                }
            }
            files.append(try readable(data, name: provider.suggestedName ?? "photo", type: type))
            try checkSize(files)
        }
        return files
    }

    /// The copies the picker made for the app, which are deleted once read.
    static func documents(_ urls: [URL]) throws -> [File] {
        defer {
            for url in urls {
                try? FileManager.default.removeItem(at: url)
            }
        }
        // Before any is read into memory.
        let sizes = try urls.map { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }
        guard sizes.reduce(0, +) <= maxPickedBytes else {
            throw tooLarge
        }
        return try urls.map { url in
            try readable(Data(contentsOf: url), name: url.lastPathComponent, type: UTType(filenameExtension: url.pathExtension))
        }
    }

    private static let tooLarge = HostFailure("選んだファイルが大きすぎます（合わせて \(maxPickedBytes / 1024 / 1024) MB まで）")

    private static func checkSize(_ files: [File]) throws {
        guard files.reduce(0, { $0 + $1.data.count }) <= maxPickedBytes else {
            throw tooLarge
        }
    }

    private static func isHEIC(_ type: UTType) -> Bool {
        type.conforms(to: .heic) || type.conforms(to: .heif)
    }

    /// The file as the app can read it: a HEIC photo, the iPhone's own format, becomes a JPEG. The name gets the type's
    /// extension when it has none, as a photo's does not.
    static func readable(_ data: Data, name: String, type: UTType?) throws -> File {
        var (data, name, type) = (data, name, type)
        if let heic = type, isHEIC(heic) {
            guard let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.9) else {
                throw HostFailure("HEIC の写真を JPEG にできません")
            }
            data = jpeg
            type = .jpeg
            if ["heic", "heif"].contains((name as NSString).pathExtension.lowercased()) {
                name = (name as NSString).deletingPathExtension
            }
            name += ".jpg"
        } else if let type, (name as NSString).pathExtension.isEmpty, let known = type.preferredFilenameExtension {
            name += ".\(known == "jpeg" ? "jpg" : known)"
        }
        return File(name: name, mime: type?.preferredMIMEType ?? "application/octet-stream", data: data)
    }

    // MARK: Sharing

    /// Fetches `url` with the headers given, and shows the system's sheet for it as a file of that name. The file is
    /// deleted once the sheet is closed.
    func share(_ url: URL, headers: [HostHTTP.Header], name: String, completion: @escaping Shared) {
        var request = HostHTTP.Request(url: url, maxBytes: Self.maxSharedBytes)
        request.headers = headers
        request.idleTimeout = 30
        http.send(request) { [weak self] result in
            guard let self else {
                return
            }
            switch result {
            case let .failure(failure):
                completion(.failure(failure))
            case let .success(response) where !(200 ..< 300).contains(response.status):
                completion(.failure(HostFailure("ファイルを取れません：HTTP \(response.status)")))
            case let .success(response):
                showSheet(response.body, name: name, completion)
            }
        }
    }

    private func showSheet(_ data: Data, name: String, _ completion: @escaping Shared) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)")
        let file = folder.appendingPathComponent(Self.fileName(name))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            completion(.failure(HostFailure("共有するファイルを書けません：\(error.localizedDescription)")))
            return
        }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, shared, _, error in
            try? FileManager.default.removeItem(at: folder)
            if let error {
                completion(.failure(HostFailure("共有できません：\(error.localizedDescription)")))
            } else {
                completion(.success(shared))
            }
        }
        if !present(sheet) {
            try? FileManager.default.removeItem(at: folder)
            completion(.failure(HostFailure("共有の画面を出せません")))
        }
    }

    /// `name` as one file's name: it stays in the folder made for it.
    static func fileName(_ name: String) -> String {
        let plain = name.map { "/:\\\0".contains($0) ? "_" : $0 }
        let trimmed = String(plain).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.allSatisfy({ $0 == "." }) else {
            return "file"
        }
        // A name has room for 255 bytes, 85 of Japanese.
        let end = (trimmed as NSString).pathExtension.prefix(10)
        let start = (trimmed as NSString).deletingPathExtension.prefix(60)
        return end.isEmpty ? String(start) : "\(start).\(end)"
    }

    private static func presentOverTop(_ screen: UIViewController) -> Bool {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController else {
            return false
        }
        while let over = top.presentedViewController, !over.isBeingDismissed {
            top = over
        }
        top.present(screen, animated: true)
        return true
    }
}

extension HostFiles: PHPickerViewControllerDelegate {
    /// With nothing when the person closed it.
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        picking = nil
        let providers = results.map(\.itemProvider)
        Task {
            await read { try await Self.photos(providers) }
        }
    }
}

extension HostFiles: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        picking = nil
        Task {
            await read { try Self.documents(urls) }
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finish(.success([]))
    }
}

extension HostFiles: UIAdaptivePresentationControllerDelegate {
    /// Swiped away. Of a screen that has given its answer it counts for nothing: what was picked may still be read, and
    /// the next screen may be open.
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if presentationController.presentedViewController === picking {
            finish(.success([]))
        }
    }
}
