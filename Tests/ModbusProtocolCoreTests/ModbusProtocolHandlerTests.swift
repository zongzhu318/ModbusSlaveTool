import XCTest
@testable import ModbusProtocolCore

final class ModbusProtocolHandlerTests: XCTestCase {
    func testTCPFrameParsesValidRequest() {
        let request = Data([
            0x00, 0x01, // transaction id
            0x00, 0x00, // protocol id
            0x00, 0x06, // length
            0x11,       // unit id
            0x03,       // function code
            0x00, 0x10, // start address
            0x00, 0x02  // quantity
        ])

        let frame = ModbusTCPFrame.parse(from: request)

        XCTAssertNotNil(frame)
        XCTAssertEqual(frame?.transactionID, 1)
        XCTAssertEqual(frame?.protocolID, 0)
        XCTAssertEqual(frame?.unitID, 0x11)
        XCTAssertEqual(frame?.functionCode, 0x03)
        XCTAssertEqual(frame?.data, Data([0x00, 0x10, 0x00, 0x02]))
    }

    func testTCPFrameRejectsLengthWithoutFunctionCode() {
        let malformed = Data([
            0x00, 0x01,
            0x00, 0x00,
            0x00, 0x01,
            0x11
        ])

        XCTAssertNil(ModbusTCPFrame.parse(from: malformed))
    }

    func testTCPFrameRejectsIncompletePayload() {
        let incomplete = Data([
            0x00, 0x01,
            0x00, 0x00,
            0x00, 0x06,
            0x11,
            0x03,
            0x00, 0x10
        ])

        XCTAssertNil(ModbusTCPFrame.parse(from: incomplete))
    }

    func testTCPErrorResponseSetsExceptionBit() {
        let request = Data([
            0x00, 0x02,
            0x00, 0x00,
            0x00, 0x06,
            0x01,
            0x03,
            0x00, 0x00,
            0x00, 0x01
        ])

        let frame = try XCTUnwrap(ModbusTCPFrame.parse(from: request))
        let response = frame.makeErrorResponse(errorCode: .illegalDataAddress)

        XCTAssertEqual(response, Data([
            0x00, 0x02,
            0x00, 0x00,
            0x00, 0x03,
            0x01,
            0x83,
            0x02
        ]))
    }

    func testRTUFrameParsesValidRequestWithCRC() {
        var request = Data([0x01, 0x03, 0x00, 0x10, 0x00, 0x02])
        let crc = ModbusRTUFrame.calculateCRC(request)
        withUnsafeBytes(of: crc) { request.append(contentsOf: $0) }

        let frame = ModbusRTUFrame.parse(from: request)

        XCTAssertNotNil(frame)
        XCTAssertEqual(frame?.unitID, 0x01)
        XCTAssertEqual(frame?.functionCode, 0x03)
        XCTAssertEqual(frame?.data, Data([0x00, 0x10, 0x00, 0x02]))
    }

    func testRTUFrameRejectsInvalidCRC() {
        let malformed = Data([0x01, 0x03, 0x00, 0x10, 0x00, 0x02, 0x00, 0x00])

        XCTAssertNil(ModbusRTUFrame.parse(from: malformed))
    }

    func testRTUResponseAppendsCRC() {
        let frame = ModbusRTUFrame(unitID: 0x01, functionCode: 0x03, data: Data())
        let response = frame.makeResponse(payload: Data([0x02, 0x12, 0x34]))
        let payloadWithoutCRC = Data(response.dropLast(2))
        let expectedCRC = ModbusRTUFrame.calculateCRC(payloadWithoutCRC)
        let actualCRC = response.suffix(2).withUnsafeBytes { $0.load(as: UInt16.self) }

        XCTAssertEqual(actualCRC, expectedCRC)
    }
}
