import Foundation

enum ModbusError: UInt8 {
    case illegalFunction = 0x01
    case illegalDataAddress = 0x02
    case illegalDataValue = 0x03
    case slaveDeviceFailure = 0x04
}

struct ModbusTCPFrame {
    let transactionID: UInt16
    let protocolID: UInt16
    let unitID: UInt8
    let functionCode: UInt8
    let data: Data
    
    static func parse(from data: Data) -> ModbusTCPFrame? {
        // MBAP length includes Unit ID + PDU(function code + payload).
        // Reject frames that cannot even contain a function code.
        guard data.count >= 8 else { return nil }
        
        let transactionID = data.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt16.self).bigEndian }
        let protocolID = data.withUnsafeBytes { $0.load(fromByteOffset: 2, as: UInt16.self).bigEndian }
        let length = data.withUnsafeBytes { $0.load(fromByteOffset: 4, as: UInt16.self).bigEndian }
        let unitID = data[6]
        
        guard length >= 2 else { return nil }
        let frameLength = 6 + Int(length)
        guard data.count >= frameLength else { return nil }
        
        let functionCode = data[7]
        let payload = data.subdata(in: 8..<frameLength)
        
        return ModbusTCPFrame(
            transactionID: transactionID,
            protocolID: protocolID,
            unitID: unitID,
            functionCode: functionCode,
            data: payload
        )
    }
    
    func makeResponse(payload: Data) -> Data {
        var response = Data()
        let length = UInt16(payload.count + 2).bigEndian // UnitID + FC + Payload
        
        withUnsafeBytes(of: transactionID.bigEndian) { response.append(contentsOf: $0) }
        withUnsafeBytes(of: protocolID.bigEndian) { response.append(contentsOf: $0) }
        withUnsafeBytes(of: length) { response.append(contentsOf: $0) }
        response.append(unitID)
        response.append(functionCode)
        response.append(payload)
        
        return response
    }
    
    func makeErrorResponse(errorCode: ModbusError) -> Data {
        var response = Data()
        let length = UInt16(3).bigEndian // UnitID + (FC|0x80) + ErrorCode
        
        withUnsafeBytes(of: transactionID.bigEndian) { response.append(contentsOf: $0) }
        withUnsafeBytes(of: protocolID.bigEndian) { response.append(contentsOf: $0) }
        withUnsafeBytes(of: length) { response.append(contentsOf: $0) }
        response.append(unitID)
        response.append(functionCode | 0x80)
        response.append(errorCode.rawValue)
        
        return response
    }
}

struct ModbusRTUFrame {
    let unitID: UInt8
    let functionCode: UInt8
    let data: Data
    
    static func parse(from data: Data) -> ModbusRTUFrame? {
        guard data.count >= 4 else { return nil }
        
        let unitID = data[0]
        let functionCode = data[1]
        let payload = data.subdata(in: 2..<data.count - 2)
        let receivedCRC = data.suffix(2).withUnsafeBytes { $0.load(as: UInt16.self) }
        
        let calculatedCRC = calculateCRC(data.prefix(data.count - 2))
        guard receivedCRC == calculatedCRC else { return nil }
        
        return ModbusRTUFrame(unitID: unitID, functionCode: functionCode, data: payload)
    }
    
    func makeResponse(payload: Data) -> Data {
        var response = Data()
        response.append(unitID)
        response.append(functionCode)
        response.append(payload)
        
        let crc = ModbusRTUFrame.calculateCRC(response)
        withUnsafeBytes(of: crc) { response.append(contentsOf: $0) }
        
        return response
    }
    
    func makeErrorResponse(errorCode: ModbusError) -> Data {
        var response = Data()
        response.append(unitID)
        response.append(functionCode | 0x80)
        response.append(errorCode.rawValue)
        
        let crc = ModbusRTUFrame.calculateCRC(response)
        withUnsafeBytes(of: crc) { response.append(contentsOf: $0) }
        
        return response
    }
    
    static func calculateCRC(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in data {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if (crc & 0x0001) != 0 {
                    crc >>= 1
                    crc ^= 0xA001
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }
}
