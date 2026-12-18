import Foundation

// `NSRange`, `CGPoint`, `CGSize` and `CGRect` encode themselves as bare arrays. A tool publishes
// them as objects with named numbers instead, and generated bindings decode these shapes.

/// `{"location": 3, "length": 5}` for an `NSRange` parameter.
public struct ActionRange: Decodable, Sendable {
    public let location: Int
    public let length: Int
    public var value: NSRange { NSRange(location: location, length: length) }
}

/// `{"x": 1, "y": 2}` for a `CGPoint` parameter.
public struct ActionPoint: Decodable, Sendable {
    public let x: Double
    public let y: Double
    public var value: CGPoint { CGPoint(x: x, y: y) }
}

/// `{"width": 30, "height": 40}` for a `CGSize` parameter.
public struct ActionSize: Decodable, Sendable {
    public let width: Double
    public let height: Double
    public var value: CGSize { CGSize(width: width, height: height) }
}

/// `{"origin": {"x": 1, "y": 2}, "size": {"width": 30, "height": 40}}` for a `CGRect` parameter.
public struct ActionRect: Decodable, Sendable {
    public let origin: ActionPoint
    public let size: ActionSize
    public var value: CGRect { CGRect(origin: origin.value, size: size.value) }
}
