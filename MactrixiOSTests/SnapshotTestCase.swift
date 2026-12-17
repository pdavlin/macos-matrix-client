import Models
import SnapshotTesting
import SwiftUI
import UIKit
import XCTest

/// MATRIX-307: the base of the iOS snapshot tests. A test draws a view in a
/// real window and compares the picture with the reference in
/// `__Snapshots__/<class>/<test>.<light or dark>.png`.
///
/// The references hold for one iOS version, device, and language
/// (`SnapshotRuntime`). Another one skips these tests with a message. In CI a
/// skip fails the snapshot step (`scripts/ios-snapshots.sh check`).
///
/// After a failure, `ios-snapshot-failures/<class>/` has three
/// pictures for the test: `.reference.png`, `.actual.png`, and
/// `.difference.png`. CI uploads that folder. "iOS snapshots" in CLAUDE.md
/// says how to record the references again.
@MainActor
class SnapshotTestCase: XCTestCase {
    /// How much a picture may differ from its reference. The difference of a
    /// pixel is the largest one of its channels (of 255). A picture fails when
    /// more than `strongPixels` differ by more than `strong`, or more than
    /// `weakPixels` by more than `weak`. The first limit finds a small thing
    /// that moves, the second one a large area with a slightly different color.
    ///
    /// Measured on this code: the runs on iOS 27.2, on a Mac and in CI, differ
    /// by 2 at most, so no pixel counts. Between 27.0 and 27.2, fewer than 20
    /// pixels are over each of the two limits. The 8 pt dot of a drawer row is
    /// 124 strong pixels when it moves by 1 pt, and 308 when it moves by 4 pt.
    /// The limits are numbers and not a part of the picture, so they find that
    /// on a full screen. The log has both numbers for each picture.
    enum Tolerance {
        static let strong = 10
        static let strongPixels = 50
        static let weak = 3
        static let weakPixels = 200
    }

    /// The pixels of a picture per point. The phone has 3, and 2 makes the
    /// references half as large in git.
    static let scale: CGFloat = 2

    /// The screen of the iPhone 17.
    static let screen = CGSize(width: 402, height: 874)

    private var window: UIWindow?
    private var timeZone: TimeZone?

    override func setUp() async throws {
        try await super.setUp()
        try XCTSkipUnless(SnapshotRuntime.matchesReferences, SnapshotRuntime.skipReason)
        print("[iOS snapshot run] \(SnapshotRuntime.run)")
        // A time in a picture must not follow the time zone of the Mac. The
        // shared day keeps the time zone of the test that read it first.
        timeZone = NSTimeZone.default
        NSTimeZone.default = .gmt
        CurrentDay.shared.refresh()
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        if let timeZone {
            NSTimeZone.default = timeZone
            CurrentDay.shared.refresh()
        }
        try await super.tearDown()
    }

    /// Compares a part of a screen, at the size it takes on a phone.
    func assertPicture(
        of view: some View,
        _ style: UIUserInterfaceStyle,
        file: StaticString = #filePath,
        testName: String = #function,
        line: UInt = #line
    ) {
        let host = UIHostingController(rootView: view)
        host.safeAreaRegions = []
        // In the middle of a screen, as in the app. A scroll view at the top
        // of a window gets the system's blur of the scroll edge.
        let container = UIViewController()
        container.addChild(host)
        container.view.addSubview(host.view)
        host.didMove(toParent: container)
        let test = TestSite(file: file, testName: testName, line: line)
        guard let window = window(showing: container, style, for: test) else { return }
        // Measured in the window, so the size has the traits of the window and
        // not the text size of the simulator.
        host.view.updateTraitsIfNeeded()
        let space = CGSize(width: Self.screen.width, height: .greatestFiniteMagnitude)
        let frame = CGRect(origin: CGPoint(x: 0, y: 100), size: host.sizeThatFits(in: space))
        host.view.frame = frame
        compare(frame, of: window, style, for: test)
    }

    /// Compares a full screen, with the safe area of the phone.
    func assertScreen(
        of view: some View,
        _ style: UIUserInterfaceStyle,
        textSize: UIContentSizeCategory = .large,
        scrolledToEnd: Bool = false,
        file: StaticString = #filePath,
        testName: String = #function,
        line: UInt = #line
    ) {
        let test = TestSite(file: file, testName: testName, line: line)
        guard let window = window(showing: UIHostingController(rootView: view), style, textSize, for: test) else { return }
        if scrolledToEnd { scrollToEnd(window) }
        compare(CGRect(origin: .zero, size: Self.screen), of: window, style, for: test)
    }

    /// Again and again, because a list measures its rows when they show.
    private func scrollToEnd(_ window: UIWindow) {
        var views: [UIView] = [window]
        while let view = views.popLast() {
            if let list = view as? UICollectionView {
                for _ in 0 ..< 5 {
                    RunLoop.main.run(until: Date.now.addingTimeInterval(0.1))
                    list.contentOffset.y = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height
                }
                return
            }
            views += view.subviews
        }
    }

    private func compare(_ part: CGRect, of window: UIWindow, _ style: UIUserInterfaceStyle, for test: TestSite) {
        let picture = settledPicture(of: part, in: window)
        let name = style == .dark ? "dark" : "light"
        let files = PictureFiles(test: test, name: name)
        files.removeFailure()
        if !files.hasReference {
            files.writeFailure("actual", picture.pngData())
            files.log("failed", "no reference")
        }
        assertSnapshot(
            of: picture,
            as: strategy(files),
            named: name,
            file: test.file,
            testName: test.testName,
            line: test.line
        )
    }

    // MARK: - The picture

    /// The controller in a real window, which gives the glass, the toolbar,
    /// and the safe area. `CALayer.render`, the default of the library, leaves
    /// them out. The appearance and the text size are fixed, so they do not
    /// come from the simulator.
    private func window(
        showing controller: UIViewController,
        _ style: UIUserInterfaceStyle,
        _ textSize: UIContentSizeCategory = .large,
        for test: TestSite
    ) -> UIWindow? {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            XCTFail("the test host has no window scene", file: test.file, line: test.line)
            return nil
        }
        let window = UIWindow(windowScene: scene)
        self.window = window
        window.frame = CGRect(origin: .zero, size: Self.screen)
        window.windowLevel = .alert
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = textSize
        window.rootViewController = controller
        window.isHidden = false
        window.layoutIfNeeded()
        return window
    }

    /// Draws the window until two pictures in a row are the same, 5 seconds
    /// at most, so a slow machine does not give a picture of a change that
    /// still runs.
    private func settledPicture(of part: CGRect, in window: UIWindow) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = Self.scale
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(bounds: part, format: format)
        let deadline = Date.now.addingTimeInterval(5)
        var last: UIImage?
        while true {
            RunLoop.main.run(until: Date.now.addingTimeInterval(0.2))
            let image = renderer.image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            if let last, PictureDifference(last, image)?.pixels(over: 2) == 0 || Date.now > deadline {
                return image
            }
            last = image
        }
    }

    // MARK: - The comparison

    /// The comparison with the tolerance, which also writes the three
    /// pictures of a failure.
    private func strategy(_ files: PictureFiles) -> Snapshotting<UIImage, UIImage> {
        let exact = Diffing<UIImage>.image(scale: Self.scale)
        let diffing = Diffing<UIImage>.diff(toData: exact.toData, fromData: exact.fromData) { reference, actual in
            let difference = PictureDifference(reference, actual)
            let isPermitted = difference.map {
                $0.pixels(over: Tolerance.strong) <= Tolerance.strongPixels && $0.pixels(over: Tolerance.weak) <= Tolerance.weakPixels
            } ?? false
            let result = difference?.summary ?? "the size is \(actual.size), the reference has \(reference.size)"
            files.log(isPermitted ? "passed" : "failed", result)
            if isPermitted { return nil }
            guard let (_, attachments) = exact.diffV2(reference, actual) else { return nil }
            for case let .data(data, name) in attachments {
                files.writeFailure(name == "failure.png" ? "actual" : String(name.dropLast(4)), data)
            }
            return ("\(result). This run is \(SnapshotRuntime.run). Pictures: \(files.failures.path)", attachments)
        }
        return Snapshotting(pathExtension: "png", diffing: diffing)
    }
}

/// Where a test calls the comparison.
private struct TestSite {
    let file: StaticString
    let testName: String
    let line: UInt
}

/// Where the pictures of one test are.
private struct PictureFiles {
    /// `ios-snapshot-failures/<class>`, in the checkout.
    let failures: URL
    private let reference: URL
    private let stem: String

    init(test: TestSite, name: String) {
        let source = URL(fileURLWithPath: "\(test.file)")
        let tests = source.deletingLastPathComponent()
        let testClass = source.deletingPathExtension().lastPathComponent
        stem = "\(test.testName.replacingOccurrences(of: "()", with: "")).\(name)"
        failures = tests.deletingLastPathComponent().appending(path: "ios-snapshot-failures/\(testClass)")
        reference = tests.appending(path: "__Snapshots__/\(testClass)/\(stem).png")
    }

    var hasReference: Bool {
        FileManager.default.fileExists(atPath: reference.path)
    }

    /// One line for each picture, also when it passes. The script shows them.
    func log(_ result: String, _ message: String) {
        print("[iOS snapshot] \(result) \(failures.lastPathComponent)/\(stem): \(message)")
        fflush(stdout)
    }

    func writeFailure(_ kind: String, _ data: Data?) {
        try? FileManager.default.createDirectory(at: failures, withIntermediateDirectories: true)
        try? data?.write(to: failure(kind))
    }

    func removeFailure() {
        for kind in ["reference", "actual", "difference"] {
            try? FileManager.default.removeItem(at: failure(kind))
        }
    }

    private func failure(_ kind: String) -> URL {
        failures.appending(path: "\(stem).\(kind).png")
    }
}

/// Compares two pictures on the CPU, so the result does not follow the GPU.
private struct PictureDifference {
    /// The number of pixels for each difference from 0 to 255: the largest
    /// one of the pixel's channels.
    private var counts = [Int](repeating: 0, count: 256)

    /// Nil when the sizes differ.
    init?(_ first: UIImage, _ second: UIImage) {
        guard let one = Self.bytes(of: first), let two = Self.bytes(of: second), one.width == two.width,
              one.data.count == two.data.count
        else { return nil }
        if one.data == two.data {
            counts[0] = one.data.count / 4
            return
        }
        one.data.withUnsafeBufferPointer { one in
            two.data.withUnsafeBufferPointer { two in
                // A `while` loop: much faster than `for` in a debug build.
                var pixel = 0
                while pixel < one.count {
                    let red = abs(Int(one[pixel]) - Int(two[pixel]))
                    let green = abs(Int(one[pixel + 1]) - Int(two[pixel + 1]))
                    let blue = abs(Int(one[pixel + 2]) - Int(two[pixel + 2]))
                    counts[max(red, green, blue)] += 1
                    pixel += 4
                }
            }
        }
    }

    /// The number of pixels that differ by more than `channel`.
    func pixels(over channel: Int) -> Int {
        counts[(channel + 1)...].reduce(0, +)
    }

    var summary: String {
        typealias Tolerance = SnapshotTestCase.Tolerance
        return """
        \(pixels(over: Tolerance.strong)) strong pixels (\(Tolerance.strongPixels) permitted), \
        \(pixels(over: Tolerance.weak)) weak (\(Tolerance.weakPixels) permitted), \
        largest difference \(counts.lastIndex { $0 > 0 } ?? 0)
        """
    }

    /// The picture as 4 bytes (RGBA, sRGB) for each pixel.
    private static func bytes(of image: UIImage) -> (data: [UInt8], width: Int)? {
        guard let image = image.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let isDrawn = data.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        return isDrawn ? (data, image.width) : nil
    }
}

/// The iOS version, device, and language of the references.
/// `scripts/ios-snapshots.sh` reads the version, the build, and the device from
/// this file.
@MainActor
enum SnapshotRuntime {
    static let systemVersion = "27.2"
    /// Only for the log: another build of this version can draw differently.
    static let build = "24B8117"
    static let deviceName = "iPhone 17"

    static var matchesReferences: Bool {
        runSystemVersion == systemVersion && runDeviceName == deviceName && isEnglishUS && hasDefaultDisplay
    }

    static var skipReason: String {
        """
        the iOS snapshot references are from iOS \(systemVersion) on \(deviceName) in en_US, \
        with a 12-hour clock and the default display settings (contrast, bold text, transparency), \
        this run is \(run). To get the runtime: xcodebuild -downloadPlatform iOS -buildVersion \(systemVersion)
        """
    }

    /// The version with its build, as two builds of one version can draw
    /// differently.
    static var run: String {
        let version = ProcessInfo.processInfo.operatingSystemVersionString
        return "iOS \(version) on \(runDeviceName ?? "no simulator") in \(Locale.current.identifier)"
    }

    /// The app formats its dates and times with the locale of the process, and
    /// a test cannot change that. The scheme and the script set it at launch.
    private static var isEnglishUS: Bool {
        let locale = Locale.current
        return locale.language.languageCode == .english && locale.region == .unitedStates && locale.hourCycle == .oneToTwelve
    }

    /// No trait of a window changes these settings for all the colors.
    private static var hasDefaultDisplay: Bool {
        !UIAccessibility.isDarkerSystemColorsEnabled && !UIAccessibility.isBoldTextEnabled
            && !UIAccessibility.isReduceTransparencyEnabled
    }

    private static var runSystemVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion)"
    }

    private static var runDeviceName: String? {
        ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]
    }
}
