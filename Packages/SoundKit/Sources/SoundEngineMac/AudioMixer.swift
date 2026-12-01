import CoreAudio
import Foundation

/// Real-time safe sample copier: no allocation, no locks.
///
/// Copies the channels of `input` (starting at buffer `inputBufferOffset`) into `output`,
/// applying a linear gain ramp from `startGain` to `endGain` to avoid zipper noise.
/// Handles interleaved and non-interleaved Float32 layouts on either side.
/// Output channels without a matching input channel are silenced.
public enum AudioMixer {
    public static func render(
        input: UnsafePointer<AudioBufferList>,
        inputBufferOffset: Int,
        output: UnsafeMutablePointer<AudioBufferList>,
        startGain: Float,
        endGain: Float
    ) {
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outputs = UnsafeMutableAudioBufferListPointer(output)

        // Gather input channel layout without allocating: walk buffers on demand.
        var inputChannelCount = 0
        var inputFrames = Int.max
        if inputBufferOffset < inputs.count {
            for i in inputBufferOffset..<inputs.count {
                let b = inputs[i]
                let n = Int(b.mNumberChannels)
                guard n > 0, b.mData != nil else { continue }
                inputChannelCount += n
                inputFrames = min(inputFrames, Int(b.mDataByteSize) / (n * MemoryLayout<Float>.size))
            }
        }
        if inputChannelCount == 0 { inputFrames = 0 }

        var outputChannel = 0
        for o in 0..<outputs.count {
            let ob = outputs[o]
            let outStride = Int(ob.mNumberChannels)
            guard outStride > 0, let outData = ob.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let outFrames = Int(ob.mDataByteSize) / (outStride * MemoryLayout<Float>.size)
            let frames = min(outFrames, inputFrames)

            for c in 0..<outStride {
                defer { outputChannel += 1 }
                if outputChannel < inputChannelCount,
                   let (src, inStride) = locateInputChannel(outputChannel, in: inputs, from: inputBufferOffset) {
                    let step = frames > 0 ? (endGain - startGain) / Float(frames) : 0
                    var g = startGain
                    for f in 0..<frames {
                        outData[f * outStride + c] = src[f * inStride] * g
                        g += step
                    }
                    for f in frames..<outFrames { outData[f * outStride + c] = 0 }
                } else {
                    for f in 0..<outFrames { outData[f * outStride + c] = 0 }
                }
            }
        }
    }

    @inline(__always)
    private static func locateInputChannel(
        _ channel: Int,
        in inputs: UnsafeMutableAudioBufferListPointer,
        from offset: Int
    ) -> (UnsafePointer<Float>, Int)? {
        var remaining = channel
        for i in offset..<inputs.count {
            let b = inputs[i]
            let n = Int(b.mNumberChannels)
            guard n > 0, let data = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
            if remaining < n { return (UnsafePointer(data + remaining), n) }
            remaining -= n
        }
        return nil
    }
}
