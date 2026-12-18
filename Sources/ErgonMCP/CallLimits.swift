import Foundation

/// How often clients may call an app's tools.
///
/// Each kind of call has a burst and a steady rate. A client may make `burst` calls at once;
/// after that, one more every `60 / perMinute` seconds. Each client has its own allowance.
/// All clients together have four times one client's, so a client that reconnects to get a
/// new allowance soon runs into the app's total. A call over the limit fails with the code
/// `rate_limited` and `retryAfterSeconds`; it does not run and, for a write, nobody is asked.
public struct CallLimits: Sendable, Equatable {
    /// One kind of call's allowance.
    public struct Rate: Sendable, Equatable {
        /// Calls allowed at once. At least 1.
        public var burst: Int
        /// Calls added back per minute after the burst. At least 1.
        public var perMinute: Int

        /// Values below 1 are raised to 1.
        public init(burst: Int, perMinute: Int) {
            self.burst = max(1, burst)
            self.perMinute = max(1, perMinute)
        }
    }

    /// nil means not limited.
    public var reads: Rate?
    /// The allowance for writes; nil means not limited.
    public var writes: Rate?

    /// Limits for reads and writes; pass nil for a kind that is not limited.
    public init(reads: Rate?, writes: Rate?) {
        self.reads = reads
        self.writes = writes
    }

    /// 60 reads at once and 10 a second after that; 5 writes at once and one every two seconds.
    /// Every write still waits for a person, so the write limit is about how often they are asked.
    public static let standard = CallLimits(reads: Rate(burst: 60, perMinute: 600), writes: Rate(burst: 5, perMinute: 30))
    /// No limit on either kind, for tests and self-checks that call back to back.
    public static let unlimited = CallLimits(reads: nil, writes: nil)

    /// What all clients together may use, relative to one client.
    static let sharedFactor = 4
}

/// A token bucket: full at first, one token a call, refilled with time up to its size.
struct CallBucket {
    private var tokens: Double
    private var updated: Date
    private let size: Double
    private let perSecond: Double

    init(_ rate: CallLimits.Rate, factor: Int = 1, now: Date) {
        size = Double(rate.burst * factor)
        perSecond = Double(rate.perMinute * factor) / 60
        tokens = size
        updated = now
    }

    /// Seconds until a call is allowed, or nil when one is allowed now. Takes nothing.
    mutating func wait(now: Date) -> Double? {
        // A clock that went back refills nothing.
        tokens = min(size, tokens + max(0, now.timeIntervalSince(updated)) * perSecond)
        updated = now
        return tokens >= 1 ? nil : (1 - tokens) / perSecond
    }

    mutating func take() { tokens -= 1 }
}
