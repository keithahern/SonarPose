#if os(iOS)
import Foundation
import os

/// Hands microphone buffers from the real-time audio thread to the processing
/// queue without ever blocking or allocating on the audio thread.
///
/// Single producer (audio thread), single consumer (processing queue). Sample
/// storage is preallocated; only two counters are shared, behind a lock that
/// the audio thread only *tries* to take. If it can't, the chunk stays written
/// and is published on the next callback. If the ring is full the chunk is
/// dropped; the processor notices the jump in sample index and bridges it.
final class ChunkRing: @unchecked Sendable {
    struct Header {
        var count: Int
        var sampleIndex: Int64
        var hostTime: Double
    }

    private struct Counters: Sendable {
        var published = 0
        var read = 0
    }

    let capacity: Int
    let maxFrames: Int
    private let headers: UnsafeMutablePointer<Header>
    private let storage: UnsafeMutablePointer<Float>
    private let counters = OSAllocatedUnfairLock(initialState: Counters())

    // Producer-only state.
    private var written = 0
    private var knownRead = 0

    init(capacity: Int = 128, maxFrames: Int = 2048) {
        self.capacity = capacity
        self.maxFrames = maxFrames
        headers = .allocate(capacity: capacity)
        headers.initialize(repeating: Header(count: 0, sampleIndex: 0, hostTime: 0), count: capacity)
        storage = .allocate(capacity: capacity * maxFrames)
        storage.initialize(repeating: 0, count: capacity * maxFrames)
    }

    deinit {
        headers.deallocate()
        storage.deallocate()
    }

    /// Audio thread only.
    func write(_ samples: UnsafePointer<Float>, count: Int, sampleIndex: Int64,
               hostTime: Double, sampleRate: Double) {
        var offset = 0
        while offset < count {
            let n = min(maxFrames, count - offset)
            if written - knownRead >= capacity {
                publish()
                if written - knownRead >= capacity { return } // full: drop
            }
            let slot = written % capacity
            (storage + slot * maxFrames).update(from: samples + offset, count: n)
            headers[slot] = Header(count: n,
                                   sampleIndex: sampleIndex + Int64(offset),
                                   hostTime: hostTime + Double(offset) / sampleRate)
            written += 1
            offset += n
        }
        publish()
    }

    private func publish() {
        let w = written
        if let read = counters.withLockIfAvailable({ c -> Int in
            c.published = w
            return c.read
        }) {
            knownRead = read
        }
    }

    /// Processing queue only. Calls `body` for every published chunk, in order.
    func drain(_ body: (UnsafeBufferPointer<Float>, Int64, Double) -> Void) {
        let (published, read) = counters.withLock { ($0.published, $0.read) }
        guard published > read else { return }
        for i in read..<published {
            let slot = i % capacity
            let h = headers[slot]
            body(UnsafeBufferPointer(start: storage + slot * maxFrames, count: h.count),
                 h.sampleIndex, h.hostTime)
        }
        counters.withLock { $0.read = published }
    }
}
#endif
