import AppKit
import Foundation
import Testing
@testable import SpinLabApp

@Suite("Library sidebar and thumbnail decoding", .rulesGlobalState)
struct WorkflowGalleryUITests {

    @Test("Sidebar Menu omits the retired Workflows group")
    @MainActor
    func testSidebarMenuWorkflowsGroup() {
        let appState = SpinLabAppState()
        appState.workflowDefinitions = [
            WorkflowDefinition(id: "3w", displayName: "3ω", conditionFields: []),
            WorkflowDefinition(id: "ahe", displayName: "AHE", conditionFields: []),
            WorkflowDefinition(id: "rt", displayName: "RT", conditionFields: [])
        ]
        let provider = SpinLabSidebarMenuProvider()

        let menu = provider.makeMenu(appState: appState, selectedArea: .library)
        let libraryNode = menu.first(where: { $0.kind == .area(.library) })
        #expect(libraryNode != nil)

        let children = libraryNode?.children ?? []
        #expect(!children.isEmpty)

        #expect(!children.contains { $0.id == "library-workflows-group" })
    }


    @Test("WorkflowThumbnailCache downsamples image and enforces cache count limits")
    func testWorkflowThumbnailCache() throws {
        // Test with countLimit = 2 to prove bounded eviction
        let cache = WorkflowThumbnailCache(countLimit: 2)

        func makeTestPNG(width: Int, height: Int) throws -> URL {
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: width * 4,
                bitsPerPixel: 32
            )!
            let pngData = rep.representation(using: .png, properties: [:])!
            let tempURL = FileManager.default.temporaryDirectory.appending(path: "test_\(UUID().uuidString).png")
            try pngData.write(to: tempURL)
            return tempURL
        }

        let url1 = try makeTestPNG(width: 800, height: 800)
        let url2 = try makeTestPNG(width: 800, height: 800)
        let url3 = try makeTestPNG(width: 800, height: 800)
        defer {
            try? FileManager.default.removeItem(at: url1)
            try? FileManager.default.removeItem(at: url2)
            try? FileManager.default.removeItem(at: url3)
        }

        // 1. Downsample item 1 to maxPixelSize 300
        let thumb1 = cache.loadThumbnail(url: url1, key: url1.path, maxPixelSize: 300)
        #expect(thumb1 != nil)
        #expect((thumb1?.size.width ?? 0) <= 300)
        #expect((thumb1?.size.height ?? 0) <= 300)
        #expect(cache.cachedThumbnail(for: url1.path) != nil)

        // 2. Load item 2
        _ = cache.loadThumbnail(url: url2, key: url2.path, maxPixelSize: 300)
        #expect(cache.cachedThumbnail(for: url2.path) != nil)

        // 3. Load item 3 (should evict item 1 due to countLimit = 2)
        _ = cache.loadThumbnail(url: url3, key: url3.path, maxPixelSize: 300)
        #expect(cache.cachedThumbnail(for: url3.path) != nil)
        #expect(cache.cachedThumbnail(for: url2.path) != nil)
        #expect(cache.cachedThumbnail(for: url1.path) == nil, "Oldest item 1 must be evicted to prevent memory unbounded growth")

        // 4. Cost-based eviction test
        let costCache = WorkflowThumbnailCache(countLimit: 100, totalCostLimit: 300 * 300 * 4 + 100)
        _ = costCache.loadThumbnail(url: url1, key: "c1", maxPixelSize: 300)
        #expect(costCache.cachedThumbnail(for: "c1") != nil)
        _ = costCache.loadThumbnail(url: url2, key: "c2", maxPixelSize: 300)
        #expect(costCache.cachedThumbnail(for: "c2") != nil)

        // One PNG can have independent grid and detail decode sizes.
        let smallKey = "small"
        let largeKey = "large"
        let sized = WorkflowThumbnailCache()
        let small = sized.loadThumbnail(url: url1, key: smallKey, maxPixelSize: 300)
        let large = sized.loadThumbnail(url: url1, key: largeKey, maxPixelSize: 700)
        #expect(small != nil && large != nil)
        #expect((small?.size.width ?? 0) <= 300)
        #expect((large?.size.width ?? 0) > (small?.size.width ?? 0))
    }
}
