import CoreGraphics
import RawEditEditor

/// Room between a box and the grid in it, in points.
public struct GridMargins: Equatable, Sendable {
	public var top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat

	public init(top: CGFloat = 0, left: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0) {
		self.top = top
		self.left = left
		self.bottom = bottom
		self.right = right
	}
}

/// A box with a grid in it: how many cells fit, and which one is where. For programs that
/// draw the grid into something of their own; y grows downwards, and the box begins at 0, 0.
public struct GridBox: Equatable, Sendable {
	public var size: CGSize
	public var margins: GridMargins
	public var cellSize: CGSize

	public init(size: CGSize, margins: GridMargins = GridMargins(), cellSize: CGSize) {
		self.size = size
		self.margins = margins
		self.cellSize = cellSize
	}

	/// What the margins leave.
	public var content: CGRect {
		CGRect(
			x: margins.left, y: margins.top,
			width: max(size.width - margins.left - margins.right, 0),
			height: max(size.height - margins.top - margins.bottom, 0))
	}

	/// Whole cells that fit. A box made exactly for so many has room for that many, whatever
	/// becomes of the last digits.
	public var columns: Int { max(Int((content.width / cellSize.width + 1e-6).rounded(.down)), 1) }
	public var rows: Int { max(Int((content.height / cellSize.height + 1e-6).rounded(.down)), 1) }

	/// How many rows there is room for, with the part of one that is left at the bottom.
	public var rowRoom: Double { max(Double(content.height / cellSize.height), 1) }

	/// Rows to ask for besides `rows`, so that all of the box is drawn (`Editor.render(extraRows:)`):
	/// the one that is cut at the bottom, and one more if the first is partly above the box.
	public func extraRows(topShift: Double = 0) -> Int {
		max(Int((topShift + rowRoom - 1e-6).rounded(.up)) - rows, 0)
	}

	/// The cell at a point of the box; less than 0, or past the last one, outside the grid.
	/// `topShift`: the frame's, if its first row is partly above the box.
	public func cell(at point: CGPoint, topShift: Double = 0) -> (column: Int, row: Int) {
		(
			Int(((point.x - margins.left) / cellSize.width).rounded(.down)),
			Int(((point.y - margins.top) / cellSize.height + CGFloat(topShift)).rounded(.down))
		)
	}

	/// Where some cells are in the box.
	public func rect(column: Int, row: Int, columns: Int = 1, rows: Int = 1, topShift: Double = 0) -> CGRect {
		CGRect(
			x: margins.left + CGFloat(column) * cellSize.width, y: margins.top + (CGFloat(row) - CGFloat(topShift)) * cellSize.height,
			width: CGFloat(columns) * cellSize.width, height: CGFloat(rows) * cellSize.height)
	}
}
