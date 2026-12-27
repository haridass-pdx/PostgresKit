//
//  DateTextField.swift
//  PostgresKit
//
import SwiftUI

public struct DateTextField: View {
    @Binding public var eventDate: Date

    public init(eventDate: Binding<Date>) {
        self._eventDate = eventDate
    }

    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .none
        return formatter
    }()

    public var body: some View {
        TextField("Enter date (MM/dd/yyyy)", value: $eventDate, formatter: dateFormatter)
            .textFieldStyle(.roundedBorder)
            .padding()
    }
}
