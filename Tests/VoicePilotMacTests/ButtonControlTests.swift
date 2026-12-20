import XCTest
import AppKit
import VoicePilotCore
@testable import VoicePilotMac

@MainActor
private final class Tour: NSObject {
    var clicks = [String]()
    lazy var advance = NSButton(title:"Next", target:self, action:#selector(press))
    lazy var learn = NSButton(title:"Learn more", target:self, action:#selector(press))
    @objc func press(_ sender:NSButton) {
        clicks.append(sender.title)
        if sender === advance { advance.title = "Done" }
    }
    func resolve(_ request: ButtonRequest, executor: ActionExecutor) async -> ButtonControl.Result {
        ButtonControl.choose(request, from: [advance,learn].map { button in
            ButtonControl.Target(title:button.title, point:.zero, source:"fixture",
                valid:{ button.isEnabled && request.matches(button.title) },
                press:{ button.performClick(nil); return true })
        })
    }
}

@MainActor
final class ButtonControlTests: XCTestCase {
    private func isolated(_ test: @MainActor () async -> Void) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let log = DebugLog(directory:folder)
        defer {
            log.flush()
            try? FileManager.default.removeItem(at:folder)
        }
        await DebugLog.$shared.withValue(log) { await test() }
    }

    func testTypedCommandChangesAppKitDialogBeforeNextRequest() async {
        await isolated {
            _ = NSApplication.shared
            let tour = Tour()
            let coordinator = VoicePilotCoordinator(startDesktopServices:false)
            coordinator.uxSettings.guideMeEnabled = false
            coordinator.buttonResolver = tour.resolve
            await coordinator.ingestInstruction("Next", channel:.typed)
            XCTAssertEqual(tour.clicks, ["Next"])
            XCTAssertEqual(tour.advance.title,"Done")
            XCTAssertEqual(coordinator.statusLine,"Clicked Next")
            await coordinator.ingestInstruction("click on the Done button", channel:.typed)
            XCTAssertEqual(tour.clicks, ["Next","Done"])
            await coordinator.ingestInstruction("Learn more", channel:.typed)
            XCTAssertEqual(tour.clicks, ["Next","Done","Learn more"])
        }
    }

    func testOtherButtonsUseFreshControlsAcrossApps() async {
        await isolated {
            let coordinator = VoicePilotCoordinator(startDesktopServices:false)
            coordinator.uxSettings.guideMeEnabled = false
            var pressed = [String]()
            for (spoken,label) in [("Show more", "Show More"), ("Click 7", "7"), ("click Get Info", "Get Info"),
                                  ("Click Bold","Bold"), ("Add Slide", "Add Slide"), ("Shape","Shape"),
                                  ("Press Zoom In", "Zoom In"), ("Not now", "Not Now")] {
                coordinator.buttonResolver = { request,_ in
                    ButtonControl.choose(request,from:[label,"Help"].map { title in
                        .init(title:title,point:.zero,source:"fixture",valid:{ true },press:{pressed.append(title);return true})
                    })
                }
                await coordinator.ingestInstruction(spoken,channel:.typed)
                XCTAssertEqual(pressed.last,label,spoken)
            }
            XCTAssertEqual(pressed.count,8)
        }
    }

    func testStopsForStaleTargetsFailureGuideAndStop() async {
        await isolated {
            let coordinator = VoicePilotCoordinator(startDesktopServices:false)
            coordinator.uxSettings.guideMeEnabled = false
            var count = 0
            for scenario in ["stale","guide","stop","failure"] {
                coordinator.uxSettings.guideMeEnabled = scenario == "guide"
                coordinator.buttonResolver = { [weak coordinator] _,_ in
                    if scenario == "stop" { coordinator?.stopCurrentTask() }
                    return .found(.init(title:"Next", point:.zero, source:"fixture",
                        valid:{scenario != "stale"}, press:{count += 1; return false}))
                }
                await coordinator.ingestInstruction("Next",channel:.typed)
                XCTAssertEqual(count,scenario == "failure" ? 1 : 0,scenario)
            }
            XCTAssertTrue(coordinator.statusLine.contains("Couldn’t activate"))
            coordinator.buttonResolver = { _,_ in .missing }
            await coordinator.ingestInstruction("Next",channel:.typed)
            XCTAssertTrue(coordinator.statusLine.contains("couldn’t verify"))
        }
    }

    func testNoAmbiguousOrDisabledClick() async throws {
        let target = ButtonControl.Target(title:"Next",point:.zero,source:"fixture",valid:{true},press:{true})
        let request = try XCTUnwrap(ButtonRequest("next"))
        guard case .blocked = ButtonControl.choose(request, from:[target,target]) else { return XCTFail("duplicate") }
        guard case .blocked = ButtonControl.choose(request, from:[], disabled:true) else { return XCTFail("disabled") }
        guard case .missing = ButtonControl.choose(try XCTUnwrap(ButtonRequest("Next step")),from:[target]) else { return XCTFail("substring") }
    }

    func testLocalVisionReadsTwoDrawnControlsAtRetinaScale() async throws {
        _ = NSApplication.shared
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:960,pixelsHigh:480,bitsPerSample:8,
            samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bitmap)
        NSColor.darkGray.setFill()
        NSRect(x:0,y:0,width:960,height:480).fill()
        for (text,x) in [("Learn more",480),("Next",780)] {
            let box = CGRect(x:x-20,y:44,width: text == "Next" ? 115 : 216,height:64)
            NSColor.black.setFill()
            NSBezierPath(roundedRect:box,xRadius:10,yRadius:10).fill()
            (text as NSString).draw(at:NSPoint(x:x,y:58),withAttributes:[.font:NSFont.systemFont(ofSize:32,weight:.medium),.foregroundColor:NSColor.white])
        }
        NSGraphicsContext.restoreGraphicsState()
        let frame = CGRect(x:-500,y:110,width:480,height:240)
        let lines = DialogVision.recognize(try XCTUnwrap(bitmap.cgImage),frame:frame,accurate:true)
        let request = try XCTUnwrap(ButtonRequest("Next"))
        let point = try XCTUnwrap(DialogVision.locate(request,in:lines,bounds:frame,modal:false),lines.map(\.text).description)
        XCTAssertEqual(point.x,-91,accuracy:9)
        XCTAssertEqual(point.y,312,accuracy:9)
        XCTAssertNil(DialogVision.locate(request,in:lines+lines,bounds:frame,modal:true))
        XCTAssertNil(DialogVision.locate(request,in:lines.filter{request.matches($0.text)},bounds:frame,modal:false))
        XCTAssertNil(DialogVision.locate(request,in:lines,bounds:.zero,modal:true))
    }
}
