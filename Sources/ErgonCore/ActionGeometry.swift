import Foundation

// `NSRange`, `CGPoint`, `CGSize` and `CGRect` encode themselves as bare arrays. A tool publishes
// them as objects with named numbers instead, and generated bindings decode these shapes.

/// `{"location": 3, "length": 5}` for an `NSRange` parameter.
public struct ActionRange: Decodable, Sendable {
    /// Where the range starts.
    public let location: Int
    /// How many units it covers.
    public let length: Int
    /// The same range as an `NSRange`.
    public var value: NSRange { NSRange(location: location, length: length) }
}

/// `{"x": 1, "y": 2}` for a `CGPoint` parameter.
public struct ActionPoint: Decodable, Sendable {
    /// The horizontal position.
    public let x: Double
    /// The vertical position.
    public let y: Double
    /// The same point as a `CGPoint`.
    public var value: CGPoint { CGPoint(x: x, y: y) }
}

/// `{"width": 30, "height": 40}` for a `CGSize` parameter.
public struct ActionSize: Decodable, Sendable {
    /// The width.
    public let width: Double
    /// The height.
    public let height: Double
    /// The same size as a `CGSize`.
    public var value: CGSize { CGSize(width: width, height: height) }
}

/// `{"origin": {"x": 1, "y": 2}, "size": {"width": 30, "height": 40}}` for a `CGRect` parameter.
public struct ActionRect: Decodable, Sendable {
    /// The corner the rectangle starts from.
    public let origin: ActionPoint
    /// Its width and height.
    public let size: ActionSize
    /// The same rectangle as a `CGRect`.
    public var value: CGRect { CGRect(origin: origin.value, size: size.value) }
}
