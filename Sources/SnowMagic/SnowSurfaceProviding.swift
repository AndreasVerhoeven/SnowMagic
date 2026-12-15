//
//  SnowSurfaceProviding.swift
//  SnowMagic
//
//  Created by Andreas Verhoeven on 11/12/2026.
//  Copyright © 2026 Andreas Verhoeven.
//

import UIKit

/// A view with a top edge that can hold snow.
public struct SnowSurface {
	public let view: UIView
	public let cornerRadius: CGFloat
	/// The surface runs down to the last visible row of its section.
	public var coversSection: Bool
	/// Tells apart surfaces that come and go, like the cards of a carousel. Without it, the place in the list does that.
	public var key: Int?

	public init(view: UIView, cornerRadius: CGFloat, coversSection: Bool = false, key: Int? = nil) {
		self.view = view
		self.cornerRadius = cornerRadius
		self.coversSection = coversSection
		self.key = key
	}
}

// MARK: -

/// A cell or header that has surfaces with a top edge in the open. Snow settles on each of them.
public protocol SnowSurfaceProviding: UICollectionReusableView {
	var snowSurfaces: [SnowSurface] { get }
	/// The part of a row that belongs to the block of its section, for a surface that covers its section.
	var snowSectionBlockView: UIView? { get }
	/// A scroll view in the cell that moves the surfaces, like a carousel. The snow follows the surfaces while it scrolls.
	var scrollViewToObserveForSnow: UIScrollView? { get }
}

public extension SnowSurfaceProviding {
	var snowSectionBlockView: UIView? {
		return nil
	}

	var scrollViewToObserveForSnow: UIScrollView? {
		return nil
	}
}

// MARK: -

/// A data source that knows which item is at an index path and which section is at an index. The snow stays with the item and not with the cell, because cells are reused.
public protocol SnowItemIdentifying {
	func snowIdentifier(forItemAt indexPath: IndexPath) -> AnyHashable?
	func snowIdentifier(forSectionAt index: Int) -> AnyHashable?
	/// The identifiers of all items and all sections that are in the data source, whether their cells are on the screen or not.
	var snowItemIdentifiers: Set<AnyHashable> { get }
	var snowSectionIdentifiers: Set<AnyHashable> { get }
}
