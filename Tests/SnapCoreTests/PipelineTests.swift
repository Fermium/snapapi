import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SnapCore

@Suite struct PipelineTests {
    let frame = SyntheticFrameSource.quadrants(width: 200, height: 100)!

    @Test func untouchedFrameKeepsItsSizeAndOrientation() throws {
        let p = Pixels(try Pipeline.render(frame, edit: Edit()))
        #expect((p.width, p.height) == (200, 100))
        #expect(p[10, 10] == red)
        #expect(p[190, 10] == green)
        #expect(p[10, 90] == blue)
        #expect(p[190, 90] == white)
    }

    /// Red, green, blue and white from the top left, turned clockwise.
    @Test(arguments: [(0, 200, [red, green, blue, white]), (1, 100, [blue, red, white, green]), (2, 200, [white, blue, green, red]), (3, 100, [green, white, red, blue])])
    func turns(_ turns: Int, _ width: Int, _ corners: [[Int]]) throws {
        let p = Pixels(try Pipeline.render(frame, edit: Edit(turns: turns)))
        #expect((p.width, p.height) == (width, 300 - width))
        let r = p.width - 1, b = p.height - 1
        #expect([p[0, 0], p[r, 0], p[0, b], p[r, b]] == corners)
        // Sharp in the middle: nothing blended or shifted by a pixel.
        let x = p.width / 2, y = p.height / 2
        #expect([p[x - 1, y - 1], p[x, y - 1], p[x - 1, y], p[x, y]] == corners)
    }

    /// Editing and then turning gives the same picture as turning the finished one.
    @Test(arguments: 1...3) func cropAndMasksTurnAlong(_ turns: Int) throws {
        let edit = Edit(crop: UnitRect(x: 0.2, y: 0.1, width: 0.7, height: 0.8), masks: [Mask(rect: UnitRect(x: 0.4, y: 0.2, width: 0.3, height: 0.5))])
        var turned = edit
        turned.turn(to: turns)
        let want = Pixels(try #require(Pipeline.turned(try Pipeline.render(frame, edit: edit), turns))), got = Pixels(try Pipeline.render(frame, edit: turned))
        #expect((got.width, got.height) == (want.width, want.height))
        #expect((0..<got.height).allSatisfy { y in (0..<got.width).allSatisfy { got[$0, y] == want[$0, y] } })
        turned.turn(to: 4)
        #expect(turned.turns == 0 && abs(turned.crop.x - 0.2) < 1e-9 && abs(turned.masks[0].rect.maxY - 0.7) < 1e-9)
    }

    @Test func turnsAreSaved() throws {
        let edit = Edit(turns: 3, masks: [Mask(rect: .full)])
        #expect(try JSONDecoder().decode(Edit.self, from: JSONEncoder().encode(edit)) == edit)
    }

    @Test func cropTakesTheRightPart() throws {
        let p = Pixels(try Pipeline.render(frame, edit: Edit(crop: UnitRect(x: 0.25, y: 0.5, width: 0.5, height: 0.5))))
        #expect((p.width, p.height) == (100, 50))
        #expect(p[0, 0] == blue)
        #expect(p[49, 49] == blue)
        #expect(p[50, 0] == white)
    }

    @Test func cropOutsideTheFrameIsPulledIn() throws {
        let p = Pixels(try Pipeline.render(frame, edit: Edit(crop: UnitRect(x: 0.9, y: 0.9, width: 5, height: 5))))
        #expect((p.width, p.height) == (20, 10))
        let tiny = try Pipeline.render(frame, edit: Edit(crop: UnitRect(x: 1, y: 1, width: 0, height: 0)))
        #expect((tiny.width, tiny.height) == (1, 1))
        let odd = try Pipeline.render(frame, edit: Edit(crop: UnitRect(x: .nan, y: 0, width: 1, height: 1)))
        #expect(odd.width == 200)
    }

    @Test func maskIsSolidAndExact() throws {
        let p = Pixels(try Pipeline.render(frame, edit: Edit(masks: [Mask(rect: UnitRect(x: 0.1, y: 0.1, width: 0.2, height: 0.3))])))
        for (x, y) in [(20, 10), (59, 10), (20, 39), (59, 39), (40, 25)] { #expect(p[x, y] == black) }
        for (x, y) in [(19, 10), (60, 10), (20, 9), (20, 40)] { #expect(p[x, y] == red) }
    }

    @Test func maskCoversPartialPixels() throws {
        // 20.4 to 40.2 across must cover pixels 20 to 40 completely.
        let p = Pixels(try Pipeline.render(frame, edit: Edit(masks: [Mask(rect: UnitRect(x: 0.102, y: 0.104, width: 0.099, height: 0.1))])))
        #expect(p[20, 10] == black)
        #expect(p[40, 20] == black)
        #expect(p[19, 15] == red)
        #expect(p[41, 15] == red)
    }

    @Test func maskStaysOnTheSceneWhenCropped() throws {
        let mask = Mask(rect: UnitRect(x: 0.5, y: 0.5, width: 0.1, height: 0.2))
        let p = Pixels(try Pipeline.render(frame, edit: Edit(crop: UnitRect(x: 0.4, y: 0.4, width: 0.6, height: 0.6), masks: [mask])))
        // On the frame the mask starts at 100, 50. The crop starts at 80, 40.
        #expect(p[20, 10] == black)
        #expect(p[39, 29] == black)
        #expect(p[19, 10] == blue)
        #expect(p[40, 10] == white)
    }

    @Test func maskOutsideTheCropChangesNothing() throws {
        let p = Pixels(try Pipeline.render(frame, edit: Edit(crop: UnitRect(x: 0, y: 0, width: 0.5, height: 0.5), masks: [Mask(rect: UnitRect(x: 0.6, y: 0.6, width: 0.2, height: 0.2))])))
        #expect(p[99, 49] == red)
        #expect(p[0, 0] == red)
    }

    @Test func logoIsPlacedOnTheCropAndKeepsItsProportions() throws {
        let logo = solid(40, 20, 1, 0, 1)
        let edit = Edit(crop: UnitRect(x: 0, y: 0, width: 0.5, height: 1), logo: LogoPlacement(x: 0.1, y: 0.2, width: 0.4))
        let p = Pixels(try Pipeline.render(frame, edit: edit, logo: logo))
        // The crop is 100 x 100, so the logo covers 10 to 50 across and 20 to 40 down.
        #expect(p[11, 21] == [255, 0, 255])
        #expect(p[48, 38] == [255, 0, 255])
        #expect(p[8, 30] == red)
        #expect(p[52, 30] == red)
        #expect(p[30, 42] == red)
    }

    @Test func logoGoesOverMasksAndItsClearPartsShowThePicture() throws {
        let c = Pipeline.context(20, 20, alpha: .premultipliedLast)!
        c.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 1, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 10, height: 20))
        let edit = Edit(masks: [Mask(rect: UnitRect(x: 0, y: 0, width: 0.1, height: 1))], logo: LogoPlacement(x: 0, y: 0, width: 0.5))
        let p = Pixels(try Pipeline.render(frame, edit: edit, logo: c.makeImage()!))
        #expect(p[5, 20] == [0, 255, 255])
        #expect(p[80, 20] == red)
    }

    /// Off Swift's shared threads, like the app does it. Apple's AVIF encoder needs one of them itself: with an encode waiting
    /// on each, as on a CI Mac with three, it never finishes.
    private func encoded(_ image: CGImage, _ encoding: Encoding) async throws -> Data { try await blocking { try Pipeline.encode(image, encoding) } }

    @Test(arguments: ImageFormat.allCases) func everyFormatDecodesToTheRightSizeAndPicture(_ format: ImageFormat) async throws {
        // Odd sizes on purpose: chroma subsampling must not round them.
        let source = SyntheticFrameSource.quadrants(width: 321, height: 181)!
        let data = try await encoded(source, Encoding(format: format, quality: 0.8))
        let read = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let expected = ["jpeg": "public.jpeg", "png": "public.png", "avif": "public.avif", "webp": "org.webmproject.webp"][format.rawValue]
        #expect(CGImageSourceGetType(read) as String? == expected)
        let p = Pixels(try #require(Pipeline.decode(data)))
        #expect((p.width, p.height) == (321, 181))
        #expect(p.isNear(40, 40, red))
        #expect(p.isNear(280, 40, green))
        #expect(p.isNear(40, 140, blue))
        #expect(p.isNear(280, 140, white))
    }

    @Test(arguments: [ImageFormat.jpeg, .avif, .webp]) func lowerQualityIsSmaller(_ format: ImageFormat) async throws {
        let c = Pipeline.context(400, 300, alpha: .noneSkipLast)!
        var seed: UInt64 = 7
        for _ in 0..<600 {
            func next() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 40) / Double(1 << 24) }
            c.setFillColor(CGColor(srgbRed: next(), green: next(), blue: next(), alpha: 1))
            c.fill(CGRect(x: next() * 400, y: next() * 300, width: 40, height: 30))
        }
        let image = c.makeImage()!
        let low = try await encoded(image, Encoding(format: format, quality: 0.2)).count
        let high = try await encoded(image, Encoding(format: format, quality: 0.95)).count
        #expect(low < high * 3 / 4)
    }

    @Test func webpRefusesPicturesItCannotHold() {
        #expect(throws: PipelineError.cannotEncode(.webp)) { try Pipeline.encode(solid(16_384, 1, 0, 0, 0), Encoding(format: .webp)) }
    }

    @Test func encodedFilesCarryNoCameraMetadata() async throws {
        for format in ImageFormat.allCases {
            let data = try await encoded(frame, Encoding(format: format))
            let source = CGImageSourceCreateWithData(data as CFData, nil)!
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
            #expect(properties[kCGImagePropertyGPSDictionary as String] == nil)
            #expect(properties[kCGImagePropertyMakerAppleDictionary as String] == nil)
        }
    }

    @Test func onlyPNGLogosAreAccepted() throws {
        #expect(try Pipeline.logo(from: Pipeline.encode(frame, Encoding(format: .png))).width == 200)
        #expect(throws: PipelineError.badLogo) { try Pipeline.logo(from: Pipeline.encode(frame, Encoding(format: .jpeg))) }
        #expect(throws: PipelineError.badLogo) { try Pipeline.logo(from: Data("hello".utf8)) }
    }

    @Test func thumbnailFitsItsBox() {
        let t = Pipeline.thumbnail(SyntheticFrameSource.quadrants(width: 1920, height: 1080)!, longest: 320)!
        #expect((t.width, t.height) == (320, 180))
    }
}
