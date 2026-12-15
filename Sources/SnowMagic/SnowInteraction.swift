//
//  SnowInteraction.swift
//  SnowMagic
//
//  Created by Andreas Verhoeven on 15/12/2026.
//  Copyright © 2026 Andreas Verhoeven.
//

import UIKit

/// Lets it snow on the content of a collection view while the interaction is on it:
///
///     collectionView.addInteraction(SnowInteraction())
///
/// The cells and headers that conform to `SnowSurfaceProviding` tell it where the snow settles.
public final class SnowInteraction: NSObject, UIInteraction {
	/// Whether it snows in every snow interaction. The choice is kept on the device.
	public static var isEnabled: Bool {
		get {
			return UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
		}

		set {
			UserDefaults.standard.set(newValue, forKey: enabledKey)
		}
	}

	/// The snow interaction that is on the view, if there is one.
	public static func existing(on view: UIView) -> SnowInteraction? {
		return view.interactions.first(where: { $0 is SnowInteraction }) as? SnowInteraction
	}

	public override init() {
		super.init()
	}

	// MARK: - Privates

	private static let enabledKey = "SnowMagicIsEnabled"
	/// The number of snow interactions that are on a view. The snow of the tab bar stays while there is one, and goes with the last one.
	private static var attachedCount = 0

	private var snowView: SnowView?

	// MARK: - UIInteraction

	public private(set) weak var view: UIView?

	public func willMove(to view: UIView?) {
	}

	public func didMove(to view: UIView?) {
		let wasAttached = (self.view != nil)
		self.view = view
		if view != nil && wasAttached == false {
			Self.attachedCount += 1
		} else if view == nil && wasAttached == true {
			Self.attachedCount -= 1
			if Self.attachedCount <= 0 {
				TabBarSnow.removeAll()
			}
		}
		snowView?.removeFromSuperview()
		snowView = nil
		if let collectionView = view as? UICollectionView {
			let snowView = SnowView()
			collectionView.addSubview(snowView)
			self.snowView = snowView
		}
	}
}
