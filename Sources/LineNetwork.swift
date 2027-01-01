import Metal
import MetalPerformanceShadersGraph

/// The network that turns a strip of pictures into characters: a few
/// convolutions, then ten layers that look at the whole line. Runs on the GPU.
///
/// Compiling for a size takes as long as reading several lines, so there are two
/// sizes only. Lines stand side by side in one long strip, kept apart by masks:
/// each comes out exactly as if it had been read alone.
final class LineNetwork {
    /// Pixels to the side for each step, and steps between two lines. The widest
    /// filter reaches 7 steps.
    static let step = 4, gap = 8
    static let height = 80
    /// Steps of the strips there are programs for.
    static let sizes = [512, 2048]

    /// A strip to fill in.
    struct Strip {
        let steps: Int
        /// 80 rows, white 1 and black -1, zero between lines.
        let pixels: UnsafeMutablePointer<Float>
        /// The number of the line at each step, zero between lines.
        let lines: UnsafeMutablePointer<Int32>
    }

    struct Output {
        /// For each step: the likeliest class, 0 for none, and how likely it is.
        let classes: [Int32], chances: [Float]
        /// All scores, only when asked for.
        let raw: [Float]
    }

    private struct Program {
        let code: MPSGraphExecutable
        /// Which of the inputs the program wants at each place.
        let order: [Int]
        let pixels: MTLBuffer, lines: MTLBuffer
    }

    private let queue: MTLCommandQueue
    private let isRaw: Bool
    private let weights: Later<[MPSGraphTensorData]>
    private let programs: [Int: Later<Program>]

    /// Comes back at once. What takes time goes on beside it: unpacking 90 MB of
    /// weights, and compiling.
    init?(_ model: LineModel, raw: Bool = false) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.queue = queue
        isRaw = raw
        programs = Dictionary(uniqueKeysWithValues: Self.sizes.map { steps in (steps, Later { Self.program(steps, model, device, raw: raw) }) })
        weights = Later {
            let names = Builder(model, steps: Self.sizes[0], raw: raw).weights
            var buffers = [MTLBuffer?](repeating: nil, count: names.count)
            buffers.withUnsafeMutableBufferPointer { all in
                let all = UncheckedBox(all)
                DispatchQueue.concurrentPerform(iterations: names.count) { all.value[$0] = model.buffer(names[$0].name, on: device) }
            }
            guard buffers.allSatisfy({ $0 != nil }) else { return nil }
            return zip(names, buffers).map { MPSGraphTensorData($1!, shape: $0.tensor.shape!, dataType: .float16) }
        }
    }

    /// An empty strip, of a size in `sizes`. Filling it again reuses the memory.
    func strip(_ steps: Int) -> Strip? {
        guard let program = programs[steps]?.value else { return nil }
        memset(program.pixels.contents(), 0, program.pixels.length)
        memset(program.lines.contents(), 0, program.lines.length)
        return Strip(steps: steps, pixels: program.pixels.contents().assumingMemoryBound(to: Float.self),
                     lines: program.lines.contents().assumingMemoryBound(to: Int32.self))
    }

    func run(_ strip: Strip) -> Output? {
        guard let program = programs[strip.steps]?.value, let weights = weights.value else { return nil }
        // Without a pool of its own, every strip would keep its memory to the end.
        return autoreleasepool {
            guard let buffer = queue.makeCommandBuffer() else { return nil }
            let inputs = [
                MPSGraphTensorData(program.pixels, shape: [1, 1, Self.height, strip.steps * Self.step] as [NSNumber], dataType: .float32),
                MPSGraphTensorData(program.lines, shape: [1, strip.steps] as [NSNumber], dataType: .int32)] + weights
            let command = MPSCommandBuffer(commandBuffer: buffer)
            let results = program.code.encode(to: command, inputs: program.order.map { inputs[$0] }, results: nil, executionDescriptor: nil)
            command.commit()
            command.waitUntilCompleted()
            guard command.error == nil else { return nil }
            func read<T: BitwiseCopyable>(_ data: MPSGraphTensorData, _ zero: T) -> [T] {
                var values = [T](repeating: zero, count: data.shape.reduce(1) { $0 * $1.intValue })
                data.mpsndarray().readBytes(&values, strideBytes: nil)
                return values
            }
            return Output(classes: read(results[0], Int32(0)), chances: read(results[1], Float(0)), raw: isRaw ? read(results[2], Float(0)) : [])
        }
    }

    private static func program(_ steps: Int, _ model: LineModel, _ device: MTLDevice, raw: Bool) -> Program? {
        autoreleasepool {
            let builder = Builder(model, steps: steps, raw: raw)
            guard let pixels = device.makeBuffer(length: height * steps * step * 4, options: .storageModeShared),
                  let lines = device.makeBuffer(length: steps * 4, options: .storageModeShared) else { return nil }
            let inputs = builder.feeds + builder.weights.map(\.tensor)
            let options = MPSGraphCompilationDescriptor()
            options.waitForCompilationCompletion = true
            // The next level is no faster here, and complains on the console.
            options.optimizationLevel = .level0
            let code = builder.graph.compile(
                with: MPSGraphDevice(mtlDevice: device),
                feeds: Dictionary(uniqueKeysWithValues: inputs.map { ($0, MPSGraphShapedType(shape: $0.shape, dataType: $0.dataType)) }),
                targetTensors: builder.targets, targetOperations: nil, compilationDescriptor: options)
            let order = (code.feedTensors ?? []).compactMap { feed in inputs.firstIndex { $0 === feed } }
            return order.count == inputs.count ? Program(code: code, order: order, pixels: pixels, lines: lines) : nil
        }
    }
}

/// Something worked out on another thread. Asking for it waits until it is there.
private final class Later<Value>: @unchecked Sendable {
    private let group = DispatchGroup()
    private var result: Value?

    init(_ work: @escaping () -> Value?) {
        DispatchQueue.global(qos: .userInitiated).async(group: group) { self.result = work() }
    }

    var value: Value? {
        group.wait()
        return result
    }
}

/// Writes the network down for the compiler.
private final class Builder {
    let graph = MPSGraph()
    private(set) var weights = [(name: String, tensor: MPSGraphTensor)]()
    private(set) var feeds = [MPSGraphTensor](), targets = [MPSGraphTensor]()
    private let model: LineModel
    private let rows = 1, steps: Int

    init(_ model: LineModel, steps: Int, raw: Bool) {
        self.model = model
        self.steps = steps
        build(raw: raw)
    }

    private func build(raw: Bool) {
        let picture = graph.placeholder(shape: shape(rows, 1, LineNetwork.height, steps * LineNetwork.step), dataType: .float32, name: nil)
        let lines = graph.placeholder(shape: shape(rows, steps), dataType: .int32, name: nil)
        let none = graph.constant(0, dataType: .int32)
        let inked = half(graph.notEqual(graph.reshape(lines, shape: shape(rows, 1, 1, steps), name: nil), none, name: nil))
        let twice = graph.reshape(graph.broadcast(graph.reshape(inked, shape: shape(rows, 1, 1, steps, 1), name: nil),
                                                  shape: shape(rows, 1, 1, steps, 2), name: nil),
                                  shape: shape(rows, 1, 1, steps * 2), name: nil)
        // A step sees the steps of its own line only.
        let same = graph.equal(graph.reshape(lines, shape: shape(rows, 1, steps, 1), name: nil),
                               graph.reshape(lines, shape: shape(rows, 1, 1, steps), name: nil), name: nil)
        let hidden = graph.select(predicate: same, trueTensor: graph.constant(0, dataType: .float16),
                                  falseTensor: graph.constant(-30000, dataType: .float16), name: nil)

        var x = half(picture)
        for stage in 0..<4 {
            let mask = stage == 0 ? twice : inked, across = stage < 2 ? 2 : 1
            let first = gelu(convolve(x, "cnn\(stage).first", down: 2, across: across, padding: 1))
            let second = gelu(convolve(times(first, mask), "cnn\(stage).second", padding: 1))
            x = times(plus(second, convolve(x, "cnn\(stage).skip", down: 2, across: across)), mask)
        }
        x = times(gelu(convolve(x, "join", down: 5)), inked)
        x = plus(x, convolve(gelu(convolve(x, "place.spread", sideways: 3)), "place.mix"))
        // From rows x 512 x 1 x steps to rows x steps x 512.
        x = graph.transpose(graph.reshape(x, shape: shape(rows, 512, steps), name: nil), permutation: [0, 2, 1], name: nil)
        let along = graph.reshape(inked, shape: shape(rows, steps, 1), name: nil)
        for layer in 0..<10 {
            let name = "layer\(layer)."
            x = plus(x, attend(normalize(x, name + "norm1"), name, hidden))
            x = plus(x, multiply(gelu(multiply(normalize(x, name + "norm2"), name + "widen")), name + "narrow"))
            let gates = graph.split(multiply(normalize(x, name + "norm3"), name + "gate"), numSplits: 2, axis: 2, name: nil)
            var near = times(times(gates[0], graph.sigmoid(with: gates[1], name: nil)), along)
            near = graph.reshape(graph.transpose(near, permutation: [0, 2, 1], name: nil), shape: shape(rows, 512, 1, steps), name: nil)
            near = graph.reshape(convolve(near, name + "near", sideways: 7), shape: shape(rows, 512, steps), name: nil)
            near = normalize(graph.transpose(near, permutation: [0, 2, 1], name: nil), name + "norm4")
            x = plus(x, multiply(times(near, graph.sigmoid(with: near, name: nil)), name + "blend"))
        }
        let scores = graph.cast(multiply(normalize(x, "norm"), "head"), to: .float32, name: "scores")
        let chances = graph.softMax(with: scores, axis: 2, name: nil)
        let best = graph.cast(graph.reductionArgMaximum(with: chances, axis: 2, name: nil), to: .int32, name: "best")
        feeds = [picture, lines]
        targets = [best, graph.reductionMaximum(with: chances, axis: 2, name: nil)] + (raw ? [scores] : [])
    }

    private func attend(_ x: MPSGraphTensor, _ name: String, _ hidden: MPSGraphTensor) -> MPSGraphTensor {
        let parts = graph.split(multiply(x, name + "query"), numSplits: 3, axis: 2, name: nil).map {
            graph.transpose(graph.reshape($0, shape: shape(rows, steps, 8, 64), name: nil), permutation: [0, 2, 1, 3], name: nil)
        }
        let match = graph.matrixMultiplication(primary: times(parts[0], graph.constant(0.125, dataType: .float16)),
                                               secondary: graph.transpose(parts[1], permutation: [0, 1, 3, 2], name: nil), name: nil)
        let share = graph.softMax(with: plus(match, hidden), axis: 3, name: nil)
        let seen = graph.matrixMultiplication(primary: share, secondary: parts[2], name: nil)
        return multiply(graph.reshape(graph.transpose(seen, permutation: [0, 2, 1, 3], name: nil), shape: shape(rows, steps, 512), name: nil), name + "answer")
    }

    // MARK: Pieces

    private func weight(_ name: String, _ shape: [Int]? = nil) -> MPSGraphTensor {
        let tensor = graph.placeholder(shape: (shape ?? model.shape(name)) as [NSNumber], dataType: .float16, name: name)
        weights.append((name, tensor))
        return tensor
    }

    private func convolve(_ x: MPSGraphTensor, _ name: String, down: Int = 1, across: Int = 1, padding: Int = 0, sideways: Int = 0) -> MPSGraphTensor {
        var size = model.shape(name + ".weight")
        if size.count == 3 { size.insert(1, at: 2) }
        let options = MPSGraphConvolution2DOpDescriptor(
            strideInX: across, strideInY: down, dilationRateInX: 1, dilationRateInY: 1, groups: size[1] == 1 && size[0] == 512 ? 512 : 1,
            paddingLeft: padding + sideways, paddingRight: padding + sideways, paddingTop: padding, paddingBottom: padding,
            paddingStyle: .explicit, dataLayout: .NCHW, weightsLayout: .OIHW)!
        return plus(graph.convolution2D(x, weights: weight(name + ".weight", size), descriptor: options, name: nil),
                    weight(name + ".bias", [1, size[0], 1, 1]))
    }

    private func multiply(_ x: MPSGraphTensor, _ name: String) -> MPSGraphTensor {
        plus(graph.matrixMultiplication(primary: x, secondary: weight(name + ".weight"), name: nil), weight(name + ".bias"))
    }

    private func normalize(_ x: MPSGraphTensor, _ name: String) -> MPSGraphTensor {
        // Squares of 16-bit numbers run over, so this part is done in 32 bits.
        let wide = graph.cast(x, to: .float32, name: nil), mean = graph.mean(of: wide, axes: [2], name: nil)
        let spread = graph.variance(of: wide, mean: mean, axes: [2], name: nil)
        let factor = graph.reverseSquareRoot(with: graph.addition(spread, graph.constant(1e-5, dataType: .float32), name: nil), name: nil)
        let even = half(graph.multiplication(graph.subtraction(wide, mean, name: nil), factor, name: nil))
        return plus(times(even, weight(name + ".scale")), weight(name + ".shift"))
    }

    private func gelu(_ x: MPSGraphTensor) -> MPSGraphTensor {
        let bend = graph.erf(with: times(x, graph.constant(0.5.squareRoot(), dataType: .float16)), name: nil)
        return times(times(x, plus(bend, graph.constant(1, dataType: .float16))), graph.constant(0.5, dataType: .float16))
    }

    private func shape(_ sizes: Int...) -> [NSNumber] { sizes as [NSNumber] }
    private func half(_ x: MPSGraphTensor) -> MPSGraphTensor { graph.cast(x, to: .float16, name: nil) }
    private func plus(_ a: MPSGraphTensor, _ b: MPSGraphTensor) -> MPSGraphTensor { graph.addition(a, b, name: nil) }
    private func times(_ a: MPSGraphTensor, _ b: MPSGraphTensor) -> MPSGraphTensor { graph.multiplication(a, b, name: nil) }
}
