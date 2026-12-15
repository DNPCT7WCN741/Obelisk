import XCTest
@testable import Obelisk

final class VRControlsTests: XCTestCase {
    @MainActor
    func testOverlayAndDragDefaultsAndSavedBindings() throws {
        let name = "com.zagrios.obelisk.tests.vr-controls.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let library = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let locations = ObeliskLocations.of(library: library)
        let vr = VRModel(locations: locations, defaults: defaults)
        XCTAssertEqual(vr.overlayShortcut, .doubleTapY)
        XCTAssertEqual(vr.spaceDragMode, .off)

        // These values also go over the wire to VRmin. Keep legacy choices stable.
        let shortcuts: [String: VROverlayShortcut] = [
            "menu2x": .doubleTapMenu, "watchOnly": .watchOnly, "y2x": .doubleTapY, "x2x": .doubleTapX
        ]
        for (raw, binding) in shortcuts {
            vr.overlayShortcut = binding
            XCTAssertEqual(defaults.string(forKey: "obelisk.vr.overlay.shortcut"), raw)
            XCTAssertEqual(VRModel(locations: locations, defaults: defaults).overlayShortcut, binding)
        }
        let drag: [VRSpaceDragMode] = [.off, .leftStick, .rightStick, .leftGripX, .rightGripA]
        for (raw, binding) in drag.enumerated() {
            vr.spaceDragMode = binding
            XCTAssertEqual(defaults.object(forKey: "obelisk.vr.spaceDragMode") as? Int, raw)
            XCTAssertEqual(VRModel(locations: locations, defaults: defaults).spaceDragMode, binding)
        }
    }
}
