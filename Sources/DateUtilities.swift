//
//  DateUtilities.swift
//  PostgresKit
//
//  Created by Hari Dass Khalsa on 12/27/26.
//

import Foundation


extension Date {
    /// Returns the age in full years from this date to today (or a specified reference date).
    func age(asOf referenceDate: Date = .now, calendar: Calendar = .current) -> Int {
        calendar.dateComponents([.year], from: self, to: referenceDate).year ?? 0
    }
}

func calcAge(asOf dob: Date, currentDate: Date = Date()) -> Int {
    let calendar = Calendar.current
    let ageComponents = calendar.dateComponents([.year], from: dob, to: currentDate)
    let age = ageComponents.year ?? 0
    return age
}
