import Foundation

// GHOST: Telegram turns the holiday tab icons on for a single year. Here they come back every year, from December 24
// through January 10 in the device's time zone.
public func useSpecialTabBarIcons() -> Bool {
    return isHolidayTabBarDate(Date(), timeZone: .current)
}

func isHolidayTabBarDate(_ date: Date, timeZone: TimeZone) -> Bool {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let components = calendar.dateComponents([.month, .day], from: date)
    guard let month = components.month, let day = components.day else {
        return false
    }
    return (month == 12 && day >= 24) || (month == 1 && day <= 10)
}

/// The tab's animation that ends on the icon the tab shows: the holiday icons have their own (`TabChatsHoliday`).
public func tabBarAnimationName(_ name: String) -> String {
    return useSpecialTabBarIcons() ? name + "Holiday" : name
}
