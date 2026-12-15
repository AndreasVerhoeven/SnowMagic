//
//  SnowView+Surfaces.swift
//  SnowMagic
//
//  Created by Andreas Verhoeven on 14/12/2026.
//  Copyright © 2026 Andreas Verhoeven.
//

import UIKit

extension SnowView {
	/// The tab bar of the screen that the view is in: the responder chain leads from the view to the view controller of the screen.
	func findTabBar() -> UITabBar? {
		var responder: UIResponder? = next
		while let current = responder {
			if let viewController = current as? UIViewController {
				return viewController.tabBarController?.tabBar
			}

			responder = current.next
		}
		return nil
	}

	func makeLedges() -> [SnowLedge] {
		guard let collectionView else { return [] }

		visibleItemIdentifiers = []
		existingItemIdentifiers = nil
		existingSectionIdentifiers = nil
		for cell in collectionView.visibleCells {
			if let indexPath = collectionView.indexPath(for: cell), let itemIdentifier = (collectionView.dataSource as? SnowItemIdentifying)?.snowIdentifier(forItemAt: indexPath) {
				visibleItemIdentifiers.insert(itemIdentifier)
			}
		}

		var sectionBlockFrames = [Int: CGRect]()
		for cell in collectionView.visibleCells {
			guard
				let provider = cell as? SnowSurfaceProviding,
				let blockView = provider.snowSectionBlockView,
				cell.isHidden == false,
				let indexPath = collectionView.indexPath(for: cell)
			else {
				continue
			}

			sectionBlockFrames[indexPath.section] = (sectionBlockFrames[indexPath.section] ?? .null).union(drawnFrame(of: blockView, in: cell))
		}

		var ledges = [SnowLedge]()
		var scrollViews = [UIScrollView]()
		let identifying = collectionView.dataSource as? SnowItemIdentifying
		func appendLedges(of surfaces: [SnowSurface], in owner: UICollectionReusableView, at indexPath: IndexPath, isHeader: Bool) {
			let sectionIdentifier = identifying?.snowIdentifier(forSectionAt: indexPath.section) ?? AnyHashable(indexPath.section)
			for (index, surface) in surfaces.enumerated() where surface.view.isHidden == false {
				var frame = drawnFrame(of: surface.view, in: owner)
				let identifier: SnowLedge.Identifier
				if isHeader == true {
					identifier = .header(sectionIdentifier, surface: surface.key ?? index)
				} else if surface.coversSection == true {
					frame = frame.union(sectionBlockFrames[indexPath.section] ?? .null)
					identifier = .section(sectionIdentifier, surface: surface.key ?? index)
				} else {
					identifier = .item(identifying?.snowIdentifier(forItemAt: indexPath) ?? AnyHashable(indexPath), surface: surface.key ?? index)
				}
				ledges.append(SnowLedge(identifier: identifier, frame: frame, cornerRadius: surface.cornerRadius))
			}
		}

		for cell in collectionView.visibleCells {
			guard
				cell.isHidden == false,
				cell.alpha > 0.1,
				let provider = cell as? SnowSurfaceProviding,
				let indexPath = collectionView.indexPath(for: cell)
			else {
				continue
			}

			if let scrollView = provider.scrollViewToObserveForSnow {
				// The cells of a scroll view with its own layout move when it lays out, which is after this frame. Lay out now, so the surfaces are where the cells are drawn.
				scrollView.layoutIfNeeded()
				scrollViews.append(scrollView)
			}
			appendLedges(of: provider.snowSurfaces, in: cell, at: indexPath, isHeader: false)
		}

		let headerKind = UICollectionView.elementKindSectionHeader
		for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: headerKind) {
			guard
				let header = collectionView.supplementaryView(forElementKind: headerKind, at: indexPath) as? SnowSurfaceProviding,
				header.isHidden == false,
				header.alpha > 0.1
			else {
				continue
			}

			if let scrollView = header.scrollViewToObserveForSnow {
				scrollView.layoutIfNeeded()
				scrollViews.append(scrollView)
			}
			appendLedges(of: header.snowSurfaces, in: header, at: indexPath, isHeader: true)
		}

		if let tabBarLedge = makeTabBarLedge() {
			ledges.append(tabBarLedge)
		}
		observeScrollViews(scrollViews)
		return ledges
	}

	/// Why a surface that was there before is not there now: the item of its cell can be scrolled away, or it can be gone.
	func absence(of identifier: SnowLedge.Identifier) -> SnowLedge.Absence {
		let identifying = collectionView?.dataSource as? SnowItemIdentifying
		switch identifier {
			case .item(let itemIdentifier, _):
				// A cell that is on the screen without the surface has lost the surface.
				if visibleItemIdentifiers.contains(itemIdentifier) == true { return .removed }

				if existingItemIdentifiers == nil {
					existingItemIdentifiers = identifying?.snowItemIdentifiers ?? []
				}
				return (existingItemIdentifiers?.contains(itemIdentifier) == true ? .scrolledAway : .removed)

			case .section(let sectionIdentifier, _),
					.header(let sectionIdentifier, _):
				if existingSectionIdentifiers == nil {
					existingSectionIdentifiers = identifying?.snowSectionIdentifiers ?? []
				}
				return (existingSectionIdentifiers?.contains(sectionIdentifier) == true ? .scrolledAway : .removed)

			case .tabBar:
				return .scrolledAway
		}
	}

	/// Where a view of a cell is drawn: a cell that is animated into its place has its final place right away, and only its drawing moves.
	private func drawnFrame(of view: UIView, in cell: UIView) -> CGRect {
		let frame = view.convert(view.bounds, to: self)
		guard let presentation = cell.layer.presentation(), presentation.bounds.size == cell.layer.bounds.size else { return frame }

		return frame.offsetBy(dx: presentation.frame.minX - cell.layer.frame.minX, dy: presentation.frame.minY - cell.layer.frame.minY)
	}

	func makeTabBarLedge() -> SnowLedge? {
		// A tab bar that is not on the screen, because a screen that hides it was pushed, moves away without the snow. The snow stays where the tab bar was.
		guard
			let tabBar,
			let window,
			tabBar.window === window,
			tabBar.isHidden == false,
			tabBar.alpha > 0.1,
			window.bounds.intersects(tabBar.convert(tabBar.bounds, to: window))
		else {
			return lastTabBarLedge
		}

		let ledge: SnowLedge
		if let capsuleView = tabBar.floatingCapsuleView {
			let frame = capsuleView.convert(capsuleView.bounds, to: self)
			ledge = SnowLedge(identifier: .tabBar, frame: frame, cornerRadius: frame.height / 2)
		} else {
			ledge = SnowLedge(identifier: .tabBar, frame: tabBar.convert(tabBar.bounds, to: self), cornerRadius: 0)
		}
		lastTabBarLedge = ledge
		return ledge
	}
}
