//
//  SnowRenderer.swift
//  SnowMagic
//
//  Created by Andreas Verhoeven on 11/12/2026.
//  Copyright © 2026 Andreas Verhoeven.
//

import Metal
import simd

struct SnowPalette {
	var snow = SIMD4<Float>(1, 1, 1, 1)
	var shade = SIMD4<Float>(0.62, 0.68, 0.78, 1)
	/// The shadow under the snow, with its strength as alpha.
	var shadow = SIMD4<Float>(0.35, 0.4, 0.5, 0.35)
}

/// The snow in one picture: the grains of snow and the flakes that make them, simulated by the shaders of `SnowShaders`, and the drawing of them in the same command buffer.
/// The renderer gives the shaders the memory to work in and what the GPU cannot know: where the surfaces are, the fingers, the tilt and when the snow has to go.
final class SnowRenderer {
	struct Input {
		var viewSize: CGSize
		var gravity: CGVector
		var deltaTime: CGFloat
		var palette: SnowPalette
		var touches = [SnowTouch]()
		var taps = [SnowTap]()
		/// The snow on surfaces is hidden above this height, in points, so it does not cover the navigation bar.
		var pileVisibleTop = CGFloat(0)
		/// For the snow of the tab bar: the grains that the snow that hands over put in its buffer, and the place of this snow in the space of that snow.
		var handedOverSnow: MTLBuffer?
		var handedOverOrigin = SIMD2<Float>()
	}

	/// What the GPU counted is read this many frames later.
	static let framesInFlight = 3
	static let defaultCapacity = 32768
	static let defaultFlakeCapacity = 3072

	var isSnowing = true
	var handsOverTabBarSnow = false
	/// How fast the content scrolls on the screen, in points per second: snow comes loose when it scrolls fast.
	var scrollVelocity = CGVector.zero
	/// How far the content is placed ahead of where it was read: it scrolls on while the snow is drawn.
	private(set) var frameIndex = 0
	/// The buffer that the last frame put the grains in that it hands over to the snow of the tab bar.
	private(set) var handOverBuffer: MTLBuffer
	let capacity: Int
	let flakeCapacity: Int
	let grainBuffer: MTLBuffer
	let flakeBuffer: MTLBuffer

	var opacity: CGFloat {
		return (dissolveRemainingTime ?? Self.dissolveDuration) / Self.dissolveDuration
	}

	var isEmpty: Bool {
		return flakeCount == 0 && grainCount == 0 && dissolveRemainingTime == nil
	}

	/// - Parameter flakeCapacity: 0 for snow that only lies there, without flakes.
	init?(device: MTLDevice, colorPixelFormat: MTLPixelFormat, capacity: Int = SnowRenderer.defaultCapacity, flakeCapacity: Int = SnowRenderer.defaultFlakeCapacity) {
		guard let library = Self.library else { return nil }

		var computePipelines = [String: MTLComputePipelineState]()
		for name in ["grainReset", "prepareLedges", "ingestGrains", "grainFrame", "flakeStep", "collapseStep", "grainPredict", "grainSolve", "grainFinalize"] {
			guard
				let function = library.makeFunction(name: name),
				let pipeline = try? device.makeComputePipelineState(function: function)
			else {
				return nil
			}

			computePipelines[name] = pipeline
		}

		func makeRenderPipeline(vertex: String, fragment: String, pixelFormat: MTLPixelFormat, additive: Bool) -> MTLRenderPipelineState? {
			let descriptor = MTLRenderPipelineDescriptor()
			descriptor.vertexFunction = library.makeFunction(name: vertex)
			descriptor.fragmentFunction = library.makeFunction(name: fragment)
			descriptor.colorAttachments[0].pixelFormat = pixelFormat
			descriptor.colorAttachments[0].isBlendingEnabled = true
			descriptor.colorAttachments[0].rgbBlendOperation = .add
			descriptor.colorAttachments[0].alphaBlendOperation = .add
			descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
			descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
			// The shaders give colors with the alpha already multiplied in.
			descriptor.colorAttachments[0].destinationRGBBlendFactor = (additive == true ? .one : .oneMinusSourceAlpha)
			descriptor.colorAttachments[0].destinationAlphaBlendFactor = (additive == true ? .one : .oneMinusSourceAlpha)
			return try? device.makeRenderPipelineState(descriptor: descriptor)
		}

		// The buffers that the CPU can reach start with nothing in them.
		func makeBuffer(bytes: Int, isShared: Bool = true) -> MTLBuffer? {
			let buffer = device.makeBuffer(length: max(bytes, 4), options: (isShared == true ? .storageModeShared : .storageModePrivate))
			if isShared == true {
				buffer?.contents().initializeMemory(as: UInt8.self, repeating: 0, count: max(bytes, 4))
			}
			return buffer
		}

		let statsBuffers = (0..<Self.statsSlotCount).compactMap { _ in makeBuffer(bytes: SnowShaders.statsLength * 4) }
		let handOverBuffers = (0..<Self.statsSlotCount).compactMap { _ in makeBuffer(bytes: (1 + SnowShaders.handOverCapacity * SnowShaders.handOverStride) * 4) }
		let ledgeCount = SnowShaders.maximumLedges
		guard
			statsBuffers.count == Self.statsSlotCount,
			handOverBuffers.count == Self.statsSlotCount,
			let grainBuffer = makeBuffer(bytes: capacity * SnowShaders.grainBytes),
			let flakeBuffer = makeBuffer(bytes: flakeCapacity * SnowShaders.flakeBytes),
			let predictedBufferA = makeBuffer(bytes: capacity * 8, isShared: false),
			let predictedBufferB = makeBuffer(bytes: capacity * 8, isShared: false),
			let freeListBuffer = makeBuffer(bytes: capacity * 4, isShared: false),
			let freeCountBuffer = makeBuffer(bytes: 4, isShared: false),
			let ledgeBuffer = makeBuffer(bytes: ledgeCount * SnowShaders.ledgeBytes, isShared: false),
			let motionBuffer = makeBuffer(bytes: ledgeCount * SnowShaders.motionBytes),
			let ledgeStateBuffer = makeBuffer(bytes: ledgeCount * SnowShaders.ledgeStateBytes),
			let releaseBuffer = makeBuffer(bytes: ledgeCount * SnowShaders.releaseBytes),
			let splatPipeline = makeRenderPipeline(vertex: "splatVertex", fragment: "splatFragment", pixelFormat: .r16Float, additive: true),
			let shadePipeline = makeRenderPipeline(vertex: "shadeVertex", fragment: "shadeFragment", pixelFormat: colorPixelFormat, additive: false),
			let flakePipeline = makeRenderPipeline(vertex: "flakeVertex", fragment: "flakeFragment", pixelFormat: colorPixelFormat, additive: false)
		else {
			return nil
		}

		self.device = device
		self.capacity = capacity
		self.flakeCapacity = flakeCapacity
		self.grainBuffer = grainBuffer
		self.flakeBuffer = flakeBuffer
		self.handOverBuffer = handOverBuffers[0]
		self.handOverBuffers = handOverBuffers
		self.statsBuffers = statsBuffers
		self.computePipelines = computePipelines
		self.splatPipeline = splatPipeline
		self.shadePipeline = shadePipeline
		self.flakePipeline = flakePipeline
		self.predictedBuffers = [predictedBufferA, predictedBufferB]
		fixedBuffers = [(.grains, grainBuffer), (.freeList, freeListBuffer), (.freeCount, freeCountBuffer), (.flakes, flakeBuffer), (.ledges, ledgeBuffer), (.releases, releaseBuffer), (.ledgeStates, ledgeStateBuffer), (.motions, motionBuffer)]
	}

	/// - Parameter absenceOf: Tells why a surface that was there before is not in the list now.
	func updateLedges(_ ledges: [SnowLedge], absenceOf: (SnowLedge.Identifier) -> SnowLedge.Absence = { _ in .removed }) {
		readsSinceDormantCheck = (readsSinceDormantCheck + 1) % Self.dormantCheckReads
		let checksDormantSlots = (readsSinceDormantCheck == 0)
		let usableLedges = ledges.filter { $0.frame.width >= Self.minimumLedgeWidth && $0.frame.minX.isFinite && $0.frame.minY.isFinite && $0.frame.width.isFinite && $0.frame.height.isFinite }
		for index in slotIdentifiers.indices {
			guard let identifier = slotIdentifiers[index] else { continue }

			if usableLedges.contains(where: { $0.identifier == identifier }) == true {
				slotDormantTimes[index] = nil
				ledgeInputs[index].isDormant = 0
				continue
			}

			// A surface that is scrolled away only needs a look now and then: it can stop existing while it is away.
			if slotDormantTimes[index] != nil && checksDormantSlots == false { continue }

			switch absenceOf(identifier) {
				case .scrolledAway:
					if slotDormantTimes[index] == nil {
						slotDormantTimes[index] = time
						ledgeInputs[index].isDormant = 1
					}

				case .removed:
					// The snow of a surface that was on the screen falls. The snow of a surface that was scrolled away is not seen, so it is just gone.
					freeSlot(index, removesSnow: slotDormantTimes[index] != nil)
			}
		}

		for ledge in usableLedges where slotIdentifiers.contains(where: { $0 == ledge.identifier }) == false {
			var freeIndex = slotIdentifiers.firstIndex(where: { $0 == nil })
			if freeIndex == nil {
				// No place is free: the surface that has been scrolled away the longest loses its snow.
				var oldestIndex: Int?
				for index in slotDormantTimes.indices {
					guard let dormantTime = slotDormantTimes[index] else { continue }

					if let current = oldestIndex, let currentTime = slotDormantTimes[current], currentTime <= dormantTime { continue }
					oldestIndex = index
				}
				if let oldestIndex {
					freeSlot(oldestIndex, removesSnow: true)
					freeIndex = oldestIndex
				}
			}
			guard let freeIndex else { continue }

			slotIdentifiers[freeIndex] = ledge.identifier
			ledgeInputs[freeIndex].seed = Float.random(in: 0.001..<1)
			clearIgnoreMask |= (UInt32(1) << UInt32(freeIndex))
		}

		for ledge in usableLedges {
			guard let slotIndex = slotIdentifiers.firstIndex(where: { $0 == ledge.identifier }) else { continue }

			ledgeInputs[slotIndex].frame = SIMD4<Float>(Float(ledge.frame.minX), Float(ledge.frame.minY), Float(ledge.frame.width), Float(ledge.frame.height))
			ledgeInputs[slotIndex].cornerRadius = Float(ledge.cornerRadius)
		}
		tabBarFrame = usableLedges.first(where: { $0.isTabBar == true })?.frame
	}

	private func freeSlot(_ index: Int, removesSnow: Bool) {
		slotIdentifiers[index] = nil
		slotDormantTimes[index] = nil
		ledgeInputs[index] = SnowLedgeInput()
		if removesSnow == true {
			killMask |= (UInt32(1) << UInt32(index))
		} else {
			clearIgnoreMask |= (UInt32(1) << UInt32(index))
		}
	}

	/// Throws the snow off the surfaces, and off the screen.
	func shake() {
		shakeAge = 0
	}

	/// Fades all snow out. New flakes start to fall after that.
	func dissolve() {
		if dissolveRemainingTime == nil {
			dissolveRemainingTime = Self.dissolveDuration
		}
	}

	/// What the GPU counted in a frame. It can be read when the GPU is done with the frame.
	func stats(ofFrame frame: Int) -> [UInt32] {
		return Array(UnsafeBufferPointer(start: statsBuffers[frame % Self.statsSlotCount].contents().assumingMemoryBound(to: UInt32.self), count: SnowShaders.statsLength))
	}

	/// Adds the simulation of the snow, and the drawing of it in the target, to the command buffer.
	func encode(into commandBuffer: MTLCommandBuffer, target: MTLTexture, input: Input) {
		time += input.deltaTime
		if let remainingTime = dissolveRemainingTime {
			dissolveRemainingTime = (remainingTime > input.deltaTime ? remainingTime - input.deltaTime : nil)
			needsReset = needsReset || (dissolveRemainingTime == nil)
		}
		// What the GPU counted a few frames ago is done by now.
		if frameIndex >= Self.framesInFlight {
			let stats = stats(ofFrame: frameIndex - Self.framesInFlight)
			grainCount = Int(stats[SnowShaders.grainStatsIndex])
			flakeCount = Int(stats[SnowShaders.flakeStatsIndex])
			// The thickness of the snow on the first ledge, in points: the snow of the tab bar tells it to the snow that hands over.
			handOverThickness = Float(stats[0]) * SnowShaders.grainArea / max(ledgeInputs[0].frame.z, 1)
		}
		encodeSimulation(into: commandBuffer, input: input)
		encodeDrawing(into: commandBuffer, target: target, input: input)
		frameIndex += 1
	}

	// MARK: - Privates

	private typealias Slot = SnowShaders.Slot

	private static let statsSlotCount = 4
	private static let minimumLedgeWidth = CGFloat(16)
	/// The surfaces that are scrolled away are checked once in this number of reads.
	private static let dormantCheckReads = 60
	private static let dissolveDuration = CGFloat(0.45)
	private static let shakeDuration = CGFloat(4)
	private static let substeps = 2
	private static let iterations = 4
	private static let library: MTLLibrary? = {
		do {
			return try MTLCreateSystemDefaultDevice()?.makeLibrary(source: SnowShaders.source, options: nil)
		} catch {
			assertionFailure("The shaders of the snow do not compile: \(error)")
			return nil
		}
	}()

	private let device: MTLDevice
	private let computePipelines: [String: MTLComputePipelineState]
	private let splatPipeline: MTLRenderPipelineState
	private let shadePipeline: MTLRenderPipelineState
	private let flakePipeline: MTLRenderPipelineState
	private let predictedBuffers: [MTLBuffer]
	private let statsBuffers: [MTLBuffer]
	private let handOverBuffers: [MTLBuffer]
	private let fixedBuffers: [(Slot, MTLBuffer)]
	private var gridCountsBuffer: MTLBuffer?
	private var gridIndicesBuffer: MTLBuffer?
	private var gridSize = SIMD2<Int>(0, 0)
	private var field: MTLTexture?
	private var time = CGFloat(0)
	private var ledgeInputs = [SnowLedgeInput](repeating: SnowLedgeInput(), count: SnowShaders.maximumLedges)
	private var slotIdentifiers = [SnowLedge.Identifier?](repeating: nil, count: SnowShaders.maximumLedges)
	/// When a surface was scrolled away, for the surfaces that are scrolled away.
	private var slotDormantTimes = [CGFloat?](repeating: nil, count: SnowShaders.maximumLedges)
	private var tabBarFrame: CGRect?
	private var clearIgnoreMask = UInt32(0)
	private var killMask = UInt32(0)
	private var readsSinceDormantCheck = 0
	private var needsReset = true
	private var grainCount = 0
	private var flakeCount = 0
	private var handOverThickness = Float(0)
	private var dissolveRemainingTime: CGFloat?
	private var shakeAge: CGFloat?

	private func encodeSimulation(into commandBuffer: MTLCommandBuffer, input: Input) {
		let gridWidth = max(1, Int((input.viewSize.width / CGFloat(SnowShaders.cellSize)).rounded(.up)))
		let gridHeight = max(1, Int((input.viewSize.height / CGFloat(SnowShaders.cellSize)).rounded(.up)))
		if gridWidth != gridSize.x || gridHeight != gridSize.y {
			gridSize = SIMD2<Int>(gridWidth, gridHeight)
			gridCountsBuffer = device.makeBuffer(length: 4 * gridWidth * gridHeight, options: .storageModeShared)
			gridCountsBuffer?.contents().initializeMemory(as: UInt8.self, repeating: 0, count: 4 * gridWidth * gridHeight)
			gridIndicesBuffer = device.makeBuffer(length: 4 * gridWidth * gridHeight * SnowShaders.bucketSize, options: .storageModePrivate)
		}
		guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }

		let statsBuffer = statsBuffers[frameIndex % Self.statsSlotCount]
		statsBuffer.contents().initializeMemory(as: UInt8.self, repeating: 0, count: SnowShaders.statsLength * 4)
		handOverBuffer = handOverBuffers[frameIndex % Self.statsSlotCount]
		handOverBuffer.contents().storeBytes(of: UInt32(0), as: UInt32.self)

		var params = SnowParams()
		params.viewSize = SIMD2<Float>(input.viewSize)
		params.gravityDirection = SIMD2<Float>(input.gravity)
		params.frameTime = Float(input.deltaTime)
		params.stepTime = params.frameTime / Float(Self.substeps)
		params.time = Float(time)
		params.isDissolving = (dissolveRemainingTime != nil || isSnowing == false ? 1 : 0)
		params.flakeCount = Float(flakeCount)
		params.capacity = UInt32(capacity)
		params.flakeCapacity = UInt32(flakeCapacity)
		params.gridWidth = UInt32(gridWidth)
		params.gridHeight = UInt32(gridHeight)
		params.clearIgnoreMask = clearIgnoreMask
		params.killMask = killMask
		params.scrollVelocity = SIMD2<Float>(scrollVelocity)
		params.substepCount = UInt32(Self.substeps)
		params.iterations = UInt32(Self.iterations)
		params.frameIndex = UInt32(truncatingIfNeeded: frameIndex)
		params.handsOver = (handsOverTabBarSnow == true ? 1 : 0)
		params.handOverOrigin = input.handedOverOrigin
		params.handOverThickness = handOverThickness
		// No tab bar is a place far below the screen.
		params.tabBarMinY = Float(tabBarFrame?.minY ?? 1_000_000)
		params.tabBarSlot = UInt32(slotIdentifiers.firstIndex(where: { $0?.isTabBar == true }) ?? Int(UInt32.max))
		clearIgnoreMask = 0
		killMask = 0
		if let age = shakeAge {
			params.shakeKick = (age == 0 ? 1 : 0)
			params.shakeAge = Float(age + input.deltaTime)
			shakeAge = (age + input.deltaTime < Self.shakeDuration ? age + input.deltaTime : nil)
		}

		params.ledgeCount = UInt32((slotIdentifiers.lastIndex(where: { $0 != nil }) ?? -1) + 1)
		var ledges = Array(ledgeInputs.prefix(max(1, Int(params.ledgeCount))))
		var touches = Array(input.touches.prefix(SnowShaders.maximumTouches))
		var taps = Array(input.taps.prefix(SnowShaders.maximumTaps))
		params.touchCount = UInt32(touches.count)
		params.tapCount = UInt32(taps.count)
		touches.append(SnowTouch())
		taps.append(SnowTap())

		for (slot, buffer) in fixedBuffers {
			encoder.setBuffer(buffer, offset: 0, index: slot.rawValue)
		}
		encoder.setBuffer(statsBuffer, offset: 0, index: Slot.stats.rawValue)
		encoder.setBuffer(handOverBuffer, offset: 0, index: Slot.handOver.rawValue)
		encoder.setBuffer(gridCountsBuffer, offset: 0, index: Slot.gridCounts.rawValue)
		encoder.setBuffer(gridIndicesBuffer, offset: 0, index: Slot.gridIndices.rawValue)
		encoder.setBuffer(input.handedOverSnow, offset: 0, index: Slot.handedOver.rawValue)
		encoder.setBytes(&ledges, length: MemoryLayout<SnowLedgeInput>.stride * ledges.count, index: Slot.ledgeInputs.rawValue)
		encoder.setBytes(&touches, length: MemoryLayout<SnowTouch>.stride * touches.count, index: Slot.touches.rawValue)
		encoder.setBytes(&taps, length: MemoryLayout<SnowTap>.stride * taps.count, index: Slot.taps.rawValue)

		func dispatch(_ name: String, count: Int) {
			guard let pipeline = computePipelines[name] else { return }

			encoder.setBytes(&params, length: MemoryLayout<SnowParams>.stride, index: Slot.params.rawValue)
			encoder.setComputePipelineState(pipeline)
			let width = min(pipeline.maxTotalThreadsPerThreadgroup, 128)
			encoder.dispatchThreadgroups(MTLSize(width: (count + width - 1) / width, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: width, height: 1, depth: 1))
		}

		if needsReset == true {
			needsReset = false
			dispatch("grainReset", count: max(capacity, flakeCapacity))
		}
		dispatch("prepareLedges", count: SnowShaders.maximumLedges)
		if input.handedOverSnow != nil {
			dispatch("ingestGrains", count: SnowShaders.handOverCapacity)
		}
		dispatch("grainFrame", count: capacity)
		if flakeCapacity > 0 {
			dispatch("flakeStep", count: flakeCapacity)
		}
		dispatch("collapseStep", count: SnowShaders.maximumLedges)

		for substep in 0..<Self.substeps {
			params.substepIndex = UInt32(substep)
			encoder.setBuffer(predictedBuffers[0], offset: 0, index: Slot.predicted.rawValue)
			dispatch("grainPredict", count: capacity)
			var inputIndex = 0
			for _ in 0..<Self.iterations {
				encoder.setBuffer(predictedBuffers[inputIndex], offset: 0, index: Slot.predicted.rawValue)
				encoder.setBuffer(predictedBuffers[1 - inputIndex], offset: 0, index: Slot.predictedOut.rawValue)
				dispatch("grainSolve", count: capacity)
				inputIndex = 1 - inputIndex
			}
			encoder.setBuffer(predictedBuffers[inputIndex], offset: 0, index: Slot.predicted.rawValue)
			dispatch("grainFinalize", count: max(capacity, gridWidth * gridHeight))
		}
		encoder.endEncoding()
	}

	private func encodeDrawing(into commandBuffer: MTLCommandBuffer, target: MTLTexture, input: Input) {
		let viewSize = SIMD2<Float>(input.viewSize)
		guard let fieldTexture = fieldTexture(for: viewSize) else { return }

		var uniforms = SnowRenderUniforms(viewSize: viewSize, opacity: Float(opacity), snowColor: input.palette.snow, shadeColor: input.palette.shade, shadowColor: input.palette.shadow, gravityDirection: SIMD2<Float>(input.gravity))
		let fieldPass = MTLRenderPassDescriptor()
		fieldPass.colorAttachments[0].texture = fieldTexture
		fieldPass.colorAttachments[0].loadAction = .clear
		fieldPass.colorAttachments[0].storeAction = .store
		fieldPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
		if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: fieldPass) {
			encoder.setRenderPipelineState(splatPipeline)
			encoder.setVertexBuffer(grainBuffer, offset: 0, index: 0)
			encoder.setVertexBytes(&uniforms, length: MemoryLayout<SnowRenderUniforms>.stride, index: 1)
			encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: capacity)
			encoder.endEncoding()
		}

		let targetPass = MTLRenderPassDescriptor()
		targetPass.colorAttachments[0].texture = target
		targetPass.colorAttachments[0].loadAction = .clear
		targetPass.colorAttachments[0].storeAction = .store
		targetPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
		guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: targetPass) else { return }

		// The snow on surfaces only shows below the navigation bar.
		let scissorTop = min(max(Int((Float(input.pileVisibleTop) * Float(target.height) / max(viewSize.y, 1)).rounded()), 0), target.height)
		if scissorTop < target.height {
			encoder.setScissorRect(MTLScissorRect(x: 0, y: scissorTop, width: target.width, height: target.height - scissorTop))
			encoder.setRenderPipelineState(shadePipeline)
			encoder.setFragmentTexture(fieldTexture, index: 0)
			encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SnowRenderUniforms>.stride, index: 0)
			encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
		}
		if flakeCapacity > 0 {
			encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: target.width, height: target.height))
			encoder.setRenderPipelineState(flakePipeline)
			encoder.setVertexBuffer(flakeBuffer, offset: 0, index: 0)
			encoder.setVertexBytes(&uniforms, length: MemoryLayout<SnowRenderUniforms>.stride, index: 1)
			encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SnowRenderUniforms>.stride, index: 1)
			encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: flakeCapacity)
		}
		encoder.endEncoding()
	}

	private func fieldTexture(for viewSize: SIMD2<Float>) -> MTLTexture? {
		let width = max(1, Int((viewSize.x * SnowShaders.fieldScale).rounded()))
		let height = max(1, Int((viewSize.y * SnowShaders.fieldScale).rounded()))
		if let field,
		   field.width == width,
		   field.height == height {
			return field
		}

		let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: width, height: height, mipmapped: false)
		descriptor.usage = [.renderTarget, .shaderRead]
		descriptor.storageMode = .private
		field = device.makeTexture(descriptor: descriptor)
		return field
	}
}

extension SIMD2 where Scalar == Float {
	init(_ point: CGPoint) {
		self.init(Float(point.x), Float(point.y))
	}

	init(_ vector: CGVector) {
		self.init(Float(vector.dx), Float(vector.dy))
	}

	init(_ size: CGSize) {
		self.init(Float(size.width), Float(size.height))
	}
}
