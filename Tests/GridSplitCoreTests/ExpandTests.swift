import XCTest
@testable import GridSplitCore

final class ExpandTests: XCTestCase {
    // MARK: Geometry

    func testNarrowTileExpandsLeftAndRight() {
        // Tile 9 from the user's collage: a tall skinny slice, about 1:4.
        let p = ExpandMath.plan(tileWidth: 320, tileHeight: 1000)
        XCTAssertEqual(p.direction, .horizontal)
        XCTAssertEqual(p.canvasWidth, 720); XCTAssertEqual(p.canvasHeight, 1280)
        XCTAssertEqual(p.placed.height, 1280)
        XCTAssertEqual(p.placed.width, 409)                    // Int(320 * 1.28) = 409
        XCTAssertEqual(p.padTop, 0); XCTAssertEqual(p.padBottom, 0)
        XCTAssertEqual(p.padLeft, (720 - 409) / 2)
        XCTAssertEqual(p.padLeft + p.placed.width + p.padRight, 720)
        XCTAssertTrue(abs(p.padLeft - p.padRight) <= 1)
        XCTAssertTrue(p.overlapLeft && p.overlapRight)
        XCTAssertFalse(p.overlapTop || p.overlapBottom)
        XCTAssertEqual(p.featherEdges, [.left, .right])
    }

    func testWideTileExpandsTopAndBottom() {
        let p = ExpandMath.plan(tileWidth: 1200, tileHeight: 800)
        XCTAssertEqual(p.direction, .vertical)
        XCTAssertEqual(p.placed.width, 720)
        XCTAssertEqual(p.placed.height, 480)
        XCTAssertEqual(p.padLeft, 0); XCTAssertEqual(p.padRight, 0)
        XCTAssertEqual(p.padTop, 400); XCTAssertEqual(p.padBottom, 400)
        XCTAssertTrue(p.overlapTop && p.overlapBottom)
        XCTAssertFalse(p.overlapLeft || p.overlapRight)
        XCTAssertEqual(p.featherEdges, [.top, .bottom])
    }

    func testNearNineSixteenNeedsNoAI() {
        XCTAssertFalse(ExpandMath.needsExpand(width: 1080, height: 1920))
        XCTAssertFalse(ExpandMath.needsExpand(width: 540, height: 1000))   // 0.96 of 9:16
        XCTAssertFalse(ExpandMath.needsExpand(width: 590, height: 1000))   // 1.049
        XCTAssertTrue(ExpandMath.needsExpand(width: 520, height: 1000))    // 0.924
        XCTAssertTrue(ExpandMath.needsExpand(width: 600, height: 1000))    // 1.067
        XCTAssertEqual(ExpandMath.plan(tileWidth: 1080, tileHeight: 1920).direction, .none)
    }

    func testSideFractionsMakeExactNineSixteen() {
        let f = ExpandMath.sideFractions(tileWidth: 320, tileHeight: 1000)
        let total = 320 * (1 + f.l + f.r)
        XCTAssertEqual(total / 1000, 9.0 / 16.0, accuracy: 1e-9)
        XCTAssertEqual(f.t, 0); XCTAssertEqual(f.b, 0)
        let g = ExpandMath.sideFractions(tileWidth: 1200, tileHeight: 800)
        XCTAssertEqual(1200 / (800 * (1 + g.t + g.b)), 9.0 / 16.0, accuracy: 1e-9)
        let pf = ExpandMath.placedFraction(l: f.l, t: 0, r: f.r, b: 0)
        XCTAssertEqual(pf.height, 1); XCTAssertEqual(pf.x + pf.width / 2, 0.5, accuracy: 1e-9)
    }

    func testAlignedDrawRectPutsTileOnTarget() {
        let p = ExpandMath.plan(tileWidth: 320, tileHeight: 1000)
        // Output 1080 x 1920, sharp original drawn at its fit rect.
        let fr = CropMath.fitRect(srcWidth: 320, srcHeight: 1000, outWidth: 1080, outHeight: 1920)
        let target = Rect(x: Double(fr.x), y: Double(fr.y), width: Double(fr.width), height: Double(fr.height))
        let r = ExpandMath.alignedDrawRect(aiWidth: 720, aiHeight: 1280, placedFraction: p.placedFraction, target: target)
        XCTAssertEqual(r.height, 1920, accuracy: 0.01)          // scale 1.5, no stretching
        XCTAssertEqual(r.width, 1080, accuracy: 0.01)
        // The answer's tile spot lands on the target, to well under a pixel vertically and within about a pixel horizontally.
        let s = r.width / 720
        XCTAssertEqual(r.x + Double(p.placed.x) * s, target.x, accuracy: 0.01)
        XCTAssertEqual(r.y + Double(p.placed.y) * s, target.y, accuracy: 0.01)
        XCTAssertEqual(Double(p.placed.width) * s, target.width, accuracy: 2.0)
        // It covers the whole canvas (within rounding).
        XCTAssertLessThanOrEqual(r.x, 1.0); XCTAssertGreaterThanOrEqual(r.maxX, 1079)
        // An answer of a different size (e.g. 768 x 1365) still lines up.
        let r2 = ExpandMath.alignedDrawRect(aiWidth: 768, aiHeight: 1365, placedFraction: p.placedFraction, target: target)
        XCTAssertEqual(r2.y, 0, accuracy: 0.01); XCTAssertEqual(r2.height, 1920, accuracy: 0.01)
    }

    func testAlignedDrawRectWideTile() {
        let p = ExpandMath.plan(tileWidth: 1200, tileHeight: 800)
        let fr = CropMath.fitRect(srcWidth: 1200, srcHeight: 800, outWidth: 1080, outHeight: 1920)
        let target = Rect(x: Double(fr.x), y: Double(fr.y), width: Double(fr.width), height: Double(fr.height))
        let r = ExpandMath.alignedDrawRect(aiWidth: 720, aiHeight: 1280, placedFraction: p.placedFraction, target: target)
        XCTAssertEqual(r.x, 0, accuracy: 0.01); XCTAssertEqual(r.width, 1080, accuracy: 0.01)
        XCTAssertEqual(r.y + 400 * 1.5, target.y, accuracy: 0.01)
    }

    // MARK: Feathered composite mask

    func testFeatherWidthIsAboutOnePercentClampedSixToTen() {
        XCTAssertEqual(ExpandMath.featherWidth(placedWidth: 614, placedHeight: 1920, direction: .horizontal), 6)
        XCTAssertEqual(ExpandMath.featherWidth(placedWidth: 850, placedHeight: 1920, direction: .horizontal), 9)
        XCTAssertEqual(ExpandMath.featherWidth(placedWidth: 2160, placedHeight: 3840, direction: .horizontal), 10)
        XCTAssertEqual(ExpandMath.featherWidth(placedWidth: 1080, placedHeight: 720, direction: .vertical), 7)
        XCTAssertEqual(ExpandMath.featherWidth(placedWidth: 100, placedHeight: 100, direction: .none), 0)
    }

    func testFeatherMaskOnlyTouchesTheOuterBandOfGeneratedSides() {
        let w = 200, h = 300, f = 8
        let m = ExpandMath.featherMask(width: w, height: h, feather: f, edges: [.left, .right])
        XCTAssertEqual(m.count, w * h)
        // Interior and the top/bottom edges (which touch the canvas border, not generated pixels) are 100% original.
        for y in [0, 1, h / 2, h - 1] {
            for x in f..<(w - f) { XCTAssertEqual(m[y * w + x], 255, "x=\(x) y=\(y)") }
        }
        // Left/right bands ramp up from almost 0 at the very edge to opaque at f px.
        XCTAssertLessThan(m[h / 2 * w + 0], 20)
        XCTAssertLessThan(m[h / 2 * w + (w - 1)], 20)
        var prev = -1
        for x in 0..<f { let v = Int(m[h / 2 * w + x]); XCTAssertGreaterThan(v, prev); prev = v }
        XCTAssertEqual(m[h / 2 * w + f], 255)
        // Symmetric.
        for x in 0..<f { XCTAssertEqual(m[10 * w + x], m[10 * w + (w - 1 - x)]) }
        // Count of non-opaque pixels is exactly the two bands.
        XCTAssertEqual(m.filter { $0 < 255 }.count, 2 * f * h)
    }

    func testFeatherMaskVerticalAndBounds() {
        let w = 120, h = 80, f = 6
        let m = ExpandMath.featherMask(width: w, height: h, feather: f, edges: [.top, .bottom])
        XCTAssertEqual(m.filter { $0 < 255 }.count, 2 * f * w)
        XCTAssertEqual(m[0 * w + 60], UInt8((0.5 / 6 * 255).rounded()))
        XCTAssertEqual(ExpandMath.featherAlpha(x: -1, y: 0, width: w, height: h, feather: f, edges: .all), 0)
        XCTAssertEqual(ExpandMath.featherAlpha(x: 60, y: 40, width: w, height: h, feather: f, edges: .all), 1)
        XCTAssertEqual(ExpandMath.featherMask(width: 0, height: 10, feather: 6, edges: .all).count, 0)
        XCTAssertTrue(ExpandMath.featherMask(width: 50, height: 50, feather: 0, edges: .all).allSatisfy { $0 == 255 })
    }

    // MARK: Gradio SSE

    func testParsesCompleteStream() {
        let text = """
        event: heartbeat
        data: null

        event: complete
        data: [{"path": "/tmp/gradio/abc/image.webp", "url": "https://multimodalart-flux-fill-outpaint.hf.space/gradio_api/file=/tmp/gradio/abc/image.webp", "size": null, "orig_name": "image.webp", "mime_type": null, "is_stream": false, "meta": {"_type": "gradio.FileData"}}, {"path": "/tmp/gradio/def/image.webp", "url": "https://x/def.webp", "meta": {"_type": "gradio.FileData"}}]

        """
        let r = GradioSSEParser.parse(text)
        XCTAssertEqual(r.events.count, 2)
        guard case .complete(let data)? = r.outcome else { return XCTFail("no complete") }
        let out = OutpaintAPIStyle.fluxFill.outputFile(from: data)
        XCTAssertEqual(out?.url, "https://multimodalart-flux-fill-outpaint.hf.space/gradio_api/file=/tmp/gradio/abc/image.webp")
    }

    func testParsesStreamWithoutBlankLinesAndWithCR() {
        var p = GradioSSEParser()
        XCTAssertNil(p.feed(line: "event: generating\r"))
        XCTAssertNil(p.feed(line: "data: [null]\r"))
        XCTAssertNil(p.feed(line: "event: heartbeat"))
        XCTAssertNil(p.feed(line: "data: null"))
        let o = p.feed(line: "event: complete")
        XCTAssertNil(o)
        let done = p.feed(line: "data: [[{\"path\": \"/tmp/a.webp\", \"url\": \"https://s/a.webp\"}, {\"path\": \"/tmp/b.webp\", \"url\": \"https://s/b.webp\"}]]")
        guard case .complete(let data)? = done else { return XCTFail("no complete") }
        // Image slider answers: the second picture is the result.
        XCTAssertEqual(OutpaintAPIStyle.diffusersOutpaint.outputFile(from: data)?.url, "https://s/b.webp")
        XCTAssertEqual(OutpaintAPIStyle.qwenOutpaint.outputFile(from: data)?.url, "https://s/b.webp")
    }

    func testParsesErrors() {
        let quota = "event: error\ndata: {\"error\": \"You have exceeded your ZeroGPU quota (60s requested vs. 0s left). Try again in 0:00:00.\", \"duration\": 10, \"visible\": true, \"title\": \"ZeroGPU quota exceeded\"}\n"
        guard case .error(let m)? = GradioSSEParser.parse(quota).outcome else { return XCTFail() }
        XCTAssertTrue(m.hasPrefix("You have exceeded your ZeroGPU quota"))
        XCTAssertTrue(ProviderChain.isQuotaOrBusy(m))
        guard case .error(let n)? = GradioSSEParser.parse("event: error\ndata: null\n").outcome else { return XCTFail() }
        XCTAssertFalse(n.isEmpty)
        guard case .error(let s)? = GradioSSEParser.parse("event: error\ndata: \"404: Not Found\"\n").outcome else { return XCTFail() }
        XCTAssertEqual(s, "404: Not Found")
        XCTAssertFalse(ProviderChain.isQuotaOrBusy(s))
        XCTAssertTrue(ProviderChain.isQuotaOrBusy("You have exceeded your ZeroGPU runs limit."))
        XCTAssertNil(GradioSSEParser.parse("event: heartbeat\ndata: null\n").outcome)
    }

    // MARK: Payloads

    func testFluxPayloadMatchesTheSpaceSignature() {
        let p = ExpandMath.plan(tileWidth: 320, tileHeight: 1000)
        let fd = OutpaintAPIStyle.fileData(path: "/tmp/gradio/x/t.jpg")
        let d = OutpaintAPIStyle.fluxFill.payload(file: fd, plan: p, tileWidth: 320, tileHeight: 1000)
        XCTAssertEqual(d.count, 13)
        XCTAssertEqual(d[1], .number(720)); XCTAssertEqual(d[2], .number(1280))
        XCTAssertEqual(d[5], .string("Full")); XCTAssertEqual(d[8], .string("Middle"))
        XCTAssertEqual(Array(d[9...12]), [.bool(true), .bool(true), .bool(false), .bool(false)])
        XCTAssertTrue(JSONValue.array(d).encodedString().contains("\"_type\":\"gradio.FileData\""))
        XCTAssertTrue(JSONValue.array(d).encodedString().contains(",720,1280,"))
        let q = OutpaintAPIStyle.qwenOutpaint.payload(file: fd, plan: p, tileWidth: 320, tileHeight: 1000)
        XCTAssertEqual(q.count, 9)
        XCTAssertEqual(q[4], .number(1024))
        XCTAssertTrue(q[1].stringValue?.contains("\"t\": 0.0000") ?? false)
    }

    func testDetectsStyleFromEndpoints() {
        XCTAssertEqual(OutpaintAPIStyle.detect(endpoints: ["/use_output_as_input", "/inpaint", "/inpaint_1"]), .fluxFill)
        XCTAssertEqual(OutpaintAPIStyle.detect(endpoints: ["/infer"]), .diffusersOutpaint)
        XCTAssertEqual(OutpaintAPIStyle.detect(endpoints: ["/outpaint"]), .qwenOutpaint)
        XCTAssertNil(OutpaintAPIStyle.detect(endpoints: ["/predict"]))
    }

    func testNormalizesSpaceURLs() {
        XCTAssertEqual(OutpaintCatalog.normalizeSpaceURL("https://huggingface.co/spaces/Me/My_Flux.Copy"), "https://me-my-flux-copy.hf.space")
        XCTAssertEqual(OutpaintCatalog.normalizeSpaceURL("me/flux-fill-outpaint"), "https://me-flux-fill-outpaint.hf.space")
        XCTAssertEqual(OutpaintCatalog.normalizeSpaceURL("https://me-flux.hf.space/?view=api"), "https://me-flux.hf.space")
        XCTAssertNil(OutpaintCatalog.normalizeSpaceURL("  "))
        XCTAssertNil(OutpaintCatalog.normalizeSpaceURL("not a url"))
        XCTAssertEqual(OutpaintCatalog.flux.callURL, "https://multimodalart-flux-fill-outpaint.hf.space/gradio_api/call/inpaint")
        XCTAssertEqual(OutpaintCatalog.diffusers.streamURL(eventID: "e1"), "https://fffiloni-diffusers-image-outpaint.hf.space/gradio_api/call/infer/e1")
        XCTAssertEqual(OutpaintCatalog.flux.fileURL(path: "/tmp/a.webp"), "https://multimodalart-flux-fill-outpaint.hf.space/gradio_api/file=/tmp/a.webp")
    }

    // MARK: Fallback order

    func testFallbackOrder() {
        let b = [OutpaintCatalog.flux, OutpaintCatalog.diffusers, OutpaintCatalog.qwen]
        let custom = OutpaintProvider(id: "me/space", name: "My Space", baseURL: "https://me-space.hf.space", style: .fluxFill, builtIn: false)
        XCTAssertEqual(ProviderChain.order(builtIns: b, custom: nil, cooldownUntil: [:], now: 0).map(\.id),
                       [b[0].id, b[1].id, b[2].id])
        XCTAssertEqual(ProviderChain.order(builtIns: b, custom: custom, cooldownUntil: [:], now: 0).map(\.id),
                       [b[0].id, b[1].id, "me/space", b[2].id])
        // Space #1 is out of quota: it goes last, the others move up.
        let cd = [b[0].id: 900.0]
        XCTAssertEqual(ProviderChain.order(builtIns: b, custom: custom, cooldownUntil: cd, now: 100).map(\.id),
                       [b[1].id, "me/space", b[2].id, b[0].id])
        // Cool-down over: back in first place.
        XCTAssertEqual(ProviderChain.order(builtIns: b, custom: custom, cooldownUntil: cd, now: 1000).first?.id, b[0].id)
        // Everything cooling: soonest-free first, nothing dropped.
        let all = [b[0].id: 500.0, b[1].id: 300.0, "me/space": 400.0, b[2].id: 600.0]
        XCTAssertEqual(ProviderChain.order(builtIns: b, custom: custom, cooldownUntil: all, now: 0).map(\.id),
                       [b[1].id, "me/space", b[0].id, b[2].id])
        // Only a custom Space.
        XCTAssertEqual(ProviderChain.order(builtIns: [], custom: custom, cooldownUntil: [:], now: 0).map(\.id), ["me/space"])
    }

    // MARK: Framing defaults

    func testFramingDefaults() {
        XCTAssertEqual(FrameMode.defaultMode, .aiExpand)
        XCTAssertEqual(FrameMode.choices, [.aiExpand, .smartCrop, .fitBlur, .fitColor])
        XCTAssertEqual(FrameMode.choices.map(\.shortTitle), ["AI Expand", "Crop", "Blur", "Color"])
        XCTAssertEqual(FrameMode.migrated(fromSaved: "auto"), .aiExpand)
        XCTAssertEqual(FrameMode.migrated(fromSaved: nil), .aiExpand)
        XCTAssertEqual(FrameMode.migrated(fromSaved: "nonsense"), .aiExpand)
        XCTAssertEqual(FrameMode.migrated(fromSaved: "fitColor"), .fitColor)
        // Tile 9 (narrow) gets AI Expand; a near-9:16 tile is just cropped, with no AI call.
        XCTAssertEqual(FrameMode.resolve(.aiExpand, width: 320, height: 1000), .aiExpand)
        XCTAssertEqual(FrameMode.resolve(.aiExpand, width: 1200, height: 800), .aiExpand)
        XCTAssertEqual(FrameMode.resolve(.aiExpand, width: 560, height: 1000), .smartCrop)
        XCTAssertEqual(FrameMode.resolve(.fitBlur, width: 320, height: 1000), .fitBlur)
        XCTAssertEqual(FrameMode.resolve(.fitBlur, width: 1080, height: 1920), .smartCrop)
    }
}
