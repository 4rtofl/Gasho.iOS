// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import PhotosUI
import UIKit
import UniformTypeIdentifiers
import XCTest

@testable import GashoCanary

/// What of the pickers and the share sheet needs no finger. The screens themselves are seen on an iPhone
/// (CONTRIBUTING.md, 「iPhone で確かめる」).
@MainActor
final class HostFilesTests: XCTestCase {
    private var files = HostFiles(http: HostHTTP())
    private var shown: [UIViewController] = []

    override func setUp() async throws {
        shown = []
        files = HostFiles(http: HostHTTP())
        files.present = { [weak self] screen in
            self?.shown.append(screen)
            return true
        }
    }

    /// A file of its own folder, as the document picker's copies are.
    private func copy(_ name: String, _ data: Data) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func image() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }

    // 11

    func testPickedDocumentsHaveTheirNameKindAndContents() async throws {
        let text = try copy("メモ.txt", Data("中身".utf8))
        let unknown = try copy("data.gashounknown", Data([0, 1, 255]))
        var picked: [Result<[HostFiles.File], HostFailure>] = []
        files.pick { picked.append($0) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        files.documentPicker(picker, didPickDocumentsAt: [text, unknown])
        try await eventually("picked") { !picked.isEmpty }
        XCTAssertEqual(try picked.first?.get(), [
            HostFiles.File(name: "メモ.txt", mime: "text/plain", data: Data("中身".utf8)),
            HostFiles.File(name: "data.gashounknown", mime: "application/octet-stream", data: Data([0, 1, 255])),
        ])
        XCTAssertFalse(FileManager.default.fileExists(atPath: text.path), "the picker's copy is deleted")
    }

    func testPickedPhotosHaveTheirNameKindAndContents() async throws {
        let png = try XCTUnwrap(image().pngData())
        let provider = NSItemProvider(item: png as NSData, typeIdentifier: UTType.png.identifier)
        provider.suggestedName = "IMG_0001"
        let picked = try await HostFiles.photos([provider])
        XCTAssertEqual(picked, [HostFiles.File(name: "IMG_0001.png", mime: "image/png", data: png)])
    }

    func testAClosedPickerGivesNothing() throws {
        var picked: [[HostFiles.File]] = []
        files.pick { picked.append((try? $0.get()) ?? [HostFiles.File(name: "failed", mime: "", data: Data())]) }
        XCTAssertTrue(shown.first is UIAlertController)
        files.documentPickerWasCancelled(UIDocumentPickerViewController(forOpeningContentTypes: [.item]))
        XCTAssertEqual(picked, [[]])

        // Cancelled and swiped away are one.
        files.pick { picked.append((try? $0.get()) ?? []) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item])
        files.documentPickerWasCancelled(picker)
        files.documentPickerWasCancelled(picker)
        XCTAssertEqual(picked.count, 2)
    }

    func testAPickerSwipedAwayGivesNothingAndLetsTheNextOpen() throws {
        for (name, show) in [("photos", files.pickPhotos), ("documents", files.pickDocuments)] {
            var picked: [Result<[HostFiles.File], HostFailure>] = []
            files.pick { picked.append($0) }
            show()
            let sheet = try XCTUnwrap(shown.last?.presentationController, name)
            XCTAssertTrue(sheet.delegate === files, "\(name): nothing else tells of the swipe")
            sheet.delegate?.presentationControllerDidDismiss?(sheet)
            XCTAssertEqual(picked, [.success([])], name)

            var next: [Result<[HostFiles.File], HostFailure>] = []
            files.pick { next.append($0) }
            XCTAssertTrue(shown.last is UIAlertController, name)
            XCTAssertEqual(next, [], "\(name): refused")
            // Closes it for the next round.
            files.documentPickerWasCancelled(UIDocumentPickerViewController(forOpeningContentTypes: [.item]))
        }
    }

    func testAPickerClosedAfterPickingLosesNothing() async throws {
        let text = try copy("a.txt", Data("a".utf8))
        var picked: [Result<[HostFiles.File], HostFailure>] = []
        files.pick { picked.append($0) }
        files.pickDocuments()
        let picker = try XCTUnwrap(shown.last as? UIDocumentPickerViewController)
        let sheet = try XCTUnwrap(picker.presentationController)
        files.documentPicker(picker, didPickDocumentsAt: [text])
        // While the file is still to be read.
        files.presentationControllerDidDismiss(sheet)
        XCTAssertEqual(picked, [])
        try await eventually("picked") { !picked.isEmpty }
        XCTAssertEqual(picked, [.success([HostFiles.File(name: "a.txt", mime: "text/plain", data: Data("a".utf8))])])

        // Nor does it close the next one.
        var next: [Result<[HostFiles.File], HostFailure>] = []
        files.pick { next.append($0) }
        files.pickPhotos()
        files.presentationControllerDidDismiss(sheet)
        XCTAssertEqual(next, [])
        let photos = try XCTUnwrap(shown.last as? PHPickerViewController)
        files.picker(photos, didFinishPicking: [])
        files.presentationControllerDidDismiss(try XCTUnwrap(photos.presentationController))
        try await eventually("closed") { !next.isEmpty }
        XCTAssertEqual(next, [.success([])])
    }

    func testASecondPickerIsRefusedWhileOneIsOpen() {
        var answers: [Bool] = []
        files.pick { _ in answers.append(true) }
        files.pick { result in
            if case .failure = result {
                answers.append(false)
            }
        }
        XCTAssertEqual(answers, [false])
    }

    func testAPhotoInHEICBecomesAJPEG() throws {
        // 64 × 64, red.
        let heic = try XCTUnwrap(Data(base64Encoded: "AAAAHGZ0eXBoZWljAAAAAG1pZjFoZWljbWlhZgAAAVZtZXRhAAAAAAAAACFoZGxyAAAAAAAAAABwaWN0AAAAAAAAAAAAAAAAAAAAACJpbG9jAAAAAERAAAEAAQAAAAABegABAAAAAAAAABoAAAAjaWluZgAAAAAAAQAAABVpbmZlAgAAAAABAABodmMxAAAAAA5waXRtAAAAAAABAAAA1mlwcnAAAAC3aXBjbwAAAHhodmNDAQNwAAAAkAAAAAAAHvAA/P34+AAADwNgAAEAGEABDAH//wNwAAADAJAAAAMAAAMAHroCQGEAAQArQgEBA3AAAAMAkAAAAwAAAwAeoCCBBZbqSSmubgIaDAgAAAMAyAAAAwAIQGIAAQAHRAHBcrAiQAAAABNjb2xybmNseAABAA0ABoAAAAAUaXNwZQAAAAAAAABAAAAAQAAAABBwaXhpAAAAAAMICAgAAAAXaXBtYQAAAAAAAAABAAEEgQIDBAAAACJtZGF0AAAAFigBrxmA93yFN//3+Mf9fav+KQV4tHA="))
        let file = try HostFiles.readable(heic, name: "IMG_0002.HEIC", type: .heic)
        XCTAssertEqual(file.name, "IMG_0002.jpg")
        XCTAssertEqual(file.mime, "image/jpeg")
        XCTAssertEqual(file.data.prefix(3), Data([0xFF, 0xD8, 0xFF]))
        XCTAssertEqual(UIImage(data: file.data)?.size, CGSize(width: 64, height: 64))
        XCTAssertEqual(try HostFiles.readable(heic, name: "IMG_0002", type: .heic).name, "IMG_0002.jpg")
    }

    func testTheSheetSharesTheFileUnderItsNameAndDeletesIt() async throws {
        let before = Set(try sharedFolders())
        var shared: [Result<Bool, HostFailure>] = []
        files.share(Server.url("/echo"), headers: [(name: "cookie", value: Server.cookie)], name: "../結果/a.json") {
            shared.append($0)
        }
        try await eventually("the sheet") { !self.shown.isEmpty }
        let sheet = try XCTUnwrap(shown.first as? UIActivityViewController)
        let folder = try XCTUnwrap(try sharedFolders().first { !before.contains($0) })
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [".._結果_a.json"])
        let echo = try Echo(Data(contentsOf: folder.appendingPathComponent(".._結果_a.json")))
        XCTAssertEqual(echo.values("cookie"), [Server.cookie])

        sheet.completionWithItemsHandler?(nil, false, nil, nil)
        XCTAssertEqual(try shared.map { try $0.get() }, [false])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testAFileTheServerDoesNotGiveIsNotShared() async throws {
        var shared: [Result<Bool, HostFailure>] = []
        files.share(Server.url("/status/404"), headers: [], name: "a") { shared.append($0) }
        try await eventually("an answer") { !shared.isEmpty }
        XCTAssertEqual(shared, [.failure(HostFailure("ファイルを取れません：HTTP 404"))])
        XCTAssertTrue(shown.isEmpty)
    }

    func testASharedFilesNameStaysInItsFolder() {
        XCTAssertEqual(HostFiles.fileName("a/b\\c:d.txt"), "a_b_c_d.txt")
        XCTAssertEqual(HostFiles.fileName(".."), "file")
        XCTAssertEqual(HostFiles.fileName("  "), "file")
        let long = HostFiles.fileName(String(repeating: "長", count: 300) + ".png")
        XCTAssertLessThan(long.utf8.count, 255)
        XCTAssertTrue(long.hasSuffix(".png"))
    }

    private func sharedFolders() throws -> [URL] {
        try FileManager.default
            .contentsOfDirectory(at: FileManager.default.temporaryDirectory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("share-") }
    }
}
