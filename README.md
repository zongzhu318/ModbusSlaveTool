# Modbus Slave（macOS）

一个面向 macOS 的 Modbus Slave 工具，支持 Modbus TCP 与 Modbus RTU（串口），提供可编辑寄存器表格、多显示格式、批量写入、通信日志，以及项目保存/打开（.mbslave）。

## 功能概览

- 多从站管理：新增/删除从站，配置从站 ID、功能码、起始地址、数量
- 协议支持：
  - Modbus TCP Server（监听端口，可被 Modbus Poll 等工具连接）
  - Modbus RTU Server（打开系统串口设备 /dev/cu.*）
- 表格编辑：
  - Name/Value 可编辑
  - 键盘导航（Tab/Enter/上下键），兼容中文输入法候选态
  - 列宽拖拽与记忆
  - 多列显示（1–4 列）
  - 数值输入校验与错误提示（红色边框）
- 多显示格式：有符号/无符号/十六进制/二进制/32 位/64 位/Float/Double（大小端）
- 工程文件：
  - 新建/打开/保存/另存为
  - 修改提示（dirty state），关闭前提示保存
- 辅助工具：
  - 通信日志（收发报文十六进制）
  - 批量粘贴写入（从剪贴板按分隔符解析）

## 快速开始（使用）

1. 打开应用
2. 点击“连接设置”，选择连接方式（TCP 或 RTU），配置端口/串口
3. 点击“启动服务”
4. 在左侧选择从站，在主表格里编辑 Name/Value

更完整的操作说明见：
- docs/使用手册.md

## 快速开始（开发）

### 环境

- macOS
- Xcode（建议使用与系统匹配的最新版本）

### 打开工程

- 方式 1：打开 Xcode 工程文件
  - `Modbus Slave.xcodeproj`
- 方式 2：仅运行协议层单元测试（SwiftPM）
  - 根目录存在 `Package.swift`，用于编译 Utils/ModbusProtocolHandler.swift 与 tests

### 目录结构

- Modbus Slave/Sources/ModbusSlaveApp/AppEntry.swift：主 UI、状态管理、交互逻辑
- Modbus Slave/Sources/ModbusSlaveApp/Models/ModbusDataModels.swift：核心数据模型（从站/寄存器/显示格式/导航等）
- Modbus Slave/Sources/ModbusSlaveApp/Protocols/ModbusServer.swift：Modbus TCP/RTU 服务端实现
- Modbus Slave/Sources/ModbusSlaveApp/Utils/ModbusProtocolHandler.swift：Modbus 帧解析/构造与校验

## 常见问题

### 1) 启动 TCP 失败：Address already in use

说明端口被占用（例如 502 被系统或其他程序占用，或应用旧实例未退出）。

处理方式：

- 在“连接设置”把端口改成空闲端口（例如 1502）
- 或关闭占用端口的程序后再启动

### 2) Modbus Poll 写入后 UI 没有反显

优先确认：

- 应用端 TCP 服务确实启动成功（没有端口占用错误）
- Modbus Poll 连接到的端口与应用一致
- 通信日志能看到 RX/TX 报文

更多排查见 docs/使用手册.md 的“联调与排查”章节。

## 文档

- docs/使用手册.md：面向使用者的操作手册（含 Modbus Poll 联调）
- docs/项目文档.md：面向开发者的架构、模块、数据流说明

