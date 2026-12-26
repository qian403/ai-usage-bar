import AppKit
import Foundation
import ImageIO
@testable import MenuIcons
import Testing
import UniformTypeIdentifiers
@testable import UsageCore

private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
    let name = "test.menuicon.\(UUID())", defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    try body(defaults)
}
private func withFolder(_ body: (URL) throws -> Void) throws {
    let folder = URL.temporaryDirectory.appending(path: "menuicon-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try body(folder)
}
/// 中間一塊顏色，四周透明；`isFilled` 時填滿。
private func png(_ width: Int, _ height: Int, _ color: CGColor = .black, isFilled: Bool = false, type: UTType = .png) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let all = CGRect(x: 0, y: 0, width: width, height: height)
    context.setFillColor(color)
    context.fill(isFilled ? all : all.insetBy(dx: Double(width) / 4, dy: Double(height) / 4))
    let data = NSMutableData(), file = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(file, context.makeImage()!, nil)
    CGImageDestinationFinalize(file)
    return data as Data
}
private func svg(_ width: Int, _ height: Int, _ body: String) -> Data {
    Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="\#(width)" height="\#(height)" viewBox="0 0 \#(width) \#(height)">\#(body)</svg>"#.utf8)
}
private let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)

@Suite("選單列圖示") struct MenuIconTests {
    /// 沒有設定過的人，更新後看到的不變。
    @Test func defaultIsTheSameIconAsBefore() {
        withDefaults { defaults in
            let icon = MenuIcon.load(from: defaults)
            #expect(icon == MenuIcon() && icon.isShown && icon.kind == .symbol && icon.symbol == "gauge.with.dots.needle.50percent")
            #expect(MenuIcon.symbols.first == icon.symbol && icon.extraProviders(besides: MenuText()).isEmpty)
        }
    }
    @Test func savesChoices() {
        withDefaults { defaults in
            var icon = MenuIcon()
            (icon.isShown, icon.kind, icon.symbol, icon.isTemplate) = (false, .image, "bolt", false)
            icon.save(to: defaults)
            #expect(MenuIcon.load(from: defaults) == icon)
            defaults.set(Data(#"{"kind":"future","symbol":"bolt"}"#.utf8), forKey: "menuIcon")
            #expect(MenuIcon.load(from: defaults).kind == .symbol && MenuIcon.load(from: defaults).symbol == "bolt")
            defaults.set(Data("x".utf8), forKey: "menuIcon")
            #expect(MenuIcon.load(from: defaults) == MenuIcon())
        }
    }
    @Test func iconAndTextAreNeverBothOff() {
        var icon = MenuIcon(), text = MenuText()
        icon.isShown = false
        #expect(!icon.isShown(besides: text) && !icon.isShown(besides: "5h 42%"))
        // 文字關掉、項目全部移除，或項目都沒有資料時，圖示會回來。
        text.isShown = false
        #expect(icon.isShown(besides: text))
        (text.isShown, text.items) = (true, [])
        #expect(icon.isShown(besides: text) && icon.isShown(besides: text.text { _ in nil }))
    }
    @Test func onlyTheRingNeedsOtherProviders() {
        var icon = MenuIcon(), text = MenuText()
        icon.kind = .quota
        #expect(icon.extraProviders(besides: text) == Set(Provider.allCases).subtracting([.claude, .codex]))
        icon.isShown = false
        #expect(icon.extraProviders(besides: text).isEmpty)
        text.isShown = false
        #expect(!icon.extraProviders(besides: text).isEmpty)
    }
    @Test func symbolsAreChecked() {
        #expect(MenuIcon.symbols.allSatisfy(Symbols.isValid) && Set(MenuIcon.symbols).count == MenuIcon.symbols.count)
        for name in ["", " ", "not.a.symbol", "../bolt"] { #expect(!Symbols.isValid(name)) }
    }
    @Test func searchesNamesAndKeywords() {
        let entries = [Symbols.Entry("bolt.fill", keywords: ["energy"]), .init("bolt.heart"), .init("star")]
        #expect(Symbols.search("", in: entries).count == 3)
        #expect(Symbols.search("Bolt fill", in: entries) == ["bolt.fill"] && Symbols.search("energy", in: entries) == ["bolt.fill"])
        #expect(Symbols.search("not.a.symbol", in: entries).isEmpty)
        // 清單讀不到時，完整名稱仍然可用。
        #expect(Symbols.search("star", in: []) == ["star"] && Symbols.search("star", in: entries) == ["star"])
    }
}

@Suite("匯入圖示") struct MenuImageTests {
    private func pixels(_ image: MenuImage) -> [Int] { NSBitmapImageRep(data: image.png).map { [$0.pixelsWide, $0.pixelsHigh] } ?? [] }

    @Test func scalesToTheMenuBar() throws {
        #expect(try pixels(MenuImage(png(512, 512))) == [36, 36])
        #expect(try pixels(MenuImage(png(8, 8))) == [36, 36])
        #expect(try pixels(MenuImage(png(100, 200))) == [18, 36])
        // 太寬的改以寬度為準。
        #expect(try pixels(MenuImage(png(1000, 125))) == [144, 18])
        #expect(MenuImage.icon(try MenuImage(png(512, 512)).png, isTemplate: true)?.size == NSSize(width: 18, height: 18))
    }
    @Test func readsVectors() throws {
        let icon = try MenuImage(svg(10, 20, #"<circle cx="5" cy="10" r="4"/>"#))
        #expect(pixels(icon) == [18, 36] && icon.suitsTemplate)
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 100)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.setFillColor(red)
        context.fill(CGRect(x: 50, y: 25, width: 100, height: 50))
        context.endPDFPage()
        context.closePDF()
        let page = try MenuImage(data as Data)
        #expect(pixels(page) == [72, 36] && !page.suitsTemplate)
    }
    /// 只有去背的單色圖才預設跟著選單列變色，照片或彩色圖會變成一整塊。
    @Test func suggestsTemplates() throws {
        #expect(try MenuImage(png(64, 64)).suitsTemplate)
        #expect(try !MenuImage(png(64, 64, red)).suitsTemplate)
        #expect(try !MenuImage(png(64, 64, isFilled: true)).suitsTemplate)
        #expect(try !MenuImage(png(64, 64, isFilled: true, type: .jpeg)).suitsTemplate)
        let data = try MenuImage(png(64, 64)).png
        #expect(MenuImage.icon(data, isTemplate: true)?.isTemplate == true && MenuImage.icon(data, isTemplate: false)?.isTemplate == false)
    }
    @Test func rejectsWhatCannotBeUsed() throws {
        #expect(throws: MenuImage.Failure.unreadable) { try MenuImage(Data()) }
        #expect(throws: MenuImage.Failure.unreadable) { try MenuImage(Data("not an image".utf8)) }
        #expect(throws: MenuImage.Failure.unreadable) { try MenuImage(png(64, 64).prefix(40)) }
        #expect(throws: MenuImage.Failure.fileTooLarge) { try MenuImage(Data(count: MenuImage.maxBytes + 1)) }
        #expect(throws: MenuImage.Failure.tooManyPixels) { try MenuImage(png(MenuImage.maxPixels + 1, 1, isFilled: true)) }
        #expect(throws: MenuImage.Failure.empty) { try MenuImage(png(64, 64, .clear)) }
        #expect(throws: MenuImage.Failure.empty) { try MenuImage(svg(10, 10, "")) }
        #expect(MenuImage.icon(Data("x".utf8), isTemplate: true) == nil)
    }
    @Test func keepsItsOwnCopy() throws {
        try withFolder { folder in
            let original = folder.appending(path: "a.png"), copy = folder.appending(path: "app/menu-icon.png")
            try png(300, 300).write(to: original)
            try MenuImage(contentsOf: original).write(to: copy)
            try FileManager.default.removeItem(at: original)
            #expect(try MenuImage.icon(Data(contentsOf: copy), isTemplate: true)?.size.height == 18)
            #expect(throws: MenuImage.Failure.unreadable) { try MenuImage(contentsOf: original) }
            #expect(throws: MenuImage.Failure.unreadable) { try MenuImage(contentsOf: folder) }
            #expect(throws: MenuImage.Failure.notSaved) { try MenuImage(png(9, 9)).write(to: copy.appending(path: "x.png")) }
        }
    }
    /// 存在但太大的檔案，不讀內容就拒絕。
    @Test func rejectsLargeFilesBySize() throws {
        try withFolder { folder in
            let file = folder.appending(path: "big.png")
            FileManager.default.createFile(atPath: file.path, contents: nil)
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: UInt64(MenuImage.maxBytes) + 1)
            try handle.close()
            #expect(throws: MenuImage.Failure.fileTooLarge) { try MenuImage(contentsOf: file) }
        }
    }
    @Test func ringFollowsThePercentage() throws {
        func ink(_ percent: Int?) throws -> Double {
            let rep = try #require(QuotaRing.icon(percent).tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            return (0..<rep.pixelsWide).reduce(0) { sum, x in sum + (0..<rep.pixelsHigh).reduce(0) { $0 + (rep.colorAt(x: x, y: $1)?.alphaComponent ?? 0) } }
        }
        let steps = try [nil, 25, 50, 75, 100].map(ink)
        #expect(steps == steps.sorted() && Set(steps).count == 5)
        #expect(try ink(0) == steps[0] && ink(140) == steps[4])
        #expect(QuotaRing.icon(50).isTemplate)
    }
}
