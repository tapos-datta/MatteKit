import Testing
@testable import MatteDemo

struct MemoryProbeTests {
    @Test func footprintIsPositive() throws {
        let footprint = try #require(MemoryProbe.footprint())
        #expect(footprint > 0)
    }

    @Test func lifetimePeakIsAtLeastCurrentFootprint() throws {
        let footprint = try #require(MemoryProbe.footprint())
        let peak = try #require(MemoryProbe.lifetimePeakFootprint())
        #expect(peak >= footprint)
    }

    @Test func samplerSeesAllocationDuringRun() {
        let sampler = MemorySampler()
        sampler.start()
        let start = MemoryProbe.footprint() ?? 0
        // 64 MB touched page by page, so it counts in the footprint.
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 1_048_576, alignment: 16)
        for index in stride(from: 0, to: buffer.count, by: 4_096) {
            buffer[index] = 1
        }
        let peak = sampler.stop()
        buffer.deallocate()
        #expect(peak >= start + 32 * 1_048_576)
        #expect(sampler.stop() == peak)
    }
}
