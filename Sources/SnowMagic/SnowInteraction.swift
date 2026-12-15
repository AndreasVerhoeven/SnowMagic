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

	private var snowView: SnowView?

	// MARK: - UIInteraction

	public private(set) weak var view: UIView?

	public func willMove(to view: UIView?) {
	}

	public func didMove(to view: UIView?) {
		self.view = view
		snowView?.removeFromSuperview()
		snowView = nil
		if let collectionView = view as? UICollectionView {
			let snowView = SnowView()
			collectionView.addSubview(snowView)
			self.snowView = snowView
		}
	}
}
