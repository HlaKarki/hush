import Foundation

extension ChromeFace {
    // JSON's true arrives as an NSNumber that bridges to 1, so a socket id refuses a boolean before it reads the number.
    public static func socketID(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number as? Int
    }
}
