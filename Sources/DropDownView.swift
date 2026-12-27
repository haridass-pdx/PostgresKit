//
//  DropDownView.swift
//  PostgresKit
//
import SwiftUI

public struct DropdownView: View {
    public var label: String
    public var options: [String]
    @Binding public var selectedOption: String

    public init(label: String, options: [String], selectedOption: Binding<String>) {
        self.label = label
        self.options = options
        self._selectedOption = selectedOption
    }

    public var body: some View {
        Picker(label, selection: $selectedOption) {
            ForEach(options, id: \.self) { option in
                Text(option)
            }
        }
        .pickerStyle(.menu)
    }
}
