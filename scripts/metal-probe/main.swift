import Foundation
import Metal

struct Failure: Error { let message: String }
func require<T>(_ object: T?, _ reason: String) throws -> T {
    guard let object else { throw Failure(message: reason) }
    return object
}

func run() throws {
    let device = try require(MTLCreateSystemDefaultDevice(), "No Metal device")
    let queue = try require(device.makeCommandQueue(), "No queue")
    let args = CommandLine.arguments
    let lib = try device.makeLibrary(URL: URL(fileURLWithPath: args[1]))
    let desc = MTLRenderPipelineDescriptor()
    desc.vertexFunction = try require(lib.makeFunction(name: "triangle"), "No vertex")
    desc.fragmentFunction = try require(lib.makeFunction(name: "scene"), "No fragment")
    desc.colorAttachments[0].pixelFormat = .rgba8Unorm
    let archiveURL = URL(fileURLWithPath: args[2])
    let archive = try device.makeBinaryArchive(descriptor: MTLBinaryArchiveDescriptor())
    try archive.addRenderPipelineFunctions(descriptor: desc)
    try archive.serialize(to: archiveURL)
    let cached = MTLBinaryArchiveDescriptor()
    cached.url = archiveURL
    desc.binaryArchives = [try device.makeBinaryArchive(descriptor: cached)]
    let pso = try device.makeRenderPipelineState(descriptor: desc, options: [.failOnBinaryArchiveMiss], reflection: nil)
    print("cache hit", device.name, ProcessInfo.processInfo.operatingSystemVersionString)
    func draw(_ alpha: Float) throws -> Bool {
        let target = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 32, height: 32, mipmapped: false)
        target.storageMode = .shared
        target.usage = [.renderTarget]
        let t = try require(device.makeTexture(descriptor: target), "No target")
        let p = MTLRenderPassDescriptor()
        p.colorAttachments[0].texture = t
        p.colorAttachments[0].loadAction = .clear
        p.colorAttachments[0].storeAction = .store
        p.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,0)
        let cb = try require(queue.makeCommandBuffer(), "No commands")
        let enc = try require(cb.makeRenderCommandEncoder(descriptor: p), "No encoder")
        enc.setRenderPipelineState(pso)
        var a = alpha
        enc.setFragmentBytes(&a, length: 4, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else { throw Failure(message: "Render failed") }
        var rgba = [UInt8](repeating: 0, count: 32 * 32 * 4)
        rgba.withUnsafeMutableBytes { t.getBytes($0.baseAddress!, bytesPerRow: 128, from: MTLRegionMake2D(0,0,32,32), mipmapLevel: 0) }
        var visible = 0
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = Double(rgba[i]), g = Double(rgba[i+1]), b = Double(rgba[i+2])
            let luma = (0.2126*r + 0.7152*g + 0.0722*b)/255
            guard abs(luma - 0.4649) <= 1.0/255, rgba[i+3] == UInt8(alpha*255) else { throw Failure(message: "Wrong sample") }
            if luma * Double(rgba[i+3]) / 255 > 0.45 { visible += 1 }
        }
        print("opacity", alpha, "visible", visible, "of 1024")
        return visible == 1024
    }
    guard try draw(1), try !draw(0), try draw(1) else { throw Failure(message: "Unexpected visibility") }
}
do { try run() } catch { fputs("Metal probe failed: \(error)\n", stderr); exit(1) }
