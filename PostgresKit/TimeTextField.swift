//
//  TimeTextField.swift
//  PostgresKit
//
import SwiftUI

public struct TimeTextField: View {
    public var label: String
    @Binding public var time: String

    public init(label: String, time: Binding<String>) {
        self.label = label
        self._time = time
    }

    public var body: some View {
        TextField(label, text: $time)
            .textContentType(.none)
            .onChange(of: time) { _, newValue in
                time = formatTimeInput(newValue)
            }
    }

    private func formatTimeInput(_ input: String) -> String {
        let numericString = input
            .components(separatedBy: CharacterSet(charactersIn: "0123456789").inverted)
            .joined()
        let limitedString = String(numericString.prefix(4))

        if limitedString.count > 2 {
            let index = limitedString.index(limitedString.startIndex, offsetBy: 2)
            return "\(limitedString[..<index]):\(limitedString[index...])"
        }
        return limitedString
    }
}
