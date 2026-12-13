//
//  Utilities.swift
//  PostgresKit
//
import Foundation
import SwiftUI
import CryptoKit

// MARK: - Lazy View
public struct LazyView<Content: View>: View {
    let build: () -> Content
    public init(_ build: @autoclosure @escaping () -> Content) {
        self.build = build
    }
    public var body: some View {
        build()
    }
}

// MARK: - Bool Helpers
public func strToBool(str: String) -> Bool {
    let validTrueValues: Set<String> = ["true", "yes", "1", "t"]
    guard !str.isEmpty else { return false }
    return validTrueValues.contains(str.lowercased())
}

public func boolToString(bool: Bool) -> String {
    return bool ? "true" : "false"
}

// MARK: - Time / String Helpers
public func getHMString(time: String) -> String {
    var theStr = String(time.prefix(5))
    if theStr.isEmpty { theStr = "00:00" }
    return theStr
}

public func doubleToTimeString(time: Double) -> String {
    let hours = Int(time)
    let minutes = Int((time.truncatingRemainder(dividingBy: 1)) * 60)
    return String(format: "%02d:%02d", hours, minutes)
}

public func timeStringToDouble(time: String) -> Double {
    let parts = time.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: true)
    let hoursPart   = parts.first.map(String.init) ?? "0"
    let minutesPart = parts.count > 1 ? String(parts[1]) : "0"
    let secondPart  = parts.count > 2 ? String(parts[2]) : "0"

    let hours   = Int(hoursPart)   ?? 0
    var minutes = Int(minutesPart) ?? 0
    let seconds = Int(secondPart)  ?? 0
    if seconds > 30 { minutes += 1 }
    if minutes < 0  { minutes = 0  }
    if minutes > 59 { minutes = 59 }

    return Double(hours) + Double(minutes) / 60.0
}

public func findTimeDifference(time1Str: String, time2Str: String) -> Double {
    let timeformatter = DateFormatter()
    timeformatter.dateFormat = time1Str.count == 5 ? "HH:mm" : "HH:mm:ss"

    guard let time1 = timeformatter.date(from: time1Str),
          let time2 = timeformatter.date(from: time2Str) else { return 0.0 }

    return time2.timeIntervalSince(time1) / 3600
}

public func getTimeString(from: String) -> String {
    if from.count == 5 { return from + ":00" }
    if from.isEmpty    { return "00:00:00"   }
    return from
}

public func formatTimeInterval(hours: Double) -> String {
    let sign = hours < 0 ? "-" : ""
    let totalSeconds = Int(abs(hours) * 3600)
    let h = totalSeconds / 3600
    let m = (totalSeconds % 3600) / 60
    let s = totalSeconds % 60
    return String(format: "%@%02d:%02d:%02d", sign, h, m, s)
}

public func formatInterval(val: String) -> String {
    let negative = val.contains("-")
    let parts = val.split(separator: ":")
    let h = abs(Int(parts.count > 0 ? String(parts[0]) : "0") ?? 0)
    let m = abs(Int(parts.count > 1 ? String(parts[1]) : "0") ?? 0)
    return String(format: "%@%02d:%02d", negative ? "-" : "", h, m)
}

// MARK: - Date Helpers
public func getCurrentDateString(forSave: Bool = false) -> String {
    let dateFormatter = DateFormatter()
    dateFormatter.dateFormat = forSave ? "yyyy-MM-dd" : "MM-dd-yyyy"
    return dateFormatter.string(from: Date())
}

public func getSQLDate(from date: Date) -> String {
    return getDateString(from: date, formatStr: "yyyy-MM-dd")
}

public func getDateString(from date: Date, formatStr: String = "MM-dd-yyyy") -> String {
    let dateFormatter = DateFormatter()
    dateFormatter.dateFormat = formatStr
    return dateFormatter.string(from: date)
}

public func getDateOptString(from date: Date?, formatStr: String = "MM-dd-yyyy") -> String {
    guard let date else { return "No Date Provided" }
    let dateFormatter = DateFormatter()
    dateFormatter.dateFormat = formatStr
    return dateFormatter.string(from: date)
}

public func getCurrentTimeString() -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm"
    return formatter.string(from: Date())
}

public func calculateAge(birthDate: Date) -> Int {
    let calendar = Calendar.current
    let ageComponents = calendar.dateComponents([.year], from: birthDate, to: Date())
    return ageComponents.year ?? 0
}


/*public func StringToDate(dateString: String) -> Date? {
    let dateFormatter = DateFormatter()
    dateFormatter.dateFormat = "MM-dd-yyyy"
    if let index = dateString.firstIndex(of: "-") {
        let position = dateString.distance(from: dateString.startIndex, to: index)
        if position == 4 { dateFormatter.dateFormat = "yyyy-MM-dd" }
    }
    return dateFormatter.date(from: dateString)
}*/ 

// MARK: - Postgres-Safe Date Parsing

/// All date/timestamp formats that Postgres may return
private let pgDateFormats = [
    "yyyy-MM-dd",
    "yyyy-MM-dd HH:mm:ss",
    "yyyy-MM-dd'T'HH:mm:ss",
    "yyyy-MM-dd HH:mm:ssZ",
    "yyyy-MM-dd'T'HH:mm:ssZ"
]

/// Parses a string from Postgres into a Date, trying all known Postgres formats.
/// Falls back to today's Date if the string is empty or unparseable.
public func pgStringToDate(_ str: String, default defaultDate: Date = Date()) -> Date {
    guard !str.isEmpty else { return defaultDate }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    return pgDateFormats.lazy
        .compactMap { fmt -> Date? in
            formatter.dateFormat = fmt
            return formatter.date(from: str)
        }
        .first ?? defaultDate
}

/// Parses a date string to an optional Date, returning nil if unparseable.
/// Handles both "MM-dd-yyyy" and "yyyy-MM-dd" app formats as well as Postgres formats.
public func StringToDate(dateString: String) -> Date? {
    guard !dateString.isEmpty else { return nil }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    let allFormats = ["MM-dd-yyyy"] + pgDateFormats
    return allFormats.lazy
        .compactMap { fmt -> Date? in
            formatter.dateFormat = fmt
            return formatter.date(from: dateString)
        }
        .first
}

public func currentYear() -> Int {
    return getYear(from: Date())
}

public func getYear(from date: Date) -> Int {
    return Calendar.current.component(.year, from: date)
}

public func getFirstOfYear(year: Int) -> Date {
    let dateComponents = DateComponents(year: year, month: 1, day: 1)
    return Calendar.current.date(from: dateComponents)!
}

// MARK: - Dictionary Helpers
public func dictDateStringToDate(key: String, dict: DictListType) -> Date? {
    let theDateStr = dict[key]?.strVal ?? ""
    guard !theDateStr.isEmpty else { return nil }
    return StringToDate(dateString: theDateStr)
}

public func dictKeyToStr(key: String,
                  dict: DictListType)->String
{
    return dict[key]?.strVal ?? ""
}

public func dictKeyToInt(key: String, dict: DictListType) -> Int {
    let dictValStr = dict[key]?.strVal ?? "0"
    return Int(dictValStr) ?? 0
}

public func dictKeyToDouble(key: String, dict: DictListType) -> Double {
    let dictValStr = dict[key]?.strVal ?? "0.00"
    return Double(dictValStr) ?? 0.00
}

public func dictKeyToBool(key: String, dict: DictListType) -> Bool {
    let dictValStr = dict[key]?.strVal ?? "false"
    return strToBool(str: dictValStr)
}

public func dataDictionaryIsEmpty(_ data: DictListType) -> Bool {
    for (_, value) in data {
        if !value.strVal.isEmpty { return false }
    }
    return true
}

// MARK: - Number Helpers
public func filterNumeric(_ text: inout String) {
    var hasDecimal = false
    text = String(text.filter { ch in
        if ch.isNumber { return true }
        if ch == "." && !hasDecimal { hasDecimal = true; return true }
        return false
    })
}

public func numberToWords(_ number: Double) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .spellOut
    let wholePart = Int(number)
    let decimalPart = number.truncatingRemainder(dividingBy: 1)
    let decimalInt = Int((decimalPart * 100).rounded())
    var decimalString = "\(decimalInt)/100"
    if decimalString.count == 5 { decimalString = "0" + decimalString }
    let wholeString = formatter.string(from: NSNumber(value: wholePart)) ?? "Not a valid number"
    return "\(wholeString) & \(decimalString)"
}

// MARK: - File Helpers
public func deleteFile(at url: URL) {
    do {
        try FileManager.default.removeItem(at: url)
    } catch {
        print("Error deleting file: \(error.localizedDescription)")
    }
}

// MARK: - Formatters
public let mmddyyyyFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "MM-dd-yyyy"
    return formatter
}()

public let twoDecimalFormatter: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    formatter.minimumFractionDigits = 2
    formatter.maximumFractionDigits = 2
    return formatter
}()

public let fourDecimalFormatter: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    formatter.minimumFractionDigits = 0
    formatter.maximumFractionDigits = 4
    return formatter
}()

public let integerFormatter: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    formatter.usesGroupingSeparator = false
    formatter.minimumFractionDigits = 0
    formatter.maximumFractionDigits = 0
    return formatter
}()

public let dateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateStyle = .short
    formatter.timeStyle = .none
    return formatter
}()

// MARK: - Extensions
public extension Double {
    func rounded(digits: Int) -> Double {
        let multiplier = pow(10.0, Double(digits))
        return (self * multiplier).rounded() / multiplier
    }
}

public extension NumberFormatter {
    static let spelled: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .spellOut
        return formatter
    }()
}

public extension Numeric {
    var spelledOut: String? { NumberFormatter.spelled.string(for: self) }
}

public extension String {
    func encrypt() -> String {
        let data = Data(self.utf8)
        let hash = SHA256.hash(data: data)
        return hash.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - SwiftUI Helpers
public struct CheckToggleStyle: ToggleStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            Label {
                configuration.label
            } icon: {
                Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(configuration.isOn ? Color.accentColor : .secondary)
                    .accessibility(label: Text(configuration.isOn ? "Checked" : "Unchecked"))
                    .imageScale(.large)
            }
        }
        .buttonStyle(.plain)
    }
}
