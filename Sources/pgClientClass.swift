//
//  pgClientClass.swift
//  PostgresKit
//
@_exported import PostgresNIO
@_exported import Combine
import Foundation
import Logging
import NIOCore
import NIOPosix
import SwiftUI

// MARK: - Type Aliases
public typealias DictValue = (strVal: String, type: UInt32)
public typealias DictListType = [String: DictValue]
public typealias colTypes = UInt32

// MARK: - Database Error
public enum DatabaseError: Error, LocalizedError {
    case notConnected
    case columnMismatch(table: String)
    case saveFailed(table: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .notConnected: return "Not connected to database"
        case .columnMismatch(let table): return "Column count mismatch in \(table)"
        case .saveFailed(let table, let reason): return "Could not save \(table): \(reason)"
        }
    }
}

// MARK: - Error Diagnostics
/// How a failed query should be handled.
public enum DatabaseErrorKind {
    /// Connection dropped / pool closed. May succeed on retry.
    case connection
    /// Server rejected the data (bad value, unknown column, wrong type). May be fixable by re-normalizing the dictionary.
    case data
    /// Constraint violation (not null, unique, FK). Needs user action.
    case constraint
    /// Anything else.
    case other
}

/// Readable description of any error. PSQLError's own localizedDescription says almost nothing,
/// so this pulls the SQLSTATE, server message, detail, hint, column and constraint out of it.
public func describeDatabaseError(_ error: Error) -> String {
    if let pg = error as? PSQLError {
        var parts: [String] = []
        if let info = pg.serverInfo {
            if let msg = info[.message] { parts.append(msg) }
            if let detail = info[.detail] { parts.append("Detail: \(detail)") }
            if let hint = info[.hint] { parts.append("Hint: \(hint)") }
            if let col = info[.columnName] { parts.append("Column: \(col)") }
            if let con = info[.constraintName] { parts.append("Constraint: \(con)") }
            if let state = info[.sqlState] { parts.append("SQLSTATE \(state)") }
        } else {
            parts.append("\(pg.code)")
            if let underlying = pg.underlying { parts.append("\(underlying)") }
        }
        return parts.joined(separator: "\n")
    }
    if let dbErr = error as? DatabaseError { return dbErr.errorDescription ?? "\(dbErr)" }
    return String(reflecting: error)
}

/// Classifies an error so callers can decide whether a retry or repair makes sense.
public func classifyDatabaseError(_ error: Error) -> DatabaseErrorKind {
    if let dbErr = error as? DatabaseError, case .notConnected = dbErr { return .connection }
    guard let pg = error as? PSQLError else { return .other }
    switch pg.code {
    case .clientClosedConnection, .serverClosedConnection, .connectionError,
         .uncleanShutdown, .poolClosed:
        return .connection
    case .server:
        let state = pg.serverInfo?[.sqlState] ?? ""
        if state.hasPrefix("23") { return .constraint }
        // 22xxx data exception (22P02 invalid text representation, 22007 bad datetime, ...)
        // 42703 undefined column, 42804 datatype mismatch, 42601 syntax error
        if state.hasPrefix("22") || state == "42703" || state == "42804" || state == "42601" {
            return .data
        }
        return .other
    default:
        return .other
    }
}

// MARK: - Login Record
public struct logInRec {
    public var host: String
    public var username: String
    public var password: String
    public var database: String
    
    /* public init(host: String, username: String, password: String, database: String) {
     self.host = host
     self.username = username
     self.password = password
     self.database = database
     }*/
    
    public init(host: String = "localhost",
                username: String = "",
                password: String = "",
                database: String = "payroll_kprc") {
        
        self.host = host
        self.username = username
        self.password = password
        self.database = database
        
        
    }
}

// MARK: - Alert Manager
public class AlertManager: ObservableObject {
    @Published public var isAlertPresented: Bool = false
    @Published public var alertTitle: String = ""
    @Published public var alertMessage: String = ""

    public init() {}

    public func showCustomAlert(title: String, message: String) {
        alertTitle = title
        alertMessage = message
        isAlertPresented = true
    }
}

// MARK: - Database Manager (Singleton)
public class DatabaseManager: @unchecked Sendable {
    public static let shared = DatabaseManager()

    private var client: PostgresClient?
    private var runTask: Task<Void, Never>?
    private let logger = Logger(label: "pgClient")

    public var isConnected: Bool { client != nil }

    /// Last successful login, kept so a dropped connection can be re-established.
    private var lastLogIn: logInRec?

    private init() {}

    /// Re-opens the connection using the last login. Returns false if there is no stored login or it fails.
    public func reconnect() async -> Bool {
        guard let login = lastLogIn else { return false }
        do {
            try await connect(logInRec: login)
            return true
        } catch {
            logger.error("Reconnect failed: \(describeDatabaseError(error))")
            return false
        }
    }

    public func connect(logInRec: logInRec) async throws {
        disconnect()
        lastLogIn = logInRec

        let config = PostgresClient.Configuration(
            host: logInRec.host,
            port: 5432,
            username: logInRec.username,
            password: logInRec.password,
            database: logInRec.database,
            tls: .disable
        )
        let newClient = PostgresClient(configuration: config)
        self.client = newClient

        runTask = Task {
            await newClient.run()
        }

        let testQuery = PostgresQuery(unsafeSQL: "SELECT 1")
        _ = try await newClient.query(testQuery, logger: logger)
    }

    public func disconnect() {
        runTask?.cancel()
        runTask = nil
        client = nil
    }

    public func query(_ sql: String) async throws -> PostgresRowSequence {
        guard let client = client else {
            throw DatabaseError.notConnected
        }
        let pgQuery = PostgresQuery(unsafeSQL: sql)
        return try await client.query(pgQuery, logger: logger)
    }
}

// MARK: - Column Metadata Cache
public class ColumnMetadataCache {
    public static let shared = ColumnMetadataCache()

    public struct TableInfo {
        public var colNames: [String]
        public var colTypes: [UInt32]

        public init(colNames: [String], colTypes: [UInt32]) {
            self.colNames = colNames
            self.colTypes = colTypes
        }
    }

    private var cache: [String: TableInfo] = [:]

    private init() {}

    public func loadAll(tables: [String]) async {
        for table in tables {
            await loadTable(name: table)
        }
    }

    public func loadTable(name: String) async {
        let sql = """
            SELECT a.attname, a.atttypid::integer
            FROM pg_attribute a
            JOIN pg_class c ON a.attrelid = c.oid
            JOIN pg_namespace n ON c.relnamespace = n.oid
            WHERE c.relname = '\(name)' AND n.nspname = 'public' AND a.attnum > 0 AND NOT a.attisdropped
            ORDER BY a.attnum
            """
        do {
            let rows = try await DatabaseManager.shared.query(sql)
            var names: [String] = []
            var types: [UInt32] = []
            for try await (colName, typeOid) in rows.decode((String, Int).self) {
                names.append(colName)
                types.append(UInt32(typeOid))
            }
            cache[name] = TableInfo(colNames: names, colTypes: types)
        } catch {
            print("Error loading metadata for \(name): \(error)")
        }
    }

    public func getInfo(for table: String) -> TableInfo? {
        return cache[table]
    }
}

// MARK: - PostgresCell String Conversion Helper
public func cellToString(_ cell: PostgresCell) -> String {
    guard cell.bytes != nil else { return "" }

    let dt = cell.dataType

    if dt == .text || dt == .varchar || dt == .name || dt == .bpchar {
        return (try? cell.decode(String.self)) ?? ""
    }
    if dt == .bool {
        return (try? cell.decode(Bool.self)) == true ? "t" : "f"
    }
    if dt == .int2 {
        return (try? cell.decode(Int16.self)).map(String.init) ?? "0"
    }
    if dt == .int4 {
        return (try? cell.decode(Int32.self)).map(String.init) ?? "0"
    }
    if dt == .int8 {
        return (try? cell.decode(Int64.self)).map(String.init) ?? "0"
    }
    if dt == .float4 {
        return (try? cell.decode(Float.self)).map { String($0) } ?? "0"
    }
    if dt == .float8 {
        return (try? cell.decode(Double.self)).map { String($0) } ?? "0"
    }

    if dt == .numeric {
        var buf = cell.bytes!
        guard let ndigits = buf.readInteger(as: Int16.self),
              let weight  = buf.readInteger(as: Int16.self),
              let sign    = buf.readInteger(as: Int16.self),
              let dscale  = buf.readInteger(as: Int16.self) else { return "0" }

        if sign == -16384 { return "NaN" }

        var digits: [Int16] = []
        for _ in 0..<ndigits {
            if let d = buf.readInteger(as: Int16.self) { digits.append(d) }
        }
        if ndigits == 0 { return "0" }

        var result = ""
        if sign == 0x4000 { result = "-" }

        let intGroupCount = Int(weight) + 1
        for i in 0..<intGroupCount {
            let d = i < digits.count ? Int(digits[i]) : 0
            result += i == 0 ? "\(d)" : String(format: "%04d", d)
        }
        if intGroupCount <= 0 { result += "0" }

        if dscale > 0 {
            result += "."
            var fracStr = ""
            if intGroupCount < digits.count {
                for i in intGroupCount..<digits.count {
                    let d = i < digits.count ? Int(digits[i]) : 0
                    fracStr += String(format: "%04d", d)
                }
            }
            while fracStr.count < Int(dscale) { fracStr += "0" }
            result += String(fracStr.prefix(Int(dscale)))
        }
        return result
    }

    if dt == .date {
        var buf = cell.bytes!
        if let days = buf.readInteger(as: Int32.self) {
            let refDate = Calendar.current.date(from: DateComponents(year: 2000, month: 1, day: 1))!
            let date = Calendar.current.date(byAdding: .day, value: Int(days), to: refDate)!
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            return formatter.string(from: date)
        }
        return ""
    }

    if dt == .time || dt == .interval {
        var buf = cell.bytes!
        if let us = buf.readInteger(as: Int64.self) {
            let totalSec = Int(us / 1_000_000)
            let h = totalSec / 3600
            let m = (totalSec % 3600) / 60
            let s = totalSec % 60
            return String(format: "%02d:%02d:%02d", h, m, s)
        }
        return ""
    }

    if dt == .timestamp || dt == .timestamptz {
        var buf = cell.bytes!
        if let us = buf.readInteger(as: Int64.self) {
            let refDate = Calendar.current.date(from: DateComponents(year: 2000, month: 1, day: 1))!
            let date = refDate.addingTimeInterval(Double(us) / 1_000_000.0)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            return formatter.string(from: date)
        }
        return ""
    }

    if dt == .uuid {
        return (try? cell.decode(UUID.self))?.uuidString ?? ""
    }

    if let val = try? cell.decode(String.self) { return val }
    var buf = cell.bytes!
    return buf.readString(length: buf.readableBytes) ?? ""
}

// MARK: - pgClientClass
open class pgClientClass: ObservableObject {
    public var tableName: String = ""
    public var primaryKey: String = ""
    public var colNames: [String] = []
    public var colTypes: [UInt32] = []
    public var globalAlert: AlertManager?
    public var alertSent: Bool = false
    /// Reason the last `saveDictionary` failed, or nil if it succeeded.
    public var lastError: String?
    /// Set when the last save only worked after an automatic repair/retry.
    public var lastRecoveryNote: String?
    /// When true, an INSERT that hits a duplicate-key error on a unique constraint (other than the
    /// primary key) updates the existing row instead of failing. Off by default; enable per table
    /// (e.g. the Time table, unique on emp_id + time_date) where re-saving the same record is expected.
    public var updateOnDuplicate: Bool = false
    public var dataDict: DictListType = [:]
    @Published public var dictList: [[String: DictValue]] = []

    @MainActor
    public init(doAlert: AlertManager? = nil,
                tName: String = "",
                pkField: String = "") {
        tableName = tName
        primaryKey = pkField
        globalAlert = doAlert

        if !tName.isEmpty, let info = ColumnMetadataCache.shared.getInfo(for: tName) {
            colNames = info.colNames
            colTypes = info.colTypes
        }
    }

    public func loadColumnInfo() async {
        guard colNames.isEmpty, !tableName.isEmpty else { return }
        await ColumnMetadataCache.shared.loadTable(name: tableName)
        if let info = ColumnMetadataCache.shared.getInfo(for: tableName) {
            colNames = info.colNames
            colTypes = info.colTypes
        }
    }

    public func getColumnInfo() async {
        await loadColumnInfo()
    }

    public func initDictionary() {
        var row: [String: DictValue] = [:]
        for (key, itemType) in zip(colNames, colTypes) {
            row[key] = (strVal: "", type: itemType)
        }
        if !row.isEmpty {
            dictList.append(row)
        }
    }

    public func buildDictionary(row: PostgresRandomAccessRow) -> [String: DictValue] {
        var result: [String: DictValue] = [:]
        let numCols = row.count
        let hdrCols = colNames.count
        if numCols == hdrCols {
            for idx in 0..<numCols {
                let name = colNames[idx]
                let cell = row[idx]
                let str = cellToString(cell)
                result[name] = (strVal: str, type: colTypes[idx])
            }
        } else {
            if !alertSent {
                globalAlert?.showCustomAlert(
                    title: "Incorrect Column Count",
                    message: "The number of columns in \(tableName) from the database does not match the number of headers."
                )
            }
        }
        return result
    }

    public func checkTypes(dict: inout DictListType) {
        let val = dict[primaryKey]!.type
        if val == 0 {
            for idx in 0..<colNames.count {
                let colName = colNames[idx]
                dict[colName]!.type = colTypes[idx]
            }
        }
    }

    open func executeQuery(text: String) async {
        do {
            if colNames.isEmpty { await loadColumnInfo() }
            let rows = try await DatabaseManager.shared.query(text)
            dictList.removeAll()
            for try await row in rows {
                let randomAccess = row.makeRandomAccess()
                let dict = buildDictionary(row: randomAccess)
                if !dict.isEmpty {
                    dictList.append(dict)
                }
            }
        } catch {
            print("Error in executeQuery: \(String(reflecting: error))")
            await MainActor.run {
                globalAlert?.showCustomAlert(
                    title: "Database Error",
                    message: "Could not load records.\n\(error.localizedDescription)"
                )
            }
        }
    }

    open func executeQueryND(text: String) async {
        do {
            let rows = try await DatabaseManager.shared.query(text)
            for try await _ in rows { }
        } catch {
            let reason = describeDatabaseError(error)
            print("Error in executeQueryND: \(reason)")
            lastError = reason
            await MainActor.run {
                globalAlert?.showCustomAlert(
                    title: "Save Failed",
                    message: "The record could not be saved.\n\(reason)"
                )
            }
        }
    }

    public func getResults(qry: String) async -> [String] {
        var resultStr: [String] = []
        do {
            let rows = try await DatabaseManager.shared.query(qry)
            for try await row in rows {
                let randomAccess = row.makeRandomAccess()
                if randomAccess.count > 0 {
                    let resStr = cellToString(randomAccess[0])
                    if !resStr.isEmpty { resultStr.append(resStr) }
                }
            }
        } catch {
            print("Error in getResults: \(error)")
        }
        return resultStr
    }

    public func getResult(qry: String) async -> String {
        var resultStr = ""
        do {
            let rows = try await DatabaseManager.shared.query(qry)
            for try await row in rows {
                let randomAccess = row.makeRandomAccess()
                if randomAccess.count > 0 {
                    resultStr = cellToString(randomAccess[0])
                }
            }
        } catch {
            print("Error in getResult: \(error)")
        }
        return resultStr
    }

    /// Saves a record and returns its primary key, or 0 if the save failed.
    /// On failure the reason is stored in `lastError`, printed, and shown through `globalAlert` (if set).
    /// If the save only succeeded after an automatic repair, `lastRecoveryNote` says what was done.
    /// Use `saveDictionaryThrowing` if you want the error itself.
    open func saveDictionary(dict: DictListType) async -> Int {
        lastError = nil
        lastRecoveryNote = nil
        do {
            return try await saveDictionaryThrowing(dict: dict)
        } catch {
            let reason = describeDatabaseError(error)
            lastError = reason
            print("Error in saveDictionary (\(tableName)): \(reason)")
            print(String(reflecting: error))
            let alert = globalAlert
            await MainActor.run {
                alert?.showCustomAlert(
                    title: "Save Failed",
                    message: "The record in \(tableName) could not be saved.\n\(reason)"
                )
            }
            return 0
        }
    }

    /// Throwing version of `saveDictionary` with automatic recovery:
    /// - Connection errors: reconnects and retries. An INSERT is only retried if nothing could have
    ///   reached the server, so a record is never added twice.
    /// - Data errors (bad value, unknown column, wrong type): re-reads the table's column metadata,
    ///   re-types the dictionary against it, drops keys that are not columns, and retries once.
    public func saveDictionaryThrowing(dict: DictListType) async throws -> Int {
        let isNew = (Int(dict[primaryKey]?.strVal ?? "0") ?? 0) == 0
        do {
            return try await performSave(dict: dict)
        } catch {
            switch classifyDatabaseError(error) {
            case .connection:
                var neverSent = false
                if let dbErr = error as? DatabaseError, case .notConnected = dbErr { neverSent = true }
                if isNew && !neverSent {
                    // The INSERT may have committed before the connection dropped; retrying could duplicate it.
                    _ = await DatabaseManager.shared.reconnect()
                    throw DatabaseError.saveFailed(
                        table: tableName,
                        reason: "The connection was lost while adding the record. The connection has been re-opened, but check whether the record was added before saving again.\n\(describeDatabaseError(error))")
                }
                guard await DatabaseManager.shared.reconnect() else { throw error }
                lastRecoveryNote = "Reconnected to the database and retried the save."
                return try await performSave(dict: dict)

            case .data:
                let repaired = await repairDictionary(dict)
                guard dictionaryDiffers(repaired, dict) else { throw error }
                let id = try await performSave(dict: repaired)
                lastRecoveryNote = "Save failed (\(describeDatabaseError(error))) but succeeded after re-typing the record from the table's column definitions."
                print("saveDictionary recovered (\(tableName)): \(lastRecoveryNote ?? "")")
                return id

            case .constraint:
                // Duplicate key on an INSERT: if this table opts in, update the row that already exists.
                if isNew, updateOnDuplicate,
                   let pg = error as? PSQLError, pg.serverInfo?[.sqlState] == "23505",
                   let constraint = pg.serverInfo?[.constraintName],
                   let existingId = await findExistingRecordId(dict: dict, constraint: constraint) {
                    var updateDict = dict
                    updateDict[primaryKey] = (strVal: String(existingId), type: dict[primaryKey]?.type ?? 0)
                    let id = try await performSave(dict: updateDict)
                    lastRecoveryNote = "A record already existed for this key (\(constraint)), so it was updated instead of added."
                    print("saveDictionary updated existing record (\(tableName) \(primaryKey)=\(id)) after duplicate on \(constraint)")
                    return id
                }
                throw error

            case .other:
                throw error
            }
        }
    }

    /// Builds and runs the INSERT/UPDATE. Throws on any failure, including an INSERT that returns no id
    /// or an UPDATE that matches no row (both used to look like success or return 0 silently).
    private func performSave(dict: DictListType) async throws -> Int {
        let pk_Value: Int = Int(dict[primaryKey]?.strVal ?? "0") ?? 0
        var text: String = ""

        if pk_Value == 0 {
            text = saveNewRec(dict: dict)
        } else {
            text = updateRec(dict: dict)
            text += " WHERE \(primaryKey) = \(pk_Value) RETURNING \(primaryKey) "
        }

        let rows = try await DatabaseManager.shared.query(text)
        var result: Int = 0
        for try await row in rows {
            let randomAccess = row.makeRandomAccess()
            if randomAccess.count > 0, let idValue = try? randomAccess[0].decode(Int.self) {
                result = idValue
            }
        }
        if result == 0 {
            throw DatabaseError.saveFailed(
                table: tableName,
                reason: pk_Value == 0
                    ? "The database did not return an id for the new record."
                    : "No record with \(primaryKey) = \(pk_Value) exists to update.")
        }
        return result
    }

    /// Re-reads the table's column metadata and rebuilds the dictionary against it:
    /// types come from the database, and keys that are not columns are dropped.
    public func repairDictionary(_ dict: DictListType) async -> DictListType {
        guard !tableName.isEmpty else { return dict }
        await ColumnMetadataCache.shared.loadTable(name: tableName)
        guard let info = ColumnMetadataCache.shared.getInfo(for: tableName), !info.colNames.isEmpty else { return dict }
        colNames = info.colNames
        colTypes = info.colTypes

        var lookup: [String: UInt32] = [:]
        for (name, type) in zip(info.colNames, info.colTypes) { lookup[name.lowercased()] = type }

        var repaired: DictListType = [:]
        for (key, value) in dict {
            guard let type = lookup[key.lowercased()] else {
                print("repairDictionary (\(tableName)): dropping '\(key)', not a column")
                continue
            }
            repaired[key] = (strVal: value.strVal, type: type)
        }
        return repaired
    }

    /// Finds the primary key of the row that caused a unique-constraint violation.
    /// Reads the constraint's columns from the index behind it, then selects the row whose values
    /// match the dictionary. Returns nil (so the original error is reported) if the constraint
    /// includes the primary key itself, uses an expression, or the dictionary lacks a column value.
    private func findExistingRecordId(dict: DictListType, constraint: String) async -> Int? {
        let safeName = constraint.replacingOccurrences(of: "'", with: "''")
        let safeTable = tableName.replacingOccurrences(of: "'", with: "''")
        let colSQL = """
            SELECT a.attname FROM pg_class i
            JOIN pg_index x ON x.indexrelid = i.oid
            JOIN pg_attribute a ON a.attrelid = x.indrelid AND a.attnum = ANY(x.indkey)
            WHERE i.relname = '\(safeName)' AND x.indrelid = '\(safeTable)'::regclass
            """
        let columns = await getResults(qry: colSQL)
        guard !columns.isEmpty, !columns.contains(primaryKey) else { return nil }

        var conditions: [String] = []
        for col in columns {
            guard let entry = dict[col] else { return nil }
            let type: pgTypes = pgTypes(rawValue: entry.type) ?? .void
            conditions.append("\(col) = \(formatFieldByType(val: entry.strVal, type: type))")
        }
        let idSQL = "SELECT \(primaryKey) FROM \(tableName) WHERE \(conditions.joined(separator: " AND ")) LIMIT 1"
        return Int(await getResult(qry: idSQL))
    }

    private func dictionaryDiffers(_ a: DictListType, _ b: DictListType) -> Bool {
        if Set(a.keys) != Set(b.keys) { return true }
        for (key, value) in a where b[key]?.type != value.type { return true }
        return false
    }

    open func saveNewRec(dict: DictListType) -> String {
        // Build column and value lists with join so a primary key at any position in the
        // (randomly ordered) dictionary can never leave a stray comma.
        var columns: [String] = []
        var values: [String] = []
        for key in dict.keys.sorted() where key != primaryKey && !key.isEmpty {
            guard let entry = dict[key] else { continue }
            let type: pgTypes = pgTypes(rawValue: entry.type) ?? .void
            columns.append(key)
            values.append(formatFieldByType(val: entry.strVal, type: type))
        }
        return "INSERT INTO \(tableName) (\(columns.joined(separator: ","))) VALUES (\(values.joined(separator: ","))) RETURNING \(primaryKey) "
    }

    open func updateRec(dict: DictListType) -> String {
        var assignments: [String] = []
        for key in dict.keys.sorted() where key != primaryKey && !key.isEmpty {
            guard let entry = dict[key] else { continue }
            let type: pgTypes = pgTypes(rawValue: entry.type) ?? .void
            assignments.append("\(key) = \(formatFieldByType(val: entry.strVal, type: type))")
        }
        return "UPDATE \(tableName) SET \(assignments.joined(separator: ", ")) "
    }

    public func deleteRec(dict: DictListType) async {
        let sqlQry = "DELETE FROM \(tableName) WHERE \(primaryKey) = \(dict[primaryKey]!.strVal)"
        _ = await self.executeQuery(text: sqlQry)
    }

    public func dictIsEmpty() -> Bool {
        for item in self.dataDict {
            if item.value.strVal.count > 0 { return false }
        }
        return true
    }

    open func formatFieldByType(val: String, type: pgTypes) -> String {
        switch type.saveType {
        case "bool":
            return val.isEmpty ? "'false'" : "'\(val.replacingOccurrences(of: "'", with: "''"))'"
        case "text":
            // Double any single quotes so names like O'Brien don't break the statement
            return "'\(val.replacingOccurrences(of: "'", with: "''"))'"
        case "num":
            return val.isEmpty ? "0" : "\(val)"
        case "time":
            var temp = val
            if temp.isEmpty { temp = "00:00:00" }
            if temp.count == 5 { temp = temp + ":00" }
            return "'\(temp)'"
        case "interval":
            let negative = val.contains("-")
            let parts = val.split(separator: ":")
            let h = abs(Int(parts.count > 0 ? String(parts[0]) : "0") ?? 0)
            let m = abs(Int(parts.count > 1 ? String(parts[1]) : "0") ?? 0)
            let s = parts.count > 2 ? String(parts[2]) : "00"
            let formatted = String(format: "%@%02d:%02d:%@", negative ? "-" : "", h, m, s)
            return "'\(formatted)'"
        case "date":
            var td = val
            switch td.count {
            case 0:
                td = getCurrentDateString(forSave: true)
            default:
                let theDate: Date = StringToDate(dateString: td) ?? Date()
                td = getDateString(from: theDate, formatStr: "yyyy-MM-dd")
            }
            return "'\(td)'"
        default:
            return val.isEmpty ? "0" : "\(val)"
        }
    }

    public func getDictList() -> [[String: DictValue]] {
        return dictList
    }

    public func doClose() {
        // No-op: DatabaseManager handles connection lifecycle
    }
}

// MARK: - Rate Helper
public func getRate(key: String) async -> Double {
    var result: Double = 0.00
    let qry = "SELECT itemname, itemrate from rate where itemname = '\(key)'"
    do {
        let rows = try await DatabaseManager.shared.query(qry)
        for try await row in rows {
            let randomAccess = row.makeRandomAccess()
            if randomAccess.count >= 2 {
                let rateStr = cellToString(randomAccess[1])
                result = (Double(rateStr) ?? 0.00).rounded(digits: (rateStr.count - 2))
            }
        }
    } catch {
        print("Error in getRate: \(error)")
    }
    return result
}

// MARK: - pgTypes
public enum pgTypes: UInt32 {
    case bool = 16
    case bytea
    case char
    case name
    case int8
    case int2
    case int2vector = 22
    case int4 = 23
    case text = 25
    case oid
    case float4 = 700
    case float8 = 701
    case bpchar = 1042
    case varchar = 1043
    case date = 1082
    case time = 1083
    case timestamp = 1114
    case interval = 1186
    case numeric = 1700
    case cstring = 2275
    case any = 2276
    case anyarray = 2277
    case void = 2278
    case uuid = 2950

    public var swiftType: Any.Type {
        switch self {
        case .bool: return Bool.self
        case .bytea: return Data.self
        case .char: return String.self
        case .name: return String.self
        case .int8: return Int64.self
        case .int2: return Int16.self
        case .int2vector: return [Int16].self
        case .int4: return Int32.self
        case .text: return String.self
        case .float4: return Float.self
        case .bpchar: return String.self
        case .varchar: return String.self
        case .date: return Date.self
        case .time: return Date.self
        case .timestamp: return Date.self
        case .interval: return Date.self
        case .numeric: return Double.self
        case .cstring: return String.self
        case .any: return String.self
        case .anyarray: return [String].self
        case .oid: return Int32.self
        case .void: return Void.self
        case .uuid: return UUID.self
        case .float8: return Double.self
        }
    }

    public var saveType: String {
        switch self {
        case .bool: return "bool"
        case .bytea: return "bytea"
        case .char: return "text"
        case .name: return "name"
        case .int8: return "num"
        case .int2: return "num"
        case .int2vector: return "int2vector"
        case .int4: return "num"
        case .text: return "text"
        case .float4: return "num"
        case .float8: return "num"
        case .bpchar: return "text"
        case .varchar: return "text"
        case .date: return "date"
        case .time: return "time"
        case .timestamp: return "timestamp"
        case .interval: return "interval"
        case .oid: return "num"
        case .numeric: return "num"
        case .cstring: return "text"
        case .uuid: return "num"
        case .any: return "any"
        case .anyarray: return "anyarray"
        case .void: return "void"
        }
    }
}
