import Foundation
import SwiftUI
import Combine

enum ModbusFunction: UInt8, CaseIterable, Identifiable, Codable {
    case readCoils = 1
    case readDiscreteInputs = 2
    case readHoldingRegisters = 3
    case readInputRegisters = 4
    
    var id: UInt8 { self.rawValue }
    
    var description: String {
        switch self {
        case .readCoils: return "01 线圈状态 (0x)"
        case .readDiscreteInputs: return "02 离散输入状态 (1x)"
        case .readHoldingRegisters: return "03 保持寄存器 (4x)"
        case .readInputRegisters: return "04 输入寄存器 (3x)"
        }
    }

    var plcAreaPrefix: Int {
        switch self {
        case .readCoils:
            return 0
        case .readDiscreteInputs:
            return 10000
        case .readInputRegisters:
            return 30000
        case .readHoldingRegisters:
            return 40000
        }
    }

    var shortAreaLabel: String {
        switch self {
        case .readCoils:
            return "0x"
        case .readDiscreteInputs:
            return "1x"
        case .readInputRegisters:
            return "3x"
        case .readHoldingRegisters:
            return "4x"
        }
    }
}

enum ModbusDisplayFormat: String, CaseIterable, Identifiable, Codable {
    case signed = "Signed"
    case unsigned = "Unsigned"
    case hex = "Hex"
    case binary = "Binary"
    case int32 = "32-bit Signed"
    case uint32 = "32-bit Unsigned"
    case int64 = "64-bit Signed"
    case uint64 = "64-bit Unsigned"
    case float32BE = "32-bit Float (BE)"
    case float32LE = "32-bit Float (LE)"
    case double64BE = "64-bit Double (BE)"
    case double64LE = "64-bit Double (LE)"
    
    var id: String { self.rawValue }

    var displayName: String {
        switch self {
        case .signed: return "有符号"
        case .unsigned: return "无符号"
        case .hex: return "十六进制"
        case .binary: return "二进制"
        case .int32: return "32 位有符号"
        case .uint32: return "32 位无符号"
        case .int64: return "64 位有符号"
        case .uint64: return "64 位无符号"
        case .float32BE: return "32 位浮点 (大端)"
        case .float32LE: return "32 位浮点 (小端)"
        case .double64BE: return "64 位双精度 (大端)"
        case .double64LE: return "64 位双精度 (小端)"
        }
    }
}

enum ModbusAddressBase: String, CaseIterable, Identifiable, Codable {
    case protocolBase0 = "Protocol Addresses (Base 0)"
    case plcBase1 = "PLC Addresses (Base 1)"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .protocolBase0:
            return "协议地址 (从 0 开始)"
        case .plcBase1:
            return "PLC 地址 (从 1 开始)"
        }
    }

    func displayAddress(for rawAddress: UInt16) -> UInt16 {
        switch self {
        case .protocolBase0:
            return rawAddress
        case .plcBase1:
            return rawAddress + 1
        }
    }
}

struct ModbusRegister: Identifiable {
    let id = UUID()
    let address: UInt16
    var value: UInt16
    var name: String = ""
    
    func formattedValue(format: ModbusDisplayFormat, allRegisters: [ModbusRegister]) -> String {
        switch format {
        case .signed:
            return "\(Int16(bitPattern: value))"
        case .unsigned:
            return "\(value)"
        case .hex:
            return String(format: "0x%04X", value)
        case .binary:
            return String(value, radix: 2).padLeft(toLength: 16, withPad: "0")
        case .float32BE, .float32LE:
            // 查找下一个寄存器组成 32 位
            guard let index = allRegisters.firstIndex(where: { $0.address == self.address }),
                  index + 1 < allRegisters.count else {
                return "\(value) (数据不完整)"
            }
            let nextValue = allRegisters[index + 1].value
            let u32: UInt32
            if format == .float32BE {
                u32 = (UInt32(value) << 16) | UInt32(nextValue)
            } else {
                u32 = (UInt32(nextValue) << 16) | UInt32(value)
            }
            return String(format: "%.4f", Float(bitPattern: u32))
        case .int32, .uint32, .int64, .uint64, .double64BE, .double64LE:
            return "\(value)"
        }
    }
}

struct ModbusRegisterSnapshot: Codable {
    var address: UInt16
    var value: UInt16
    var name: String
}

struct ModbusSlaveSnapshot: Codable {
    var slaveID: UInt8
    var function: ModbusFunction
    var startAddress: UInt16
    var quantity: Int
    var displayFormat: ModbusDisplayFormat
    var addressBase: ModbusAddressBase
    var columnCount: Int
    var columnWidths: ModbusColumnWidthsSnapshot?
    var registers: [ModbusRegisterSnapshot]
}

struct SerialConfigSnapshot: Codable {
    var portName: String
    var baudRate: Int
    var dataBits: Int
    var stopBits: Int
    var parity: String
}

struct ModbusProjectSnapshot: Codable {
    var version: Int = 1
    var connectionMode: String
    var tcpPort: Int
    var serialConfig: SerialConfigSnapshot
    var selectedSlaveIndex: Int?
    var slaves: [ModbusSlaveSnapshot]
}

struct ModbusColumnWidthsSnapshot: Codable {
    var address: Double
    var name: Double
    var value: Double
}

enum GridCellColumn: Equatable {
    case address
    case name
    case value
}

struct GridCellSelection: Equatable {
    let index: Int
    let column: GridCellColumn
}

enum GridNavigationDirection {
    case up
    case down
    case forward
    case backward
}

extension String {
    func padLeft(toLength: Int, withPad pad: String) -> String {
        let paddingCount = toLength - self.count
        guard paddingCount > 0 else { return self }
        return String(repeating: pad, count: paddingCount) + self
    }
}

class ModbusSlaveModel: ObservableObject, Identifiable {
    let id = UUID()
    @Published var slaveID: UInt8 = 1
    @Published var function: ModbusFunction = .readHoldingRegisters
    @Published var registers: [ModbusRegister] = []
    @Published var isConnected: Bool = false
    @Published var startAddress: UInt16 = 0
    @Published var quantity: Int = 10
    @Published var displayFormat: ModbusDisplayFormat = .unsigned
    @Published var addressBase: ModbusAddressBase = .protocolBase0
    @Published var columnCount: Int = 2
    @Published var addressColumnWidth: CGFloat = 96
    @Published var nameColumnWidth: CGFloat = 150
    @Published var valueColumnWidth: CGFloat = 140
    @Published var selectedCell: GridCellSelection?

    static let minAddressColumnWidth: CGFloat = 72
    static let minNameColumnWidth: CGFloat = 96
    static let minValueColumnWidth: CGFloat = 96
    static let columnResizeHandleWidth: CGFloat = 10
    static let columnHorizontalPadding: CGFloat = 8
    
    init(slaveID: UInt8 = 1, function: ModbusFunction = .readHoldingRegisters, quantity: Int = 10) {
        self.slaveID = slaveID
        self.function = function
        self.quantity = quantity
        updateRegisters()
    }
    
    func updateRegisters() {
        let oldRegistersByAddress = Dictionary(uniqueKeysWithValues: registers.map { ($0.address, $0) })
        self.registers = (0..<quantity).map { i in
            let address = startAddress + UInt16(i)
            if let existing = oldRegistersByAddress[address] {
                return existing
            }
            return ModbusRegister(address: address, value: 0)
        }
    }

    var windowTitle: String {
        "Mbslave\(slaveID)"
    }

    var selectedRegisterIndex: Int? {
        selectedCell?.index
    }

    var registerCountSummary: String {
        "\(registers.count) 点"
    }

    var functionSummary: String {
        function.description
    }

    func visibleAddress(for index: Int) -> UInt16 {
        addressBase.displayAddress(for: registers[index].address)
    }

    func visibleAddressLabel(for index: Int) -> String {
        guard registers.indices.contains(index) else { return "" }

        switch addressBase {
        case .protocolBase0:
            return String(format: "%05d", visibleAddress(for: index))
        case .plcBase1:
            let plcAddress = function.plcAreaPrefix + Int(visibleAddress(for: index))
            return String(format: "%05d", plcAddress)
        }
    }

    func columnHeaderTitle(for index: Int) -> String {
        guard registers.indices.contains(index) else { return "" }

        switch addressBase {
        case .protocolBase0:
            return String(format: "%05d", visibleAddress(for: index))
        case .plcBase1:
            return "\(function.shortAreaLabel) \(visibleAddressLabel(for: index))"
        }
    }

    var addressColumnTitle: String {
        switch addressBase {
        case .protocolBase0:
            return "地址"
        case .plcBase1:
            return "\(function.shortAreaLabel) 地址"
        }
    }

    var addressingSummary: String {
        switch addressBase {
        case .protocolBase0:
            return "\(function.shortAreaLabel) 协议偏移地址"
        case .plcBase1:
            return "\(function.shortAreaLabel) PLC 地址"
        }
    }

    var blockWidth: CGFloat {
        addressColumnWidth
        + nameColumnWidth
        + valueColumnWidth
        + (Self.columnResizeHandleWidth * 3)
        + (Self.columnHorizontalPadding * 2)
    }

    var displayWordSpan: Int {
        switch displayFormat {
        case .signed, .unsigned, .hex, .binary:
            return 1
        case .int32, .uint32, .float32BE, .float32LE:
            return 2
        case .int64, .uint64, .double64BE, .double64LE:
            return 4
        }
    }

    func groupedRegisterIndices() -> [[Int]] {
        let groupCount = max(1, min(columnCount, 4))
        let rowsPerGroup = Int(ceil(Double(registers.count) / Double(groupCount)))

        return (0..<groupCount).map { group in
            let start = group * rowsPerGroup
            let end = min(start + rowsPerGroup, registers.count)
            guard start < end else { return [] }
            return Array(start..<end)
        }
    }

    func displayString(for index: Int) -> String {
        guard registers.indices.contains(index) else { return "" }

        switch displayFormat {
        case .signed, .unsigned, .hex, .binary, .float32BE, .float32LE:
            return registers[index].formattedValue(format: displayFormat, allRegisters: registers)
        case .int32:
            guard let value = readUnsignedInteger(at: index, words: 2) else { return "\(registers[index].value) (数据不完整)" }
            return "\(Int32(bitPattern: UInt32(truncatingIfNeeded: value)))"
        case .uint32:
            guard let value = readUnsignedInteger(at: index, words: 2) else { return "\(registers[index].value) (数据不完整)" }
            return "\(UInt32(truncatingIfNeeded: value))"
        case .int64:
            guard let value = readUnsignedInteger(at: index, words: 4) else { return "\(registers[index].value) (数据不完整)" }
            return "\(Int64(bitPattern: value))"
        case .uint64:
            guard let value = readUnsignedInteger(at: index, words: 4) else { return "\(registers[index].value) (数据不完整)" }
            return "\(value)"
        case .double64BE, .double64LE:
            guard let bitPattern = readDoubleBitPattern(at: index, littleEndian: displayFormat == .double64LE) else {
                return "\(registers[index].value) (数据不完整)"
            }
            return String(format: "%.6f", Double(bitPattern: bitPattern))
        }
    }

    func setAddressColumnWidth(_ width: CGFloat) {
        addressColumnWidth = max(Self.minAddressColumnWidth, width)
    }

    func setNameColumnWidth(_ width: CGFloat) {
        nameColumnWidth = max(Self.minNameColumnWidth, width)
    }

    func setValueColumnWidth(_ width: CGFloat) {
        valueColumnWidth = max(Self.minValueColumnWidth, width)
    }

    func selectCell(at index: Int, column: GridCellColumn) {
        guard registers.indices.contains(index) else { return }
        let selection = GridCellSelection(index: index, column: column)
        guard selectedCell != selection else { return }
        selectedCell = selection
    }

    func selectPreferredEditableCell(at index: Int) {
        let preferredColumn: GridCellColumn
        switch selectedCell?.column {
        case .name:
            preferredColumn = .name
        default:
            preferredColumn = .value
        }
        selectCell(at: index, column: preferredColumn)
    }

    func ensureSelection(preferredColumn: GridCellColumn = .value) {
        guard !registers.isEmpty else {
            selectedCell = nil
            return
        }

        if let selectedCell, registers.indices.contains(selectedCell.index) {
            return
        }

        selectCell(at: 0, column: preferredColumn)
    }

    func isSelectedCell(at index: Int, column: GridCellColumn) -> Bool {
        selectedCell == GridCellSelection(index: index, column: column)
    }

    func isSelectedRow(_ index: Int) -> Bool {
        selectedCell?.index == index
    }

    func navigateSelection(from index: Int, column: GridCellColumn, direction: GridNavigationDirection) -> Bool {
        guard let target = nextNavigableCell(from: index, column: column, direction: direction) else {
            return false
        }

        selectCell(at: target.index, column: target.column)
        return true
    }

    func applyBulkValues(_ values: [String], startingAt startIndex: Int) -> (appliedCount: Int, failedValue: String?) {
        guard startIndex >= 0, startIndex < registers.count else {
            return (0, nil)
        }

        var appliedCount = 0
        var registerIndex = startIndex

        for value in values {
            guard registerIndex < registers.count else {
                break
            }

            let span = displayWordSpan
            guard registerIndex + span <= registers.count else {
                break
            }

            if updateValue(at: registerIndex, from: value) {
                appliedCount += 1
                registerIndex += span
            } else {
                return (appliedCount, value)
            }
        }

        return (appliedCount, nil)
    }

    @discardableResult
    func updateValue(at index: Int, from text: String) -> Bool {
        guard registers.indices.contains(index) else { return false }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        switch displayFormat {
        case .signed:
            guard let parsed = Int16(trimmed) else { return false }
            setRegisterValue(UInt16(bitPattern: parsed), at: index)
            return true
        case .unsigned:
            guard let parsed = UInt16(trimmed) else { return false }
            setRegisterValue(parsed, at: index)
            return true
        case .hex:
            let sanitized = trimmed.lowercased().replacingOccurrences(of: "0x", with: "")
            guard let parsed = UInt16(sanitized, radix: 16) else { return false }
            setRegisterValue(parsed, at: index)
            return true
        case .binary:
            let sanitized = trimmed.replacingOccurrences(of: " ", with: "")
            guard let parsed = UInt16(sanitized, radix: 2) else { return false }
            setRegisterValue(parsed, at: index)
            return true
        case .int32:
            guard let parsed = Int32(trimmed) else { return false }
            return writeUnsignedInteger(UInt64(UInt32(bitPattern: parsed)), at: index, words: 2)
        case .uint32:
            guard let parsed = UInt32(trimmed) else { return false }
            return writeUnsignedInteger(UInt64(parsed), at: index, words: 2)
        case .int64:
            guard let parsed = Int64(trimmed) else { return false }
            return writeUnsignedInteger(UInt64(bitPattern: parsed), at: index, words: 4)
        case .uint64:
            guard let parsed = UInt64(trimmed) else { return false }
            return writeUnsignedInteger(parsed, at: index, words: 4)
        case .float32BE:
            guard let parsed = Float(trimmed) else { return false }
            return writeUnsignedInteger(UInt64(parsed.bitPattern), at: index, words: 2)
        case .float32LE:
            guard let parsed = Float(trimmed) else { return false }
            return writeUnsignedInteger(UInt64(parsed.bitPattern), at: index, words: 2, littleEndian: true)
        case .double64BE:
            guard let parsed = Double(trimmed) else { return false }
            return writeUnsignedInteger(parsed.bitPattern, at: index, words: 4)
        case .double64LE:
            guard let parsed = Double(trimmed) else { return false }
            return writeUnsignedInteger(parsed.bitPattern, at: index, words: 4, littleEndian: true)
        }
    }

    private func readUnsignedInteger(at index: Int, words: Int, littleEndian: Bool = false) -> UInt64? {
        guard index >= 0, index + words <= registers.count else { return nil }

        let slice = registers[index..<(index + words)].map(\.value)
        let orderedValues = littleEndian ? Array(slice.reversed()) : slice

        return orderedValues.reduce(UInt64(0)) { partial, value in
            (partial << 16) | UInt64(value)
        }
    }

    private func readDoubleBitPattern(at index: Int, littleEndian: Bool) -> UInt64? {
        readUnsignedInteger(at: index, words: 4, littleEndian: littleEndian)
    }

    private func writeUnsignedInteger(_ value: UInt64, at index: Int, words: Int, littleEndian: Bool = false) -> Bool {
        guard index >= 0, index + words <= registers.count else { return false }

        var chunks: [UInt16] = (0..<words).map { offset in
            let shift = (words - offset - 1) * 16
            return UInt16((value >> UInt64(shift)) & 0xFFFF)
        }

        if littleEndian {
            chunks.reverse()
        }

        setRegisterValues(Array(zip((index..<(index + words)), chunks)))

        return true
    }

    func setRegisterValue(_ value: UInt16, at index: Int) {
        guard registers.indices.contains(index) else { return }
        guard registers[index].value != value else { return }

        var updatedRegister = registers[index]
        updatedRegister.value = value
        registers[index] = updatedRegister
    }

    func setRegisterValues(_ updates: [(index: Int, value: UInt16)]) {
        let validUpdates = updates.filter { registers.indices.contains($0.index) }
        guard !validUpdates.isEmpty else { return }

        var changed = false
        var nextRegisters = registers

        for update in validUpdates where nextRegisters[update.index].value != update.value {
            nextRegisters[update.index].value = update.value
            changed = true
        }

        guard changed else { return }
        registers = nextRegisters
    }

    private func nextNavigableCell(from index: Int, column: GridCellColumn, direction: GridNavigationDirection) -> (index: Int, column: GridCellColumn)? {
        guard registers.indices.contains(index) else { return nil }

        switch direction {
        case .up:
            guard index > 0, column != .address else { return nil }
            return (index - 1, column)
        case .down:
            guard index + 1 < registers.count, column != .address else { return nil }
            return (index + 1, column)
        case .forward:
            switch column {
            case .name:
                return (index, .value)
            case .value:
                guard index + 1 < registers.count else { return nil }
                return (index + 1, .name)
            case .address:
                return (index, .name)
            }
        case .backward:
            switch column {
            case .value:
                return (index, .name)
            case .name:
                guard index > 0 else { return nil }
                return (index - 1, .value)
            case .address:
                return nil
            }
        }
    }
}
