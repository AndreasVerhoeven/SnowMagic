//
//  SnowMotionMonitor.swift
//  SnowMagic
//
//  Created by Andreas Verhoeven on 11/12/2026.
//  Copyright © 2026 Andreas Verhoeven.
//

import CoreMotion
import UIKit

/// Follows where gravity points on the screen, and notices when the user shakes the device.
final class SnowMotionMonitor {
	var shakeCallback: (() -> Void)?
	var interfaceOrientation = UIInterfaceOrientation.portrait
	/// The direction of gravity on the screen, with length 1.
	private(set) var gravity = CGVector(dx: 0, dy: 1)

	func start() {
		guard
			motionManager.isDeviceMotionAvailable == true,
			motionManager.isDeviceMotionActive == false
		else {
			return
		}

		motionManager.deviceMotionUpdateInterval = 1.0 / 60
		motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
			guard let self, let motion else { return }

			updateGravity(motion.gravity)
			detectShake(motion.userAcceleration, at: motion.timestamp)
		}
	}

	func stop() {
		motionManager.stopDeviceMotionUpdates()
		lastStrongAcceleration = nil
	}

	// MARK: - Privates

	/// A device that lies flat has no gravity on the screen. The bias makes the snow fall down then.
	private static let downwardBias = CGFloat(0.3)
	/// A shake is two hard moves in opposite directions within half a second.
	private static let shakeAcceleration = 1.6
	private static let shakeInterval = TimeInterval(0.5)

	private let motionManager = CMMotionManager()
	private var lastStrongAcceleration: CMAcceleration?
	private var lastStrongTimestamp = TimeInterval(0)

	private func updateGravity(_ deviceGravity: CMAcceleration) {
		let screenGravity: CGVector
		switch interfaceOrientation {
			case .portraitUpsideDown:
				screenGravity = CGVector(dx: -deviceGravity.x, dy: deviceGravity.y)

			case .landscapeLeft:
				screenGravity = CGVector(dx: deviceGravity.y, dy: deviceGravity.x)

			case .landscapeRight:
				screenGravity = CGVector(dx: -deviceGravity.y, dy: -deviceGravity.x)

			case .portrait,
					.unknown:
				screenGravity = CGVector(dx: deviceGravity.x, dy: -deviceGravity.y)

			@unknown default:
				screenGravity = CGVector(dx: deviceGravity.x, dy: -deviceGravity.y)
		}

		let biasedGravity = CGVector(dx: screenGravity.dx, dy: screenGravity.dy + Self.downwardBias)
		let length = max(hypot(biasedGravity.dx, biasedGravity.dy), 0.01)
		gravity = CGVector(dx: biasedGravity.dx / length, dy: biasedGravity.dy / length)
	}

	private func detectShake(_ acceleration: CMAcceleration, at timestamp: TimeInterval) {
		guard (acceleration.x * acceleration.x + acceleration.y * acceleration.y + acceleration.z * acceleration.z).squareRoot() > Self.shakeAcceleration else { return }

		if let previous = lastStrongAcceleration,
		   timestamp - lastStrongTimestamp < Self.shakeInterval,
		   acceleration.x * previous.x + acceleration.y * previous.y + acceleration.z * previous.z < 0 {
			lastStrongAcceleration = nil
			shakeCallback?()
		} else {
			lastStrongAcceleration = acceleration
			lastStrongTimestamp = timestamp
		}
	}
}
