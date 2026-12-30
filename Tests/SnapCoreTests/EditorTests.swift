import Foundation
import Testing
@testable import SnapCore

private func near(_ a: UnitRect, _ b: UnitRect) -> Bool {
    abs(a.x - b.x) < 1e-9 && abs(a.y - b.y) < 1e-9 && abs(a.width - b.width) < 1e-9 && abs(a.height - b.height) < 1e-9
}

@Suite struct EditorTests {
    private func drag(_ s: inout EditorSession, _ from: (Double, Double), _ to: (Double, Double)) {
        s.begin(x: from.0, y: from.1, reachX: 0.02, reachY: 0.02)
        s.move(x: to.0, y: to.1)
        s.end()
    }

    @Test func cropResizesFromACornerAndAnEdge() {
        var s = EditorSession(edit: Edit())
        drag(&s, (0, 0), (0.2, 0.1))
        #expect(near(s.edit.crop, UnitRect(x: 0.2, y: 0.1, width: 0.8, height: 0.9)))
        drag(&s, (1, 0.5), (0.7, 0.9))
        #expect(near(s.edit.crop, UnitRect(x: 0.2, y: 0.1, width: 0.5, height: 0.9)))
    }

    @Test func cropMovesInsideTheFrameOnly() {
        var s = EditorSession(edit: Edit(crop: UnitRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)))
        drag(&s, (0.4, 0.4), (3, -3))
        #expect(near(s.edit.crop, UnitRect(x: 0.5, y: 0, width: 0.5, height: 0.5)))
    }

    @Test func cropNeverTurnsInsideOut() {
        var s = EditorSession(edit: Edit())
        drag(&s, (1, 1), (-1, -1))
        #expect(near(s.edit.crop, UnitRect(x: 0, y: 0, width: 0.05, height: 0.05)))
    }

    @Test func maskIsDrawnMovedAndDeleted() throws {
        var s = EditorSession(edit: Edit())
        s.tool = .mask
        drag(&s, (0.6, 0.6), (0.4, 0.3))
        #expect(s.edit.masks.count == 1)
        #expect(near(s.edit.masks[0].rect, UnitRect(x: 0.4, y: 0.3, width: 0.2, height: 0.3)))
        #expect(s.selectedMask == s.edit.masks[0].id)
        drag(&s, (0.5, 0.45), (0.6, 0.55))
        #expect(near(s.edit.masks[0].rect, UnitRect(x: 0.5, y: 0.4, width: 0.2, height: 0.3)))
        s.deleteMask()
        #expect(s.edit.masks.isEmpty)
        #expect(s.selectedMask == nil)
    }

    @Test func aClickMakesNoMask() {
        var s = EditorSession(edit: Edit())
        s.tool = .mask
        drag(&s, (0.5, 0.5), (0.502, 0.502))
        #expect(s.edit.masks.isEmpty)
        #expect(s.selectedMask == nil)
    }

    @Test func logoMovesAndResizesInsideTheCropWithItsProportions() throws {
        let crop = UnitRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        var s = EditorSession(edit: Edit(crop: crop, logo: LogoPlacement(x: 0, y: 0, width: 0.4)), logoAspect: 0.5)
        s.tool = .logo
        #expect(near(try #require(s.logoRect), UnitRect(x: 0.2, y: 0.2, width: 0.2, height: 0.1)))
        drag(&s, (0.3, 0.25), (5, 5))
        #expect(near(try #require(s.logoRect), UnitRect(x: 0.5, y: 0.6, width: 0.2, height: 0.1)))
        drag(&s, (0.5, 0.6), (0.3, 0.6))
        #expect(near(try #require(s.logoRect), UnitRect(x: 0.3, y: 0.5, width: 0.4, height: 0.2)))
        drag(&s, (0.3, 0.5), (-5, -5))
        let r = try #require(s.logoRect)
        #expect(near(r, UnitRect(x: 0.2, y: 0.45, width: 0.5, height: 0.25)))
    }

    @Test func shrinkingTheCropKeepsTheLogoInside() throws {
        var s = EditorSession(edit: Edit(logo: LogoPlacement(x: 0.5, y: 0.5, width: 0.5)), logoAspect: 1)
        drag(&s, (0.5, 1), (0.5, 0.2))
        let r = try #require(s.logoRect), c = s.edit.crop
        #expect(r.x >= c.x - 1e-9 && r.y >= c.y - 1e-9 && r.maxX <= c.maxX + 1e-9 && r.maxY <= c.maxY + 1e-9)
        #expect(abs(r.height / r.width - 1) < 1e-9)
    }

    @Test func theLogoShownIsTheLogoRendered() throws {
        // The editor's rectangle and the pipeline's pixels must agree.
        let frame = SyntheticFrameSource.quadrants(width: 400, height: 200)!, logo = solid(60, 30, 1, 0, 1)
        let crop = UnitRect(x: 0.25, y: 0, width: 0.5, height: 1)
        let aspect = LogoGeometry(frame: CGSize(width: 400, height: 200), logo: CGSize(width: 60, height: 30)).aspect
        let s = EditorSession(edit: Edit(crop: crop, logo: LogoPlacement(x: 0.25, y: 0.5, width: 0.5)), logoAspect: aspect)
        let r = try #require(s.logoRect)
        let p = Pixels(try Pipeline.render(frame, edit: s.edit, logo: logo))
        let left = Int((r.x - crop.x) * 400), top = Int(r.y * 200), right = Int((r.maxX - crop.x) * 400), bottom = Int(r.maxY * 200)
        #expect((left, top, right, bottom) == (50, 100, 150, 150))
        #expect(p[left + 1, top + 1] == [255, 0, 255])
        #expect(p[right - 2, bottom - 2] == [255, 0, 255])
        #expect(p[left - 2, top + 5] != [255, 0, 255])
        #expect(p[left + 5, bottom + 2] != [255, 0, 255])
    }

    @Test func arrowKeysNudgeTheSelection() {
        var s = EditorSession(edit: Edit(masks: [Mask(rect: UnitRect(x: 0.1, y: 0.1, width: 0.1, height: 0.1))]))
        s.tool = .mask
        s.nudge(x: 0.1, y: 0)
        #expect(s.edit.masks[0].rect.x == 0.1)
        s.selectedMask = s.edit.masks[0].id
        s.nudge(x: 0.1, y: 0)
        #expect(abs(s.edit.masks[0].rect.x - 0.2) < 1e-9)
    }
}
