import Darwin

/// The Mac's monotonic clock in milliseconds: the timeline iPhones and iPads lock onto.
enum HostClock {
    private static let msPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000
    }()

    static func ms(_ hostTime: UInt64) -> Double { Double(hostTime) * msPerTick }
    static var nowMs: Double { ms(mach_absolute_time()) }
}
