import Foundation
import SwiftUI
import Combine
import Network
import Darwin

protocol ModbusProtocol {
    func start()
    func stop()
}

// 串口配置模型
struct SerialConfig {
    var portName: String = "/dev/cu.usbserial"
    var baudRate: Int = 9600
    var dataBits: Int = 8
    var stopBits: Int = 1
    var parity: String = "None"
}

final class NativeSerialPort {
    enum SerialError: LocalizedError {
        case openFailed(String)
        case unsupportedBaudRate(Int)
        case configurationFailed(String)
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .openFailed(let message):
                return message
            case .unsupportedBaudRate(let rate):
                return "Unsupported baud rate: \(rate)"
            case .configurationFailed(let message):
                return message
            case .writeFailed(let message):
                return message
            }
        }
    }

    static func availablePortPaths() -> [String] {
        let devPath = "/dev"
        let candidates = (try? FileManager.default.contentsOfDirectory(atPath: devPath)) ?? []
        return candidates
            .filter { $0.hasPrefix("cu.") || $0.hasPrefix("tty.") }
            .sorted()
            .map { "\(devPath)/\($0)" }
    }

    var onReceive: ((Data) -> Void)?
    var onError: ((Error) -> Void)?

    private let queue: DispatchQueue
    private var fileDescriptor: Int32 = -1
    private var readSource: DispatchSourceRead?

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    deinit {
        close()
    }

    func open(config: SerialConfig) throws {
        close()

        let flags = O_RDWR | O_NOCTTY | O_NONBLOCK
        let descriptor = Darwin.open(config.portName, flags)
        guard descriptor >= 0 else {
            throw SerialError.openFailed("Failed to open serial port \(config.portName): \(String(cString: strerror(errno)))")
        }

        do {
            try configure(descriptor: descriptor, config: config)
            fileDescriptor = descriptor
            try startReadLoop()
        } catch {
            Darwin.close(descriptor)
            throw error
        }
    }

    func close() {
        let descriptor = fileDescriptor
        fileDescriptor = -1
        readSource?.cancel()
        readSource = nil

        if descriptor >= 0 {
            Darwin.close(descriptor)
        }
    }

    func write(_ data: Data) throws {
        guard fileDescriptor >= 0 else {
            throw SerialError.writeFailed("Serial port is not open.")
        }

        let result = data.withUnsafeBytes { bytes in
            Darwin.write(fileDescriptor, bytes.baseAddress, bytes.count)
        }

        if result < 0 {
            throw SerialError.writeFailed("Failed to write serial data: \(String(cString: strerror(errno)))")
        }
    }

    private func startReadLoop() throws {
        guard fileDescriptor >= 0 else {
            throw SerialError.configurationFailed("Cannot start read loop before opening the serial port.")
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fileDescriptor, queue: queue)
        source.setEventHandler { [weak self] in
            self?.readAvailableData()
        }
        source.setCancelHandler {}
        readSource = source
        source.resume()
    }

    private func readAvailableData() {
        guard fileDescriptor >= 0 else { return }

        var buffer = [UInt8](repeating: 0, count: 512)
        let count = Darwin.read(fileDescriptor, &buffer, buffer.count)

        if count > 0 {
            onReceive?(Data(buffer.prefix(Int(count))))
            return
        }

        if count < 0 && errno == EAGAIN {
            return
        }

        if count != 0 {
            onError?(SerialError.openFailed("Serial read failed: \(String(cString: strerror(errno)))"))
        }
    }

    private func configure(descriptor: Int32, config: SerialConfig) throws {
        var options = termios()
        guard tcgetattr(descriptor, &options) == 0 else {
            throw SerialError.configurationFailed("Failed to read serial settings: \(String(cString: strerror(errno)))")
        }

        guard let baudRate = baudRateConstant(for: config.baudRate) else {
            throw SerialError.unsupportedBaudRate(config.baudRate)
        }

        cfmakeraw(&options)
        options.c_cflag |= tcflag_t(CLOCAL | CREAD)
        options.c_cflag &= ~tcflag_t(CSIZE)
        options.c_iflag = 0
        options.c_oflag = 0
        options.c_lflag = 0

        switch config.dataBits {
        case 7:
            options.c_cflag |= tcflag_t(CS7)
        default:
            options.c_cflag |= tcflag_t(CS8)
        }

        if config.stopBits == 2 {
            options.c_cflag |= tcflag_t(CSTOPB)
        } else {
            options.c_cflag &= ~tcflag_t(CSTOPB)
        }

        switch config.parity {
        case "Even":
            options.c_cflag |= tcflag_t(PARENB)
            options.c_cflag &= ~tcflag_t(PARODD)
        case "Odd":
            options.c_cflag |= tcflag_t(PARENB)
            options.c_cflag |= tcflag_t(PARODD)
        default:
            options.c_cflag &= ~tcflag_t(PARENB)
        }

        options.c_cc.16 = 1
        options.c_cc.17 = 0

        cfsetispeed(&options, baudRate)
        cfsetospeed(&options, baudRate)

        guard tcsetattr(descriptor, TCSANOW, &options) == 0 else {
            throw SerialError.configurationFailed("Failed to apply serial settings: \(String(cString: strerror(errno)))")
        }

        tcflush(descriptor, TCIOFLUSH)
        fcntl(descriptor, F_SETFL, 0)
    }

    private func baudRateConstant(for baudRate: Int) -> speed_t? {
        switch baudRate {
        case 50: return speed_t(B50)
        case 75: return speed_t(B75)
        case 110: return speed_t(B110)
        case 134: return speed_t(B134)
        case 150: return speed_t(B150)
        case 200: return speed_t(B200)
        case 300: return speed_t(B300)
        case 600: return speed_t(B600)
        case 1200: return speed_t(B1200)
        case 1800: return speed_t(B1800)
        case 2400: return speed_t(B2400)
        case 4800: return speed_t(B4800)
        case 9600: return speed_t(B9600)
        case 19200: return speed_t(B19200)
        case 38400: return speed_t(B38400)
        case 57600: return speed_t(B57600)
        case 115200: return speed_t(B115200)
        case 230400: return speed_t(B230400)
        default: return nil
        }
    }
}

class ModbusRTUServer: ObservableObject, ModbusProtocol {
    @Published var isRunning = false
    private weak var slaveProvider: AppState?
    private var config: SerialConfig
    private let serialQueue = DispatchQueue(label: "modbus.rtu.serial")
    private var serialPort: NativeSerialPort?
    private var receiveBuffer = Data()
    
    // 注意：实际开发中，macOS 串口通信通常需要 ORSSerialPort 或类似库
    // 这里实现核心逻辑框架，展示如何处理 RTU 报文
    
    init(config: SerialConfig = SerialConfig(), slaveProvider: AppState) {
        self.config = config
        self.slaveProvider = slaveProvider
    }
    
    func start() {
        stop()

        let serialPort = NativeSerialPort(queue: serialQueue)
        serialPort.onReceive = { [weak self] data in
            self?.handleIncomingSerialData(data)
        }
        serialPort.onError = { [weak self] error in
            print("Modbus RTU serial error: \(error.localizedDescription)")
            self?.stop()
        }

        do {
            try serialPort.open(config: config)
            self.serialPort = serialPort
            receiveBuffer.removeAll(keepingCapacity: true)
            print("Modbus RTU Server started on \(config.portName) @ \(config.baudRate) bps")
            DispatchQueue.main.async { self.isRunning = true }
        } catch {
            print("Failed to open serial port: \(error.localizedDescription)")
            DispatchQueue.main.async { self.isRunning = false }
        }
    }
    
    func stop() {
        serialPort?.close()
        serialPort = nil
        receiveBuffer.removeAll(keepingCapacity: false)
        print("Modbus RTU Server stopped.")
        DispatchQueue.main.async { self.isRunning = false }
    }

    private func registerRange(address: UInt16, quantity: UInt16, slave: ModbusSlaveModel) -> Range<Int>? {
        guard quantity > 0 else { return nil }

        let startIndex = Int(address) - Int(slave.startAddress)
        let endIndex = startIndex + Int(quantity)

        guard startIndex >= 0, endIndex <= slave.registers.count else {
            return nil
        }

        return startIndex..<endIndex
    }
    
    // 模拟从串口接收到原始字节流后的处理逻辑
    func handleReceivedBytes(_ data: Data) -> Data? {
        guard let frame = ModbusRTUFrame.parse(from: data) else { return nil }
        
        guard let slave = slaveProvider?.slaves.first(where: { $0.slaveID == frame.unitID }) else {
            return nil
        }
        
        var responseData: Data
        
        switch frame.functionCode {
        case 1:
            responseData = handleReadCoils(frame, slave: slave)
        case 3:
            responseData = handleReadHoldingRegisters(frame, slave: slave)
        case 6:
            responseData = handleWriteSingleRegister(frame, slave: slave)
        case 16:
            responseData = handleWriteMultipleRegisters(frame, slave: slave)
        default:
            responseData = frame.makeErrorResponse(errorCode: .illegalFunction)
        }
        
        return responseData
    }

    private func handleIncomingSerialData(_ data: Data) {
        receiveBuffer.append(data)
        processReceiveBuffer()
    }

    private func processReceiveBuffer() {
        while let frameData = nextFrameFromBuffer() {
            slaveProvider?.addLog(direction: .rx, data: frameData)

            guard let response = handleReceivedBytes(frameData) else { continue }

            do {
                try serialPort?.write(response)
                slaveProvider?.addLog(direction: .tx, data: response)
            } catch {
                print("Failed to write RTU response: \(error.localizedDescription)")
                stop()
                break
            }
        }
    }

    private func nextFrameFromBuffer() -> Data? {
        while !receiveBuffer.isEmpty {
            guard let expectedLength = expectedFrameLength(in: receiveBuffer) else {
                return nil
            }

            guard receiveBuffer.count >= expectedLength else {
                return nil
            }

            let candidate = Data(receiveBuffer.prefix(expectedLength))
            if ModbusRTUFrame.parse(from: candidate) != nil {
                receiveBuffer.removeFirst(expectedLength)
                return candidate
            }

            receiveBuffer.removeFirst()
        }

        return nil
    }

    private func expectedFrameLength(in buffer: Data) -> Int? {
        guard buffer.count >= 2 else { return nil }

        switch buffer[1] {
        case 1, 3, 5, 6:
            return 8
        case 15, 16:
            guard buffer.count >= 7 else { return nil }
            return 9 + Int(buffer[6])
        default:
            return buffer.count >= 8 ? 8 : nil
        }
    }
    
    // 以下复用 TCP 的业务处理逻辑，但返回 RTU 格式响应
    private func handleReadHoldingRegisters(_ frame: ModbusRTUFrame, slave: ModbusSlaveModel) -> Data {
        guard frame.data.count >= 4 else {
            return frame.makeErrorResponse(errorCode: .illegalDataValue)
        }

        let address = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt16.self).bigEndian }
        let quantity = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 2, as: UInt16.self).bigEndian }

        guard let registerRange = registerRange(address: address, quantity: quantity, slave: slave) else {
            return frame.makeErrorResponse(errorCode: .illegalDataAddress)
        }
        
        var payload = Data()
        payload.append(UInt8(quantity * 2))
        for index in registerRange {
            let value = slave.registers[index].value
            withUnsafeBytes(of: value.bigEndian) { payload.append(contentsOf: $0) }
        }
        
        return frame.makeResponse(payload: payload)
    }
    
    // 其他功能码处理函数类似 handleReadHoldingRegisters...
    private func handleReadCoils(_ frame: ModbusRTUFrame, slave: ModbusSlaveModel) -> Data {
        // 实现略，逻辑同 TCP 版本，仅响应封装不同
        return frame.makeResponse(payload: Data([0x01, 0x00])) 
    }
    
    private func handleWriteSingleRegister(_ frame: ModbusRTUFrame, slave: ModbusSlaveModel) -> Data {
        guard frame.data.count >= 4 else {
            return frame.makeErrorResponse(errorCode: .illegalDataValue)
        }

        let address = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt16.self).bigEndian }
        let value = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 2, as: UInt16.self).bigEndian }

        guard let registerIndex = registerRange(address: address, quantity: 1, slave: slave)?.lowerBound else {
            return frame.makeErrorResponse(errorCode: .illegalDataAddress)
        }

        DispatchQueue.main.async {
            slave.setRegisterValue(value, at: registerIndex)
        }

        return frame.makeResponse(payload: frame.data)
    }
    
    private func handleWriteMultipleRegisters(_ frame: ModbusRTUFrame, slave: ModbusSlaveModel) -> Data {
        guard frame.data.count >= 5 else {
            return frame.makeErrorResponse(errorCode: .illegalDataValue)
        }

        let address = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt16.self).bigEndian }
        let quantity = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 2, as: UInt16.self).bigEndian }
        let byteCount = Int(frame.data[4])
        let requiredByteCount = Int(quantity) * 2

        guard byteCount == requiredByteCount, frame.data.count >= 5 + requiredByteCount else {
            return frame.makeErrorResponse(errorCode: .illegalDataValue)
        }

        guard let registerRange = registerRange(address: address, quantity: quantity, slave: slave) else {
            return frame.makeErrorResponse(errorCode: .illegalDataAddress)
        }

        var values: [UInt16] = []
        values.reserveCapacity(registerRange.count)

        for offset in 0..<registerRange.count {
            let value = frame.data.withUnsafeBytes {
                $0.load(fromByteOffset: 5 + (offset * 2), as: UInt16.self).bigEndian
            }
            values.append(value)
        }

        DispatchQueue.main.async {
            slave.setRegisterValues(Array(zip(registerRange, values)))
        }

        return frame.makeResponse(payload: frame.data.prefix(4))
    }
}

class ModbusTCPServer: ObservableObject, ModbusProtocol {
    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var port: NWEndpoint.Port
    private weak var slaveProvider: AppState?
    
    @Published var isRunning = false
    
    init(port: UInt16 = 502, slaveProvider: AppState) {
        self.port = NWEndpoint.Port(rawValue: port)!
        self.slaveProvider = slaveProvider
    }

    private func registerRange(address: UInt16, quantity: UInt16, slave: ModbusSlaveModel) -> Range<Int>? {
        guard quantity > 0 else { return nil }

        let startIndex = Int(address) - Int(slave.startAddress)
        let endIndex = startIndex + Int(quantity)

        guard startIndex >= 0, endIndex <= slave.registers.count else {
            return nil
        }

        return startIndex..<endIndex
    }
    
    func start() {
        do {
            let listener = try NWListener(using: .tcp, on: port)
            self.listener = listener
            
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    print("Modbus TCP Server ready on port \(self.port)")
                    DispatchQueue.main.async { self.isRunning = true }
                case .failed(let error):
                    print("Modbus TCP Server failed: \(error)")
                    self.stop()
                default:
                    break
                }
            }
            
            listener.newConnectionHandler = { connection in
                self.handleNewConnection(connection)
            }
            
            listener.start(queue: .global())
        } catch {
            print("Failed to start listener: \(error)")
        }
    }
    
    func stop() {
        listener?.cancel()
        listener = nil
        for connection in connections {
            connection.cancel()
        }
        connections.removeAll()
        DispatchQueue.main.async { self.isRunning = false }
    }
    
    private func handleNewConnection(_ connection: NWConnection) {
        connections.append(connection)
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled:
                if let index = self.connections.firstIndex(where: { $0 === connection }) {
                    self.connections.remove(at: index)
                }
            default:
                break
            }
        }
        receiveData(from: connection)
        connection.start(queue: .global())
    }
    
    private func receiveData(from connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 7, maximumLength: 260) { data, _, isComplete, error in
            if let data = data, !data.isEmpty {
                self.slaveProvider?.addLog(direction: .rx, data: data)
                self.processModbusRequest(data, connection: connection)
            }
            if isComplete || error != nil {
                connection.cancel()
            } else {
                self.receiveData(from: connection)
            }
        }
    }
    
    private func processModbusRequest(_ data: Data, connection: NWConnection) {
        guard let frame = ModbusTCPFrame.parse(from: data) else { return }
        
        // 查找对应的 Slave
        guard let slave = slaveProvider?.slaves.first(where: { $0.slaveID == frame.unitID }) else {
            // 如果没找到对应 ID，且没有开启 "Ignore Unit ID"，则不响应或返回错误
            return 
        }
        
        var responseData: Data
        
        switch frame.functionCode {
        case 1: // Read Coils
            responseData = handleReadCoils(frame, slave: slave)
        case 3: // Read Holding Registers
            responseData = handleReadHoldingRegisters(frame, slave: slave)
        case 5: // Write Single Coil
            responseData = handleWriteSingleCoil(frame, slave: slave)
        case 6: // Write Single Register
            responseData = handleWriteSingleRegister(frame, slave: slave)
        case 15: // Write Multiple Coils
            responseData = handleWriteMultipleCoils(frame, slave: slave)
        case 16: // Write Multiple Registers
            responseData = handleWriteMultipleRegisters(frame, slave: slave)
        default:
            responseData = frame.makeErrorResponse(errorCode: .illegalFunction)
        }
        
        connection.send(content: responseData, completion: .contentProcessed({ error in
            if let error = error {
                print("Send error: \(error)")
            } else {
                self.slaveProvider?.addLog(direction: .tx, data: responseData)
            }
        }))
    }
    
    private func handleReadCoils(_ frame: ModbusTCPFrame, slave: ModbusSlaveModel) -> Data {
        guard frame.data.count >= 4 else {
            return frame.makeErrorResponse(errorCode: .illegalDataValue)
        }
        
        let address = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt16.self).bigEndian }
        let quantity = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 2, as: UInt16.self).bigEndian }

        guard let registerRange = registerRange(address: address, quantity: quantity, slave: slave) else {
            return frame.makeErrorResponse(errorCode: .illegalDataAddress)
        }
        
        let byteCount = Int((quantity + 7) / 8)
        var payload = Data()
        payload.append(UInt8(byteCount))
        
        var currentByte: UInt8 = 0
        for (i, index) in registerRange.enumerated() {
            let bitIndex = i % 8
            if slave.registers[index].value != 0 {
                currentByte |= (1 << bitIndex)
            }
            
            if bitIndex == 7 || i == registerRange.count - 1 {
                payload.append(currentByte)
                currentByte = 0
            }
        }
        
        return frame.makeResponse(payload: payload)
    }
    
    private func handleReadHoldingRegisters(_ frame: ModbusTCPFrame, slave: ModbusSlaveModel) -> Data {
        guard frame.data.count >= 4 else {
            return frame.makeErrorResponse(errorCode: .illegalDataValue)
        }
        
        let address = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt16.self).bigEndian }
        let quantity = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 2, as: UInt16.self).bigEndian }

        guard let registerRange = registerRange(address: address, quantity: quantity, slave: slave) else {
            return frame.makeErrorResponse(errorCode: .illegalDataAddress)
        }
        
        var payload = Data()
        payload.append(UInt8(registerRange.count * 2))

        for index in registerRange {
            let value = slave.registers[index].value
            withUnsafeBytes(of: value.bigEndian) { payload.append(contentsOf: $0) }
        }
        
        return frame.makeResponse(payload: payload)
    }
    
    private func handleWriteSingleCoil(_ frame: ModbusTCPFrame, slave: ModbusSlaveModel) -> Data {
        guard frame.data.count >= 4 else {
            return frame.makeErrorResponse(errorCode: .illegalDataValue)
        }
        
        let address = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt16.self).bigEndian }
        let value = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 2, as: UInt16.self).bigEndian }

        guard value == 0x0000 || value == 0xFF00 else {
            return frame.makeErrorResponse(errorCode: .illegalDataValue)
        }

        guard let registerIndex = registerRange(address: address, quantity: 1, slave: slave)?.lowerBound else {
            return frame.makeErrorResponse(errorCode: .illegalDataAddress)
        }

        DispatchQueue.main.async {
            slave.setRegisterValue(value == 0xFF00 ? 1 : 0, at: registerIndex)
        }
        
        return frame.makeResponse(payload: frame.data)
    }
    
    private func handleWriteSingleRegister(_ frame: ModbusTCPFrame, slave: ModbusSlaveModel) -> Data {
        guard frame.data.count >= 4 else {
            return frame.makeErrorResponse(errorCode: .illegalDataValue)
        }
        
        let address = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt16.self).bigEndian }
        let value = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 2, as: UInt16.self).bigEndian }

        guard let registerIndex = registerRange(address: address, quantity: 1, slave: slave)?.lowerBound else {
            return frame.makeErrorResponse(errorCode: .illegalDataAddress)
        }

        DispatchQueue.main.async {
            slave.setRegisterValue(value, at: registerIndex)
        }
        
        return frame.makeResponse(payload: frame.data)
    }
    
    private func handleWriteMultipleCoils(_ frame: ModbusTCPFrame, slave: ModbusSlaveModel) -> Data {
        guard frame.data.count >= 6 else {
            return frame.makeErrorResponse(errorCode: .illegalDataValue)
        }
        
        let address = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt16.self).bigEndian }
        let quantity = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 2, as: UInt16.self).bigEndian }
        let byteCount = Int(frame.data[4])
        let requiredByteCount = Int((quantity + 7) / 8)

        guard byteCount == requiredByteCount, frame.data.count >= 5 + requiredByteCount else {
            return frame.makeErrorResponse(errorCode: .illegalDataValue)
        }

        guard let registerRange = registerRange(address: address, quantity: quantity, slave: slave) else {
            return frame.makeErrorResponse(errorCode: .illegalDataAddress)
        }

        var bitValues: [Bool] = []
        bitValues.reserveCapacity(registerRange.count)

        for i in 0..<registerRange.count {
            let byteOffset = 5 + (i / 8)
            let bitOffset = i % 8
            let byte = frame.data[byteOffset]
            let isOn = (byte & (1 << bitOffset)) != 0
            bitValues.append(isOn)
        }
        
        DispatchQueue.main.async {
            slave.setRegisterValues(Array(zip(registerRange, bitValues.map { $0 ? UInt16(1) : UInt16(0) })))
        }
        
        var payload = Data()
        withUnsafeBytes(of: address.bigEndian) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: quantity.bigEndian) { payload.append(contentsOf: $0) }
        
        return frame.makeResponse(payload: payload)
    }
    
    private func handleWriteMultipleRegisters(_ frame: ModbusTCPFrame, slave: ModbusSlaveModel) -> Data {
        guard frame.data.count >= 6 else {
            return frame.makeErrorResponse(errorCode: .illegalDataValue)
        }
        
        let address = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt16.self).bigEndian }
        let quantity = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 2, as: UInt16.self).bigEndian }
        let byteCount = Int(frame.data[4])
        let requiredByteCount = Int(quantity) * 2

        guard byteCount == requiredByteCount, frame.data.count >= 5 + requiredByteCount else {
            return frame.makeErrorResponse(errorCode: .illegalDataValue)
        }

        guard let registerRange = registerRange(address: address, quantity: quantity, slave: slave) else {
            return frame.makeErrorResponse(errorCode: .illegalDataAddress)
        }

        var values: [UInt16] = []
        values.reserveCapacity(registerRange.count)

        for i in 0..<registerRange.count {
            let val = frame.data.withUnsafeBytes { $0.load(fromByteOffset: 5 + (i * 2), as: UInt16.self).bigEndian }
            values.append(val)
        }
        
        DispatchQueue.main.async {
            slave.setRegisterValues(Array(zip(registerRange, values)))
        }
        
        var payload = Data()
        withUnsafeBytes(of: address.bigEndian) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: quantity.bigEndian) { payload.append(contentsOf: $0) }
        
        return frame.makeResponse(payload: payload)
    }
}
