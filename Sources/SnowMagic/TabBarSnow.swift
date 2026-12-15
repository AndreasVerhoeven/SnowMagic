//
//  TabBarSnow.swift
//  SnowMagic
//
//  Created by Andreas Verhoeven on 14/12/2026.
//  Copyright © 2026 Andreas Verhoeven.
//

import MetalKit
import UIKit

/// The snow that lies on a tab bar. Every `SnowView` of the screens in the tab bar hands the snow that lands on the tab bar over to it, and moves it. It is an interaction of the tab bar, so it lives and goes with the tab bar. Its view is a subview of the tab bar, above the content of the tab bar.
final class TabBarSnow: NSObject, UIInteraction {
	/// The snow of the tab bar. It is added to the tab bar the first time.
	static func snow(for tabBar: UITabBar) -> TabBarSnow {
		for case let snow as TabBarSnow in tabBar.interactions {
			return snow
		}

		let snow = TabBarSnow()
		tabBar.addInteraction(snow)
		allSnows.add(snow)
		return snow
	}

	/// Takes the snow off every tab bar, with its picture. It starts again, empty, when it snows again.
	static func removeAll() {
		for snow in allSnows.allObjects {
			snow.view?.removeInteraction(snow)
		}
		allSnows.removeAllObjects()
	}

	/// The snow view that moves the snow now. The snow view of another tab takes over when it comes in.
	weak var owner: AnyObject?
	let snowView = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
	let renderer: SnowRenderer?

	var isEmpty: Bool {
		return renderer?.isEmpty ?? true
	}

	/// Puts the snow view around the tab bar.
	func updateFrame() {
		guard let tabBar = view as? UITabBar else { return }

		let rect = Self.rect(around: tabBar.floatingCapsuleView?.frame ?? tabBar.bounds)
		if snowView.frame != rect {
			snowView.frame = rect
		}
	}

	/// Whether the snow view has a picture for the snow around a tab bar that is there, in the space of the snow view that hands over.
	func canDraw(around ledgeFrame: CGRect) -> Bool {
		let rect = Self.rect(around: ledgeFrame)
		return snowView.drawableSize.width > 0 && abs(snowView.bounds.width - rect.width) < 1 && abs(snowView.bounds.height - rect.height) < 1
	}

	/// Adds the work for one frame to the command buffer, after the work of the snow that hands over.
	/// - Parameters:
	///   - handedOverSnow: The grains that the snow that hands over put in its buffer in this frame.
	///   - ledge: The tab bar, in the space of the snow view that hands over.
	///   - input: The frame of the snow view that hands over.
	func encode(into commandBuffer: MTLCommandBuffer, handedOverSnow: MTLBuffer, ledge: SnowLedge, input: SnowRenderer.Input) {
		guard let renderer, let drawable = snowView.currentDrawable else { return }

		let rect = Self.rect(around: ledge.frame)
		let origin = SIMD2<Float>(rect.origin)
		renderer.updateLedges([SnowLedge(identifier: .tabBar, frame: CGRect(x: Self.insets.left, y: Self.insets.top, width: ledge.frame.width, height: ledge.frame.height), cornerRadius: ledge.cornerRadius)])
		var barInput = input
		barInput.viewSize = rect.size
		barInput.touches = input.touches.map { SnowTouch(from: $0.from - origin, to: $0.to - origin, velocity: $0.velocity) }
		barInput.taps = input.taps.map { SnowTap(position: $0.position - origin, strength: $0.strength) }
		barInput.pileVisibleTop = 0
		barInput.handedOverSnow = handedOverSnow
		barInput.handedOverOrigin = origin
		renderer.encode(into: commandBuffer, target: drawable.texture, input: barInput)
		commandBuffer.present(drawable)
	}

	// MARK: - Privates

	private static let allSnows = NSHashTable<TabBarSnow>.weakObjects()

	/// How far the snow goes above the tab bar, to the sides of it and below it: it lies on the tab bar and hangs over its sides.
	private static let insets = UIEdgeInsets(top: 40, left: 8, bottom: 8, right: 8)

	private override init() {
		snowView.configureForSnow()
		if let device = snowView.device {
			renderer = SnowRenderer(device: device, colorPixelFormat: snowView.colorPixelFormat, capacity: 3072, flakeCapacity: 0)
		} else {
			renderer = nil
		}

		super.init()
	}

	private static func rect(around rect: CGRect) -> CGRect {
		return CGRect(x: rect.minX - insets.left, y: rect.minY - insets.top, width: rect.width + insets.left + insets.right, height: rect.height + insets.top + insets.bottom)
	}

	// MARK: - UIInteraction

	private(set) weak var view: UIView?

	func willMove(to view: UIView?) {
		snowView.removeFromSuperview()
	}

	func didMove(to view: UIView?) {
		self.view = view
		view?.addSubview(snowView)
	}
}

// MARK: -

extension UITabBar {
	/// The capsule of the floating tab bar of iOS 26: only this subview has the frame of the visible tab bar. A tab bar in the old design has no capsule.
	var floatingCapsuleView: UIView? {
		guard #available(iOS 26, *), Bundle.main.object(forInfoDictionaryKey: "UIDesignRequiresCompatibility") as? Bool != true else { return nil }

		return subviews.first(where: { ($0 is MTKView) == false })
	}
}
