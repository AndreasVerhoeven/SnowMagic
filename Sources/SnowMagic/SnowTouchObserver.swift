//
//  SnowTouchObserver.swift
//  SnowMagic
//
//  Created by Andreas Verhoeven on 12/12/2026.
//  Copyright © 2026 Andreas Verhoeven.
//

import UIKit.UIGestureRecognizerSubclass

/// Watches the touches on a window and never recognizes a gesture, so it cannot delay, cancel or block any touch. It tells where a finger swiped sideways over the snow, and where the screen was tapped.
final class SnowTouchObserver: UIGestureRecognizer, UIGestureRecognizerDelegate {
	/// The view whose coordinates are used for the places of the touches.
	weak var coordinateView: UIView?

	init() {
		super.init(target: nil, action: nil)

		cancelsTouchesInView = false
		delaysTouchesBegan = false
		delaysTouchesEnded = false
		delegate = self
	}

	/// The swipe of the finger since the last call, and the taps.
	func takeInput(deltaTime: CGFloat) -> (touches: [SnowTouch], taps: [SnowTap]) {
		defer {
			reportedPoint = fingerPoint
			pendingTaps = []
		}

		var touches = [SnowTouch]()
		if let fingerPoint, let reportedPoint {
			let velocity = CGVector(dx: (fingerPoint.x - reportedPoint.x) / deltaTime, dy: (fingerPoint.y - reportedPoint.y) / deltaTime)
			// Scrolling up and down is not a swipe.
			if abs(velocity.dx) > Self.minimumSwipeSpeed && abs(velocity.dx) > abs(velocity.dy) * Self.minimumSideways {
				touches.append(SnowTouch(from: SIMD2<Float>(reportedPoint), to: SIMD2<Float>(fingerPoint), velocity: SIMD2<Float>(velocity)))
			}
		}
		return (touches, pendingTaps)
	}

	// MARK: - Privates

	private static let minimumSwipeSpeed = CGFloat(180)
	private static let minimumSideways = CGFloat(1.2)
	private static let maximumTapDuration = TimeInterval(0.35)
	private static let maximumTapTravel = CGFloat(14)

	private var fingerPoint: CGPoint?
	private var reportedPoint: CGPoint?
	private var startPoint = CGPoint.zero
	private var startTimestamp = TimeInterval(0)
	private var pendingTaps = [SnowTap]()

	private func location(of touch: UITouch) -> CGPoint {
		return touch.location(in: coordinateView ?? view)
	}

	// MARK: - UIGestureRecognizer

	override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
		return false
	}

	override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
		return false
	}

	override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
		guard let touch = touches.first else { return }

		startPoint = location(of: touch)
		startTimestamp = touch.timestamp
		fingerPoint = startPoint
		reportedPoint = startPoint
	}

	override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
		if let touch = touches.first {
			fingerPoint = location(of: touch)
		}
	}

	override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
		if let touch = touches.first {
			let point = location(of: touch)
			if touch.timestamp - startTimestamp < Self.maximumTapDuration && hypot(point.x - startPoint.x, point.y - startPoint.y) < Self.maximumTapTravel {
				pendingTaps.append(SnowTap(position: SIMD2<Float>(point), strength: 1))
			}
		}
		state = .failed
	}

	override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
		state = .failed
	}

	override func reset() {
		super.reset()

		fingerPoint = nil
		reportedPoint = nil
	}

	// MARK: - UIGestureRecognizerDelegate

	func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
		return true
	}
}
