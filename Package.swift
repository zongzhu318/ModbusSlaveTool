// swift-tools-version:5.3

import PackageDescription

let package = Package(
    name: "ModbusSlaveProtocolTests",
    products: [
        .library(
            name: "ModbusProtocolCore",
            targets: ["ModbusProtocolCore"]
        )
    ],
    targets: [
        .target(
            name: "ModbusProtocolCore",
            path: "Modbus Slave/Sources/ModbusSlaveApp/Utils",
            sources: ["ModbusProtocolHandler.swift"]
        ),
        .testTarget(
            name: "ModbusProtocolCoreTests",
            dependencies: ["ModbusProtocolCore"]
        )
    ]
)
