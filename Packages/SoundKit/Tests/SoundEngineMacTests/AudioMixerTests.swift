import CoreAudio
import Testing
@testable import SoundEngineMac

/// Owns sample storage and an AudioBufferList pointing at it.
private final class BufferList {
    let list: UnsafeMutableAudioBufferListPointer
    private var storage: [UnsafeMutablePointer<Float>] = []

    /// `layout`: channels per buffer, e.g. [2] = interleaved stereo, [1, 1] = planar stereo.
    init(frames: Int, layout: [Int], fill: (_ buffer: Int, _ index: Int) -> Float = { _, _ in 0 }) {
        list = AudioBufferList.allocate(maximumBuffers: layout.count)
        for (i, channels) in layout.enumerated() {
            let count = frames * channels
            let data = UnsafeMutablePointer<Float>.allocate(capacity: count)
            for j in 0..<count { data[j] = fill(i, j) }
            storage.append(data)
            list[i] = AudioBuffer(mNumberChannels: UInt32(channels),
                                  mDataByteSize: UInt32(count * MemoryLayout<Float>.size),
                                  mData: data)
        }
    }

    func samples(_ buffer: Int) -> [Float] {
        let b = list[buffer]
        let count = Int(b.mDataByteSize) / MemoryLayout<Float>.size
        return Array(UnsafeBufferPointer(start: storage[buffer], count: count))
    }

    deinit {
        storage.forEach { $0.deallocate() }
        free(list.unsafeMutablePointer)
    }
}

struct AudioMixerTests {
    @Test func interleavedToPlanarWithConstantGain() {
        // L = 1, R = -1 interleaved
        let input = BufferList(frames: 4, layout: [2]) { _, i in i.isMultiple(of: 2) ? 1 : -1 }
        let output = BufferList(frames: 4, layout: [1, 1]) { _, _ in 9 }
        AudioMixer.render(input: input.list.unsafePointer, inputBufferOffset: 0,
                          output: output.list.unsafeMutablePointer, startGain: 0.5, endGain: 0.5)
        #expect(output.samples(0) == [0.5, 0.5, 0.5, 0.5])
        #expect(output.samples(1) == [-0.5, -0.5, -0.5, -0.5])
    }

    @Test func skipsMicrophoneBuffersViaOffset() {
        // buffer 0 = headset mic (mono, value 7), buffer 1 = tap stereo (value 1)
        let input = BufferList(frames: 2, layout: [1, 2]) { b, _ in b == 0 ? 7 : 1 }
        let output = BufferList(frames: 2, layout: [2])
        AudioMixer.render(input: input.list.unsafePointer, inputBufferOffset: 1,
                          output: output.list.unsafeMutablePointer, startGain: 1, endGain: 1)
        #expect(output.samples(0) == [1, 1, 1, 1])
    }

    @Test func extraOutputChannelsAreSilenced() {
        let input = BufferList(frames: 2, layout: [2]) { _, _ in 1 }
        let output = BufferList(frames: 2, layout: [4]) { _, _ in 9 }
        AudioMixer.render(input: input.list.unsafePointer, inputBufferOffset: 0,
                          output: output.list.unsafeMutablePointer, startGain: 1, endGain: 1)
        #expect(output.samples(0) == [1, 1, 0, 0, 1, 1, 0, 0])
    }

    @Test func missingInputProducesSilence() {
        let input = BufferList(frames: 2, layout: [1]) { _, _ in 1 }
        let output = BufferList(frames: 2, layout: [2]) { _, _ in 9 }
        AudioMixer.render(input: input.list.unsafePointer, inputBufferOffset: 5,
                          output: output.list.unsafeMutablePointer, startGain: 1, endGain: 1)
        #expect(output.samples(0) == [0, 0, 0, 0])
    }

    @Test func gainRampsLinearly() {
        let input = BufferList(frames: 4, layout: [1]) { _, _ in 1 }
        let output = BufferList(frames: 4, layout: [1])
        AudioMixer.render(input: input.list.unsafePointer, inputBufferOffset: 0,
                          output: output.list.unsafeMutablePointer, startGain: 0, endGain: 1)
        #expect(output.samples(0) == [0, 0.25, 0.5, 0.75])
    }
}
