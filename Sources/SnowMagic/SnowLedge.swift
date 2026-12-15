//
//  SnowLedge.swift
//  SnowMagic
//
//  Created by Andreas Verhoeven on 11/12/2026.
//  Copyright © 2026 Andreas Verhoeven.
//

import CoreGraphics

/// A surface that can hold snow, like the top edge of a card with rounded corners.
struct SnowLedge {
	/// Cells are reused, so the identifiers are the identifiers of the items and the sections that the cells show.
	enum Identifier: Hashable {
		case item(AnyHashable, surface: Int)
		case section(AnyHashable, surface: Int)
		case header(AnyHashable, surface: Int)
		case tabBar

		var isTabBar: Bool {
			switch self {
				case .tabBar:
					return true

				case .item,
						.section,
						.header:
					return false
			}
		}
	}

	/// Why a surface that was in the list is not in the list anymore.
	enum Absence {
		/// The surface is scrolled away, and it still exists: its snow waits for it.
		case scrolledAway
		/// The surface does not exist anymore: its snow falls.
		case removed
	}

	let identifier: Identifier
	let frame: CGRect
	let cornerRadius: CGFloat

	var isTabBar: Bool {
		return identifier.isTabBar
	}
}
