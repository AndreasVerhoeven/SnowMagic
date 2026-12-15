//
//  SnowView.swift
//  SnowMagic
//
//  Created by Andreas Verhoeven on 11/12/2026.
//  Copyright © 2026 Andreas Verhoeven.
//

import MetalKit
import UIKit

/// Lets it snow on the content of a collection view. A `SnowInteraction` on the collection view puts it there, and takes it away.
///
/// The cells and headers that conform to `SnowSurfaceProviding` tell it where the snow settles. The snow slides when the device tilts, falls off when the content scrolls fast, and falls off the screen when the device is shaken. The view has no touches.
final class SnowView: MTKView, MTKViewDelegate {
	init() {
		super.init(frame: .zero, device: MTLCreateSystemDefaultDevice())

		configureForSnow()
		// The snow is shown with the same transaction as the content that scrolls under it.
		(layer as? CAMetalLayer)?.presentsWithTransaction = true
		layer.zPosition = 1000
		delegate = self
		motionMonitor.shakeCallback = { [weak self] in
			self?.renderer?.shake()
			self?.tabBarSnow?.renderer?.shake()
		}
		if let device {
			renderer = SnowRenderer(device: device, colorPixelFormat: colorPixelFormat)
			renderer?.handsOverTabBarSnow = true
			commandQueue = device.makeCommandQueue()
		}
	}

	@available(*, unavailable)
	required init(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	// MARK: - Internals, for the extensions

	var collectionView: UICollectionView? {
		return superview as? UICollectionView
	}

	weak var tabBar: UITabBar?
	/// The last place of the tab bar, in this view. It stays while the tab bar is not on the screen.
	var lastTabBarLedge: SnowLedge?

	/// The items whose cells are on the screen, read with the surfaces.
	var visibleItemIdentifiers = Set<AnyHashable>()
	/// The items and sections of the data source, made when a read needs them.
	var existingItemIdentifiers: Set<AnyHashable>?
	var existingSectionIdentifiers: Set<AnyHashable>?

	/// Makes the view read the surfaces in every frame while one of these scroll views scrolls.
	func observeScrollViews(_ scrollViews: [UIScrollView]) {
		let identifiers = Set(scrollViews.map { ObjectIdentifier($0) })
		indexedByScrollViewIdentifierObservations = indexedByScrollViewIdentifierObservations.filter { identifiers.contains($0.key) }
		for scrollView in scrollViews where indexedByScrollViewIdentifierObservations[ObjectIdentifier(scrollView)] == nil {
			indexedByScrollViewIdentifierObservations[ObjectIdentifier(scrollView)] = scrollView.observe(\.contentOffset) { [weak self] _, _ in
				self?.didObservedScrollViewScroll = true
				self?.scrollViewDidScroll()
			}
		}
	}

	// MARK: - Privates

	private static let stillLedgeUpdateFrames = 8
	/// A screen that comes back is still laid out and scrolled into place in the first moments: the surfaces are read in every frame until then.
	private static let settleFrames = 20
	/// The snow runs as fast as the screen while the content moves, so it keeps up with it. It keeps that frame rate a little longer, so the frame rate does not change back and forth.
	private static let calmFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
	private static let fastFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
	private static let fastFrameRateHoldTime = CFTimeInterval(0.5)
	/// The scroll speed follows the content offset a little slowly, and has a maximum, so one jump of the offset cannot make snow come loose.
	private static let scrollVelocityResponse = CGFloat(12)
	private static let maximumScrollSpeed = CGFloat(6000)
	/// The scrolling draws the snow when it has not been drawn for this long, and the display link takes over when the scrolling has not drawn for this number of frames.
	private static let minimumScrollDrawInterval = CFTimeInterval(0.006)
	private static let scrollDrawHandoverFrames = 1.5

	private let motionMonitor = SnowMotionMonitor()
	private let touchObserver = SnowTouchObserver()
	private var renderer: SnowRenderer?
	private var tabBarSnow: TabBarSnow?
	private var commandQueue: MTLCommandQueue?
	private var contentOffsetObservation: NSKeyValueObservation?
	private var indexedByScrollViewIdentifierObservations = [ObjectIdentifier: NSKeyValueObservation]()
	private var didObservedScrollViewScroll = false
	private var displayLink: CADisplayLink?
	private var lastDrawTimestamp = CFTimeInterval(0)
	/// When a scroll view that moved drew the snow last: the display link leaves the drawing to the scrolling while that goes on.
	private var lastScrollDrawTimestamp = CFTimeInterval(0)
	private var lastMovementTimestamp: CFTimeInterval?
	private var pileVisibleTop = CGFloat(0)
	private var lastContentOffset = CGPoint.zero
	private var scrollVelocity = CGVector.zero
	private var framesSinceLedgeUpdate = 0
	private var framesSinceStart = 0
	private var inFlightCommandBuffers = [MTLCommandBuffer]()
	/// The frame that waits for the view to give a drawable, see `draw(in:)`.
	private var pendingFrame: (() -> Void)?
	private var cachedPalette: SnowPalette?

	/// The content of a collection view scrolls, and so do its subviews: this keeps the view on the part that shows.
	private func pin() {
		if let collectionView, frame != collectionView.bounds {
			// Not animated, also when the scroll view animates its offset: the picture then moves with the content, like the cells do, instead of staying on the screen.
			UIView.performWithoutAnimation {
				frame = collectionView.bounds
			}
		}
	}

	private func start() {
		guard
			displayLink == nil,
			UIAccessibility.isReduceMotionEnabled == false,
			ProcessInfo.processInfo.isLowPowerModeEnabled == false,
			let window,
			renderer != nil,
			collectionView != nil
		else {
			return
		}

		pin()
		tabBar = findTabBar()
		if let tabBar {
			tabBarSnow = TabBarSnow.snow(for: tabBar)
			tabBarSnow?.owner = self
		}
		touchObserver.coordinateView = self
		window.addGestureRecognizer(touchObserver)
		framesSinceLedgeUpdate = Self.stillLedgeUpdateFrames
		framesSinceStart = 0
		lastContentOffset = collectionView?.contentOffset ?? .zero
		scrollVelocity = .zero
		lastDrawTimestamp = 0
		lastScrollDrawTimestamp = 0
		lastMovementTimestamp = nil
		motionMonitor.start()
		displayLink = CADisplayLink(target: self, selector: #selector(displayLinkFired(_:)))
		displayLink?.preferredFrameRateRange = Self.calmFrameRateRange
		displayLink?.add(to: .main, forMode: .common)
	}

	private func stop() {
		displayLink?.invalidate()
		displayLink = nil
		motionMonitor.stop()
		indexedByScrollViewIdentifierObservations.removeAll()
		touchObserver.view?.removeGestureRecognizer(touchObserver)
		if tabBarSnow?.owner === self {
			tabBarSnow?.owner = nil
		}
	}

	@objc private func displayLinkFired(_ displayLink: CADisplayLink) {
		// While the content scrolls, the scrolling draws the snow, with the offset that the content is shown with.
		guard CACurrentMediaTime() - lastScrollDrawTimestamp > displayLink.duration * Self.scrollDrawHandoverFrames else { return }

		drawFrame(isSynchronized: false)
	}

	/// Draws the snow when a scroll view that it follows has moved, in the same frame as the content, so the snow is where the content is shown.
	private func scrollViewDidScroll() {
		pin()
		guard displayLink != nil, CACurrentMediaTime() - lastDrawTimestamp > Self.minimumScrollDrawInterval else { return }

		lastScrollDrawTimestamp = CACurrentMediaTime()
		drawFrame(isSynchronized: true)
	}

	/// - Parameter isSynchronized: Whether the snow must be shown in the same frame as the content that moved. That makes the main thread wait for the GPU, so it is only for frames that follow the content.
	private func drawFrame(isSynchronized: Bool) {
		guard let collectionView, let renderer else {
			stop()
			return
		}

		let now = CACurrentMediaTime()
		// A pause, like the app going to the background, must not make the snow jump.
		let frameTime = CGFloat(min(max(now - (lastDrawTimestamp > 0 ? lastDrawTimestamp : now - 1.0 / 60), 1.0 / 240), 1.0 / 30))
		lastDrawTimestamp = now

		renderer.isSnowing = SnowInteraction.isEnabled
		if renderer.isSnowing == false {
			guard renderer.isEmpty == false || tabBarSnow?.isEmpty == false else { return }

			renderer.dissolve()
			tabBarSnow?.renderer?.dissolve()
		}

		// The surfaces are read again in every frame while the content moves, and now and then when it is still.
		let isAnimating = collectionView.visibleCells.contains { $0.layer.animationKeys()?.isEmpty == false }
		let isScrolling = (collectionView.isDragging == true || collectionView.isDecelerating == true || collectionView.contentOffset != lastContentOffset || didObservedScrollViewScroll == true || isAnimating == true)
		// The content scrolls the other way than the content offset.
		let instantVelocity = CGVector(dx: (lastContentOffset.x - collectionView.contentOffset.x) / frameTime, dy: (lastContentOffset.y - collectionView.contentOffset.y) / frameTime)
		let instantSpeed = hypot(instantVelocity.dx, instantVelocity.dy)
		let speedScale = (instantSpeed > Self.maximumScrollSpeed ? Self.maximumScrollSpeed / instantSpeed : 1)
		let response = min(1, frameTime * Self.scrollVelocityResponse)
		scrollVelocity = CGVector(dx: scrollVelocity.dx + (instantVelocity.dx * speedScale - scrollVelocity.dx) * response, dy: scrollVelocity.dy + (instantVelocity.dy * speedScale - scrollVelocity.dy) * response)
		renderer.scrollVelocity = scrollVelocity
		lastContentOffset = collectionView.contentOffset
		didObservedScrollViewScroll = false
		if isScrolling == true || collectionView.isTracking == true {
			lastMovementTimestamp = now
		}
		let touchInput = touchObserver.takeInput(deltaTime: frameTime)
		if touchInput.touches.isEmpty == false || touchInput.taps.isEmpty == false {
			lastMovementTimestamp = now
		}
		let isFast = (now - (lastMovementTimestamp ?? now - Self.fastFrameRateHoldTime) < Self.fastFrameRateHoldTime)
		displayLink?.preferredFrameRateRange = (isFast == true ? Self.fastFrameRateRange : Self.calmFrameRateRange)
		framesSinceLedgeUpdate += 1
		framesSinceStart += 1
		if isScrolling == true || framesSinceStart <= Self.settleFrames || framesSinceLedgeUpdate >= Self.stillLedgeUpdateFrames {
			framesSinceLedgeUpdate = 0
			// A read that finds no cell at all tells nothing: the content is not laid out yet, and the snow stays as it is.
			if collectionView.visibleCells.isEmpty == false {
				renderer.updateLedges(makeLedges(), absenceOf: { absence(of: $0) })
			}
			// The navigation bar only hides snow when the content is under it: at the top of the content nothing is, and snow that is thrown up there is not cut off.
			let isContentUnderBar = (collectionView.contentOffset.y + collectionView.adjustedContentInset.top > 0.5)
			pileVisibleTop = (isContentUnderBar == true ? convert(collectionView.bounds, from: collectionView).minY + collectionView.safeAreaInsets.top : 0)
		}

		pin()
		motionMonitor.interfaceOrientation = window?.windowScene?.interfaceOrientation ?? .portrait
		render(input: SnowRenderer.Input(viewSize: bounds.size, gravity: motionMonitor.gravity, deltaTime: frameTime, palette: palette, touches: touchInput.touches, taps: touchInput.taps, pileVisibleTop: pileVisibleTop), isSynchronized: isSynchronized)
	}

	/// Gives the GPU a new frame only when it did not fall behind. The snow on surfaces only shows below `pileVisibleTop`, so it does not cover the navigation bar.
	private func render(input: SnowRenderer.Input, isSynchronized: Bool) {
		inFlightCommandBuffers.removeAll { $0.status.rawValue >= MTLCommandBufferStatus.completed.rawValue }
		guard renderer != nil, drawableSize.width > 0, inFlightCommandBuffers.count < SnowRenderer.framesInFlight else { return }

		// The snow on the tab bar is moved by the snow view that is showing now.
		var tabBarLedge: SnowLedge?
		if let tabBarSnow, tabBarSnow.owner === self, let ledge = makeTabBarLedge() {
			tabBarSnow.updateFrame()
			tabBarLedge = (tabBarSnow.canDraw(around: ledge.frame) == true ? ledge : nil)
		}
		renderer?.handsOverTabBarSnow = (tabBarLedge != nil)
		// The view gives the next drawable when it is done with the drawing of this one.
		pendingFrame = { [weak self] in
			self?.encodeFrame(input: input, tabBarLedge: tabBarLedge, isSynchronized: isSynchronized)
		}
		draw()
	}

	private func encodeFrame(input: SnowRenderer.Input, tabBarLedge: SnowLedge?, isSynchronized: Bool) {
		guard
			let renderer,
			let drawable = currentDrawable,
			let commandBuffer = commandQueue?.makeCommandBuffer()
		else {
			return
		}

		renderer.encode(into: commandBuffer, target: drawable.texture, input: input)
		// The snow that lies on the tab bar goes to the snow of the tab bar, in the same command buffer.
		if let tabBarSnow, let tabBarLedge {
			tabBarSnow.encode(into: commandBuffer, handedOverSnow: renderer.handOverBuffer, ledge: tabBarLedge, input: input)
		}
		(layer as? CAMetalLayer)?.presentsWithTransaction = isSynchronized
		if isSynchronized == true {
			// The snow is shown with the same transaction as the content that moved: in the same frame.
			commandBuffer.commit()
			commandBuffer.waitUntilScheduled()
			drawable.present()
		} else {
			commandBuffer.present(drawable)
			commandBuffer.commit()
		}
		inFlightCommandBuffers.append(commandBuffer)
	}

	private var palette: SnowPalette {
		if let cachedPalette { return cachedPalette }

		let outline = rgba(.opaqueSeparator)
		let palette = SnowPalette(
			snow: SIMD4<Float>(1, 1, 1, 1),
			shade: SIMD4<Float>(outline.x * 0.8, outline.y * 0.84, outline.z * 0.92, 1),
			shadow: SIMD4<Float>(outline.x * 0.55, outline.y * 0.55, outline.z * 0.6, 0.3)
		)
		cachedPalette = palette
		return palette
	}

	private func rgba(_ color: UIColor) -> SIMD4<Float> {
		let color = CIColor(color: color.resolvedColor(with: traitCollection))
		return SIMD4<Float>(Float(color.red), Float(color.green), Float(color.blue), Float(color.alpha))
	}

	// MARK: - MTKViewDelegate

	func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
	}

	func draw(in view: MTKView) {
		pendingFrame?()
		pendingFrame = nil
	}

	// MARK: - UIView

	override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
		super.traitCollectionDidChange(previousTraitCollection)

		cachedPalette = nil
	}

	override func didMoveToSuperview() {
		super.didMoveToSuperview()

		contentOffsetObservation = (superview as? UIScrollView)?.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
			self?.scrollViewDidScroll()
		}
		pin()
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()

		if let screen = window?.screen {
			contentScaleFactor = min(screen.scale, 2)
			start()
		} else {
			stop()
		}
	}
}

// MARK: -

extension MTKView {
	/// Makes the view a transparent picture without touches that the snow draws in whenever it wants to.
	func configureForSnow() {
		backgroundColor = .clear
		isOpaque = false
		isUserInteractionEnabled = false
		accessibilityElementsHidden = true
		isPaused = true
		enableSetNeedsDisplay = false
		framebufferOnly = true
		colorPixelFormat = .bgra8Unorm
		clearColor = MTLClearColorMake(0, 0, 0, 0)
	}
}
