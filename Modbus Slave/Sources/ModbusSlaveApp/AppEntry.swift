import SwiftUI
import Combine
import AppKit

enum ConnectionMode: String, CaseIterable, Identifiable {
    case tcp = "Modbus TCP/IP"
    case rtu = "Modbus RTU"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .tcp:
            return "Modbus TCP/IP (网络)"
        case .rtu:
            return "Modbus RTU (串口)"
        }
    }
}

@main
struct ModbusSlaveApp: App {
    @StateObject private var appState = AppState()
    @NSApplicationDelegateAdaptor(ModbusSlaveAppDelegate.self) private var appDelegate
    
    var body: some Scene {
        WindowGroup {
            MainView()
                .environmentObject(appState)
                .onAppear {
                    appDelegate.appState = appState
                }
        }
        .commands {
            // 这里可以添加菜单栏命令，模仿商用版的菜单
            CommandGroup(after: .newItem) {
                Button("新建") { appState.newProject() }
                    .keyboardShortcut("n")
                Button("打开...") { appState.openProject() }
                    .keyboardShortcut("o")
                Button("保存") { appState.saveProject() }
                    .keyboardShortcut("s")
                Button("另存为...") { appState.saveProjectAs() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
            }
            
            CommandMenu("连接") {
                Button("连接设置...") {
                    appState.showConnectionSetup = true
                }
                Button("断开连接") {
                    appState.disconnect()
                }
            }
            
            CommandMenu("显示") {
                Button(appState.menuLabel(for: .signed)) {
                    appState.setDisplayFormat(.signed)
                }
                .keyboardShortcut("s", modifiers: [.option, .shift])

                Button(appState.menuLabel(for: .unsigned)) {
                    appState.setDisplayFormat(.unsigned)
                }
                .keyboardShortcut("u", modifiers: [.option, .shift])

                Button(appState.menuLabel(for: .hex)) {
                    appState.setDisplayFormat(.hex)
                }
                .keyboardShortcut("h", modifiers: [.option, .shift])

                Button(appState.menuLabel(for: .binary)) {
                    appState.setDisplayFormat(.binary)
                }
                .keyboardShortcut("b", modifiers: [.option, .shift])

                Divider()

                Menu("32 位有符号") {
                    Button(appState.menuLabel(for: .int32)) {
                        appState.setDisplayFormat(.int32)
                    }
                }

                Menu("32 位无符号") {
                    Button(appState.menuLabel(for: .uint32)) {
                        appState.setDisplayFormat(.uint32)
                    }
                }

                Menu("64 位有符号") {
                    Button(appState.menuLabel(for: .int64)) {
                        appState.setDisplayFormat(.int64)
                    }
                }

                Menu("64 位无符号") {
                    Button(appState.menuLabel(for: .uint64)) {
                        appState.setDisplayFormat(.uint64)
                    }
                }

                Menu("32 位浮点") {
                    Button(appState.menuLabel(for: .float32BE)) {
                        appState.setDisplayFormat(.float32BE)
                    }
                    Button(appState.menuLabel(for: .float32LE)) {
                        appState.setDisplayFormat(.float32LE)
                    }
                }

                Menu("64 位双精度") {
                    Button(appState.menuLabel(for: .double64BE)) {
                        appState.setDisplayFormat(.double64BE)
                    }
                    Button(appState.menuLabel(for: .double64LE)) {
                        appState.setDisplayFormat(.double64LE)
                    }
                }

                Divider()

                Button(appState.menuLabel(for: .plcBase1)) {
                    appState.setAddressBase(.plcBase1)
                }
                Button(appState.menuLabel(for: .protocolBase0)) {
                    appState.setAddressBase(.protocolBase0)
                }

                Divider()

                Menu("列数") {
                    ForEach(1...4, id: \.self) { count in
                        Button(appState.menuLabel(forColumnCount: count)) {
                            appState.setColumnCount(count)
                        }
                    }
                }

                Divider()

                Button("通信设置...") {
                    appState.showConnectionSetup = true
                }
            }
            
            CommandMenu("设置") {
                Button("从站定义...") {
                    appState.openSelectedSlaveDefinition()
                }
                Button("批量粘贴数值...") {
                    appState.prepareBulkPaste()
                }
            }
            CommandMenu("视图") {
                Button("通信日志") {
                    appState.showTrafficLogger = true
                }
            }
        }
    }
}

final class ModbusSlaveAppDelegate: NSObject, NSApplicationDelegate {
    weak var appState: AppState?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let appState else {
            return .terminateNow
        }

        return appState.confirmTermination() ? .terminateNow : .terminateCancel
    }
}

struct LogEntry: Identifiable {
    let id = UUID()
    let timestamp = Date()
    let direction: Direction
    let data: Data
    
    enum Direction: String {
        case tx = "发送"
        case rx = "接收"
    }
    
    var hexString: String {
        data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
    
    var timeString: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter.string(from: timestamp)
    }
}

class AppState: ObservableObject {
    @Published var slaves: [ModbusSlaveModel] = [ModbusSlaveModel()]
    @Published var selectedSlaveID: UUID?
    @Published var showConnectionSetup = false
    @Published var showSlaveDefinition = false
    @Published var showTrafficLogger = false
    @Published var showBulkPasteEditor = false
    @Published var connectionMode: ConnectionMode = .tcp {
        didSet { updateConnectionInfo() }
    }
    @Published var tcpPort: Int = 502 {
        didSet { updateConnectionInfo() }
    }
    @Published var serialConfig = SerialConfig() {
        didSet { updateConnectionInfo() }
    }
    @Published var availableSerialPorts: [String] = []
    @Published var isConnectionRunning = false
    @Published var statusText = "如需帮助，请按 F1。"
    @Published var connectionInfo = "[任意 IP 地址]: 502"
    @Published var logs: [LogEntry] = []
    @Published var currentProjectURL: URL?
    @Published var bulkPasteText = ""
    @Published var bulkPasteStartIndex = 0
    @Published private(set) var isProjectDirty = false
    
    private var tcpServer: ModbusTCPServer?
    private var rtuServer: ModbusRTUServer?
    private var appStateCancellables = Set<AnyCancellable>()
    private var slaveCancellables: [UUID: AnyCancellable] = [:]
    private var lastSavedProjectData: Data?
    private var isRestoringProjectState = false
    private var isDirtyStateUpdateScheduled = false
    private var isConnectionInfoUpdateScheduled = false

    var selectedSlave: ModbusSlaveModel? {
        guard let selectedSlaveID else { return nil }
        return slaves.first(where: { $0.id == selectedSlaveID })
    }

    init() {
        selectedSlaveID = slaves.first?.id
        slaves.first?.ensureSelection()
        refreshAvailableSerialPorts()
        updateConnectionInfo()
        setupDirtyTracking()
        markProjectAsSavedBaseline()
    }
    
    func addLog(direction: LogEntry.Direction, data: Data) {
        DispatchQueue.main.async {
            self.logs.append(LogEntry(direction: direction, data: data))
            if self.logs.count > 1000 { // 限制日志数量
                self.logs.removeFirst()
            }
        }
    }

    func newProject() {
        guard confirmLossyAction(title: "新建项目", message: "创建新项目前，是否先保存当前修改？") else {
            return
        }

        createNewProject()
    }

    private func createNewProject() {
        disconnect()
        isRestoringProjectState = true
        slaves = [ModbusSlaveModel()]
        selectedSlaveID = slaves.first?.id
        showConnectionSetup = false
        showSlaveDefinition = false
        showTrafficLogger = false
        connectionMode = .tcp
        tcpPort = 502
        serialConfig = SerialConfig()
        logs.removeAll()
        currentProjectURL = nil
        refreshAvailableSerialPorts()
        updateConnectionInfo()
        bindSlaveObservers()
        isRestoringProjectState = false
        ensureSelectionForSelectedSlave()
        markProjectAsSavedBaseline()
        statusText = "已创建新项目。"
    }

    func addSlave() {
        let nextID = (slaves.map(\.slaveID).max() ?? 0) &+ 1
        let newSlave = ModbusSlaveModel(slaveID: nextID == 0 ? 1 : nextID)
        newSlave.ensureSelection()
        slaves.append(newSlave)
        selectedSlaveID = newSlave.id
        showSlaveDefinition = true
        statusText = "已添加从站 \(newSlave.slaveID)。"
    }

    func removeSelectedSlave() {
        guard let selectedSlaveID,
              let index = slaves.firstIndex(where: { $0.id == selectedSlaveID }) else {
            statusText = "请先选择一个从站。"
            return
        }

        let removedSlaveID = slaves[index].slaveID
        slaves.remove(at: index)

        if let firstSlave = slaves.first {
            self.selectedSlaveID = firstSlave.id
        } else {
            self.selectedSlaveID = nil
        }

        ensureSelectionForSelectedSlave()
        statusText = "已删除从站 \(removedSlaveID)。"
    }

    func openSelectedSlaveDefinition() {
        guard selectedSlaveID != nil else {
            statusText = "请先选择一个从站。"
            return
        }

        showSlaveDefinition = true
    }

    func prepareBulkPaste() {
        guard let selectedSlave else {
            statusText = "请先选择一个从站。"
            return
        }

        bulkPasteStartIndex = selectedSlave.selectedRegisterIndex ?? 0
        bulkPasteText = NSPasteboard.general.string(forType: .string) ?? ""
        showBulkPasteEditor = true
    }

    func openProject() {
        guard confirmLossyAction(title: "打开项目", message: "打开其他项目前，是否先保存当前修改？") else {
            return
        }

        let panel = NSOpenPanel()
        panel.title = "打开 Modbus Slave 项目"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedFileTypes = ["mbslave", "json"]

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        do {
            try loadProject(from: url)
        } catch {
            statusText = "打开项目失败：\(error.localizedDescription)"
        }
    }

    @discardableResult
    func saveProject() -> Bool {
        guard let url = currentProjectURL else {
            return saveProjectAs()
        }

        do {
            try writeProject(to: url)
            statusText = "已保存到 \(url.lastPathComponent)。"
            return true
        } catch {
            statusText = "保存项目失败：\(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func saveProjectAs() -> Bool {
        let panel = NSSavePanel()
        panel.title = "保存 Modbus Slave 项目"
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = currentProjectURL?.lastPathComponent ?? "未命名.mbslave"
        panel.allowedFileTypes = ["mbslave"]

        guard panel.runModal() == .OK, var url = panel.url else {
            return false
        }

        if url.pathExtension.isEmpty {
            url.appendPathExtension("mbslave")
        }

        do {
            try writeProject(to: url)
            currentProjectURL = url
            statusText = "已保存到 \(url.lastPathComponent)。"
            return true
        } catch {
            statusText = "保存项目失败：\(error.localizedDescription)"
            return false
        }
    }

    func setDisplayFormat(_ format: ModbusDisplayFormat) {
        guard let selectedSlave else {
            statusText = "请先选择一个从站。"
            return
        }
        selectedSlave.displayFormat = format
        statusText = "显示格式已切换为 \(format.displayName)。"
    }

    func setAddressBase(_ base: ModbusAddressBase) {
        guard let selectedSlave else {
            statusText = "请先选择一个从站。"
            return
        }
        selectedSlave.addressBase = base
        statusText = "地址模式已切换为 \(base.displayName)。"
    }

    func setColumnCount(_ count: Int) {
        guard let selectedSlave else {
            statusText = "请先选择一个从站。"
            return
        }
        selectedSlave.columnCount = min(max(count, 1), 4)
        statusText = "列数已设置为 \(selectedSlave.columnCount)。"
    }

    func applyBulkPaste() {
        guard let selectedSlave else {
            statusText = "请先选择一个从站。"
            return
        }

        let tokens = bulkPasteTokens(from: bulkPasteText)
        guard !tokens.isEmpty else {
            statusText = "没有可粘贴的数值。"
            return
        }

        let result = selectedSlave.applyBulkValues(tokens, startingAt: bulkPasteStartIndex)
        if let failedValue = result.failedValue {
            statusText = "遇到无效数值后已停止：\(failedValue)"
        } else {
            statusText = "已从第 \(bulkPasteStartIndex) 行开始粘贴 \(result.appliedCount) 个数值。"
        }

        if result.appliedCount > 0 {
            selectedSlave.selectCell(at: min(bulkPasteStartIndex, selectedSlave.registers.count - 1), column: .value)
            showBulkPasteEditor = false
        }
    }

    private func bulkPasteTokens(from text: String) -> [String] {
        text
            .components(separatedBy: CharacterSet(charactersIn: ",;\n\r\t "))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func currentProjectSnapshot() -> ModbusProjectSnapshot {
        let selectedIndex = selectedSlaveID.flatMap { selectedID in
            slaves.firstIndex(where: { $0.id == selectedID })
        }

        return ModbusProjectSnapshot(
            connectionMode: connectionMode.rawValue,
            tcpPort: tcpPort,
            serialConfig: SerialConfigSnapshot(
                portName: serialConfig.portName,
                baudRate: serialConfig.baudRate,
                dataBits: serialConfig.dataBits,
                stopBits: serialConfig.stopBits,
                parity: serialConfig.parity
            ),
            selectedSlaveIndex: selectedIndex,
            slaves: slaves.map { slave in
                ModbusSlaveSnapshot(
                    slaveID: slave.slaveID,
                    function: slave.function,
                    startAddress: slave.startAddress,
                    quantity: slave.quantity,
                    displayFormat: slave.displayFormat,
                    addressBase: slave.addressBase,
                    columnCount: slave.columnCount,
                    columnWidths: ModbusColumnWidthsSnapshot(
                        address: Double(slave.addressColumnWidth),
                        name: Double(slave.nameColumnWidth),
                        value: Double(slave.valueColumnWidth)
                    ),
                    registers: slave.registers.map {
                        ModbusRegisterSnapshot(address: $0.address, value: $0.value, name: $0.name)
                    }
                )
            }
        )
    }

    private func writeProject(to url: URL) throws {
        let snapshot = currentProjectSnapshot()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        try data.write(to: url, options: .atomic)
        currentProjectURL = url
        lastSavedProjectData = data
        updateDirtyState()
    }

    private func loadProject(from url: URL) throws {
        disconnect()
        isRestoringProjectState = true
        defer {
            isRestoringProjectState = false
        }

        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        let snapshot = try decoder.decode(ModbusProjectSnapshot.self, from: data)

        let restoredSlaves = snapshot.slaves.map { slaveSnapshot in
            let slave = ModbusSlaveModel(
                slaveID: slaveSnapshot.slaveID,
                function: slaveSnapshot.function,
                quantity: max(slaveSnapshot.quantity, slaveSnapshot.registers.count)
            )
            slave.startAddress = slaveSnapshot.startAddress
            slave.displayFormat = slaveSnapshot.displayFormat
            slave.addressBase = slaveSnapshot.addressBase
            slave.columnCount = min(max(slaveSnapshot.columnCount, 1), 4)
            if let columnWidths = slaveSnapshot.columnWidths {
                slave.setAddressColumnWidth(CGFloat(columnWidths.address))
                slave.setNameColumnWidth(CGFloat(columnWidths.name))
                slave.setValueColumnWidth(CGFloat(columnWidths.value))
            }
            slave.updateRegisters()

            let registerLookup = Dictionary(uniqueKeysWithValues: slaveSnapshot.registers.map { ($0.address, $0) })
            slave.registers = slave.registers.map { register in
                guard let saved = registerLookup[register.address] else { return register }
                return ModbusRegister(address: register.address, value: saved.value, name: saved.name)
            }

            return slave
        }

        slaves = restoredSlaves.isEmpty ? [ModbusSlaveModel()] : restoredSlaves
        let selectedIndex = snapshot.selectedSlaveIndex ?? 0
        if slaves.indices.contains(selectedIndex) {
            selectedSlaveID = slaves[selectedIndex].id
        } else {
            selectedSlaveID = slaves.first?.id
        }

        connectionMode = ConnectionMode(rawValue: snapshot.connectionMode) ?? .tcp
        tcpPort = snapshot.tcpPort
        serialConfig = SerialConfig(
            portName: snapshot.serialConfig.portName,
            baudRate: snapshot.serialConfig.baudRate,
            dataBits: snapshot.serialConfig.dataBits,
            stopBits: snapshot.serialConfig.stopBits,
            parity: snapshot.serialConfig.parity
        )
        logs.removeAll()
        currentProjectURL = url
        refreshAvailableSerialPorts()
        updateConnectionInfo()
        bindSlaveObservers()
        ensureSelectionForSelectedSlave()
        lastSavedProjectData = data
        updateDirtyState()
        statusText = "已打开项目 \(url.lastPathComponent)。"
    }

    func menuLabel(for format: ModbusDisplayFormat) -> String {
        let prefix = selectedSlave?.displayFormat == format ? "✓ " : ""
        return prefix + format.displayName
    }

    func menuLabel(for base: ModbusAddressBase) -> String {
        let prefix = selectedSlave?.addressBase == base ? "✓ " : ""
        return prefix + base.displayName
    }

    func menuLabel(forColumnCount count: Int) -> String {
        let prefix = selectedSlave?.columnCount == count ? "✓ " : ""
        return prefix + "\(count) 列"
    }

    func refreshAvailableSerialPorts() {
        let ports = NativeSerialPort.availablePortPaths()
        availableSerialPorts = ports

        if ports.contains(serialConfig.portName) {
            return
        }

        if let preferredPort = ports.first(where: { $0.contains("usb") }) ?? ports.first {
            serialConfig.portName = preferredPort
        } else {
            serialConfig.portName = ""
        }
    }

    func disconnect() {
        tcpServer?.stop()
        rtuServer?.stop()
        tcpServer = nil
        rtuServer = nil
        isConnectionRunning = false
        setSlaveConnectionState(false)
        statusText = "服务已停止。"
        updateConnectionInfo()
    }

    func ensureSelectionForSelectedSlave() {
        selectedSlave?.ensureSelection()
    }

    func focusFirstValueCell() {
        selectedSlave?.ensureSelection(preferredColumn: .value)
    }

    private func setupDirtyTracking() {
        $slaves
            .sink { [weak self] _ in
                self?.bindSlaveObservers()
                self?.updateDirtyState()
            }
            .store(in: &appStateCancellables)

        Publishers.MergeMany(
            $selectedSlaveID.map { _ in }.eraseToAnyPublisher(),
            $connectionMode.map { _ in }.eraseToAnyPublisher(),
            $tcpPort.map { _ in }.eraseToAnyPublisher(),
            $serialConfig.map { _ in }.eraseToAnyPublisher()
        )
        .sink { [weak self] _ in
            self?.updateDirtyState()
        }
        .store(in: &appStateCancellables)
    }

    private func bindSlaveObservers() {
        slaveCancellables.removeAll()

        for slave in slaves {
            slaveCancellables[slave.id] = slave.objectWillChange
                .sink { [weak self] _ in
                    self?.updateDirtyState()
                }
        }
    }

    private func currentProjectData() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(currentProjectSnapshot())
    }

    private func markProjectAsSavedBaseline() {
        lastSavedProjectData = currentProjectData()
        updateDirtyState()
    }

    private func updateDirtyState() {
        guard !isRestoringProjectState else { return }
        guard !isDirtyStateUpdateScheduled else { return }

        isDirtyStateUpdateScheduled = true
        DispatchQueue.main.async {
            self.isDirtyStateUpdateScheduled = false
            guard !self.isRestoringProjectState else { return }

            self.isProjectDirty = self.currentProjectData() != self.lastSavedProjectData
            self.updateWindowEditedState()
        }
    }

    private func updateWindowEditedState() {
        DispatchQueue.main.async {
            for window in NSApp.windows {
                window.isDocumentEdited = self.isProjectDirty
            }
        }
    }

    private func confirmLossyAction(title: String, message: String) -> Bool {
        guard isProjectDirty else {
            return true
        }

        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "不保存")
        alert.addButton(withTitle: "取消")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return saveProject()
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    func confirmTermination() -> Bool {
        confirmLossyAction(title: "退出 Modbus Slave", message: "退出前，是否先保存当前修改？")
    }
    
    func toggleConnect() {
        if isConnectionRunning {
            disconnect()
            return
        }

        switch connectionMode {
        case .tcp:
            startTCP()
        case .rtu:
            startRTU()
        }
    }

    private func startTCP() {
        guard (1...65535).contains(tcpPort), let port = UInt16(exactly: tcpPort) else {
            statusText = "TCP 端口无效。"
            return
        }

        disconnect()

        let server = ModbusTCPServer(port: port, slaveProvider: self)
        tcpServer = server
        statusText = "正在启动 Modbus TCP 服务..."
        updateConnectionInfo()
        server.start()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if self.tcpServer?.isRunning == true {
                self.isConnectionRunning = true
                self.setSlaveConnectionState(true)
                self.statusText = "服务已监听端口 \(port)。"
            } else {
                self.isConnectionRunning = false
                self.setSlaveConnectionState(false)
                self.statusText = "启动 Modbus TCP 服务失败。"
            }
        }
    }

    private func startRTU() {
        refreshAvailableSerialPorts()

        guard !serialConfig.portName.isEmpty else {
            statusText = "尚未选择串口。"
            return
        }

        disconnect()

        let server = ModbusRTUServer(config: serialConfig, slaveProvider: self)
        rtuServer = server
        statusText = "正在打开串口 \(serialConfig.portName)..."
        updateConnectionInfo()
        server.start()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            if self.rtuServer?.isRunning == true {
                self.isConnectionRunning = true
                self.setSlaveConnectionState(true)
                self.statusText = "RTU 服务已监听 \(self.serialConfig.portName)，波特率 \(self.serialConfig.baudRate)"
            } else {
                self.isConnectionRunning = false
                self.setSlaveConnectionState(false)
                self.statusText = "打开串口 \(self.serialConfig.portName) 失败。"
            }
        }
    }

    private func setSlaveConnectionState(_ isConnected: Bool) {
        for slave in slaves {
            slave.isConnected = isConnected
        }
    }

    private func updateConnectionInfo() {
        guard !isConnectionInfoUpdateScheduled else { return }

        isConnectionInfoUpdateScheduled = true
        DispatchQueue.main.async {
            self.isConnectionInfoUpdateScheduled = false

            switch self.connectionMode {
            case .tcp:
                self.connectionInfo = "[任意 IP 地址]: \(self.tcpPort)"
            case .rtu:
                let portName = self.serialConfig.portName.isEmpty ? "未选择串口" : self.serialConfig.portName
                self.connectionInfo = "\(portName) @ 波特率 \(self.serialConfig.baudRate)"
            }
        }
    }
}

struct MainView: View {
    @EnvironmentObject var appState: AppState
    
    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ToolbarActionButton(title: "新增从站", systemImage: "plus.rectangle.on.rectangle", helpText: "新增一个从站并立即进入定义") {
                        appState.addSlave()
                    }
                    ToolbarActionButton(title: "删除从站", systemImage: "minus.rectangle", helpText: "删除当前选中的从站") {
                        appState.removeSelectedSlave()
                    }
                    .disabled(appState.selectedSlaveID == nil)

                    Divider().frame(height: 24)

                    ToolbarActionButton(title: "打开", systemImage: "folder", helpText: "打开项目文件") {
                        appState.openProject()
                    }
                    ToolbarActionButton(title: "保存", systemImage: "square.and.arrow.down", helpText: "保存当前项目") {
                        appState.saveProject()
                    }

                    Divider().frame(height: 24)

                    ToolbarActionButton(
                        title: appState.isConnectionRunning ? "停止服务" : "启动服务",
                        systemImage: appState.isConnectionRunning ? "stop.circle" : "bolt.fill",
                        tint: appState.isConnectionRunning ? .red : .green,
                        helpText: appState.isConnectionRunning ? "停止当前 TCP/RTU 服务" : "按照当前配置启动 TCP/RTU 服务"
                    ) {
                        appState.toggleConnect()
                    }
                    ToolbarActionButton(title: "连接设置", systemImage: "wrench.and.screwdriver", helpText: "修改 TCP/RTU 连接参数") {
                        appState.showConnectionSetup = true
                    }
                    ToolbarActionButton(title: "从站定义", systemImage: "slider.horizontal.3", helpText: "编辑当前从站的地址、功能码和显示方式") {
                        appState.openSelectedSlaveDefinition()
                    }
                    .disabled(appState.selectedSlaveID == nil)
                    ToolbarActionButton(title: "批量粘贴", systemImage: "doc.on.clipboard", helpText: "从剪贴板批量写入当前从站数值") {
                        appState.prepareBulkPaste()
                    }
                    .disabled(appState.selectedSlaveID == nil)
                    ToolbarActionButton(title: "通信日志", systemImage: "list.bullet.rectangle", helpText: "查看收发报文日志") {
                        appState.showTrafficLogger = true
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .background(Color(NSColor.windowBackgroundColor))
            
            // 主内容区域（MDI 风格在 SwiftUI 中通常用 TabView 或 List+Detail 实现，
            // 这里我们用 NavigationSplitView 模仿，但视觉上更贴近商用版）
            NavigationSplitView {
                List(appState.slaves, selection: $appState.selectedSlaveID) { slave in
                    SidebarSlaveRow(slave: slave, isSelected: appState.selectedSlaveID == slave.id)
                        .tag(slave.id)
                }
                .listStyle(.sidebar)
                .contextMenu(forSelectionType: UUID.self) { _ in
                    Button("添加从站") {
                        appState.addSlave()
                    }
                    Button("删除选中从站") {
                        appState.removeSelectedSlave()
                    }
                    .disabled(appState.selectedSlaveID == nil)
                }
            } detail: {
                if let selectedID = appState.selectedSlaveID,
                   let slave = appState.slaves.first(where: { $0.id == selectedID }) {
                    SlaveWindowView(slave: slave)
                } else {
                    EmptyDetailStateView()
                        .environmentObject(appState)
                }
            }
            
            // 状态栏
            HStack {
                Text(appState.statusText)
                Spacer()
                Divider()
                Text(appState.connectionInfo)
                    .padding(.horizontal, 8)
            }
            .padding(.horizontal, 10)
            .frame(height: 25)
            .background(Color(NSColor.windowBackgroundColor))
            .font(.system(size: 11))
        }
        .sheet(isPresented: $appState.showConnectionSetup) {
            ConnectionSetupView()
                .environmentObject(appState)
        }
        .sheet(isPresented: $appState.showTrafficLogger) {
            TrafficLoggerView()
        }
        .sheet(isPresented: $appState.showSlaveDefinition) {
            if let selectedID = appState.selectedSlaveID,
               let slave = appState.slaves.first(where: { $0.id == selectedID }) {
                SlaveDefinitionView(slave: slave)
            }
        }
        .sheet(isPresented: $appState.showBulkPasteEditor) {
            BulkPasteValuesView()
                .environmentObject(appState)
        }
        .onAppear {
            appState.ensureSelectionForSelectedSlave()
        }
        .onChange(of: appState.selectedSlaveID) { _ in
            appState.ensureSelectionForSelectedSlave()
        }
    }
}

struct ToolbarActionButton: View {
    let title: String
    let systemImage: String
    var tint: Color = .accentColor
    let helpText: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .foregroundColor(.primary)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(NSColor.controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(tint.opacity(0.25), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .help(helpText)
    }
}

struct SidebarSlaveRow: View {
    @ObservedObject var slave: ModbusSlaveModel
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(slave.isConnected ? Color.green : Color.secondary.opacity(0.5))
                    .frame(width: 7, height: 7)
                Text("Mbslave\(slave.slaveID)")
                    .fontWeight(.medium)
                Spacer(minLength: 8)
                Text(String(format: "F%02d", slave.function.rawValue))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Text(slave.functionSummary)
                .font(.caption)
                .foregroundColor(isSelected ? .primary.opacity(0.9) : .secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}

struct EmptyDetailStateView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "square.on.square.dashed")
                .font(.system(size: 34))
                .foregroundColor(.secondary)
            Text("先选择一个从站开始编辑")
                .font(.headline)
            Text("可以先新增从站，或者先打开已有项目。")
                .foregroundColor(.secondary)
            HStack(spacing: 12) {
                Button("新增从站") {
                    appState.addSlave()
                }
                .keyboardShortcut(.defaultAction)

                Button("打开项目") {
                    appState.openProject()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.textBackgroundColor))
    }
}

struct SlaveWindowView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var slave: ModbusSlaveModel
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 内部窗口标题栏
            HStack {
                Text("Mbslave\(slave.slaveID)")
                    .font(.system(size: 12, weight: .bold))
                Spacer()
                StatusBadge(
                    title: slave.isConnected ? "在线" : "未连接",
                    color: slave.isConnected ? .green : .red
                )
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.blue.opacity(0.8))
            .foregroundColor(.white)
            
            // ID 和功能码信息
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    InfoChip(text: "ID \(slave.slaveID)")
                    InfoChip(text: "F\(String(format: "%02d", slave.function.rawValue))")
                    InfoChip(text: slave.registerCountSummary)
                    InfoChip(text: slave.functionSummary)
                }

                HStack(spacing: 8) {
                    Button("从站定义") {
                        appState.openSelectedSlaveDefinition()
                    }
                    Button("批量粘贴") {
                        appState.prepareBulkPaste()
                    }
                    Button("定位首项") {
                        slave.ensureSelection(preferredColumn: .value)
                    }
                }
            }
            .font(.system(size: 13))
            .padding(8)

            SlaveDisplayToolbar(slave: slave)
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            
            RegisterBlocksView(slave: slave)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.white)
        .border(Color.gray, width: 1)
        .padding(8)
        .background(Color.gray) // 模仿商用版的灰色背景
    }
}

struct SlaveDisplayToolbar: View {
    @ObservedObject var slave: ModbusSlaveModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                toolbarControls
                Text(slave.addressingSummary)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    toolbarControls
                    Button("定位首项") {
                        slave.ensureSelection(preferredColumn: .value)
                    }
                    Spacer()
                }
                HStack(spacing: 12) {
                    Text(slave.addressingSummary)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
            }
        }
    }

    private var toolbarControls: some View {
        Group {
            Picker("显示", selection: $slave.displayFormat) {
                ForEach(ModbusDisplayFormat.allCases) { format in
                    Text(format.displayName).tag(format)
                }
            }
            .frame(width: 180)

            Picker("地址", selection: $slave.addressBase) {
                ForEach(ModbusAddressBase.allCases) { base in
                    Text(base.displayName).tag(base)
                }
            }
            .frame(width: 220)

            Picker("列数", selection: $slave.columnCount) {
                ForEach(1...4, id: \.self) { count in
                    Text("\(count) 列").tag(count)
                }
            }
            .frame(width: 120)
        }
    }
}

struct RegisterBlocksView: View {
    @ObservedObject var slave: ModbusSlaveModel

    var body: some View {
        GeometryReader { proxy in
            let groups = Array(slave.groupedRegisterIndices().enumerated()).filter { !$0.element.isEmpty }
            let availableWidth = max(proxy.size.width - 16, slave.blockWidth)
            let gridColumns = [
                GridItem(.adaptive(minimum: slave.blockWidth, maximum: slave.blockWidth), spacing: 16, alignment: .top)
            ]

            ScrollView([.horizontal, .vertical]) {
                LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 16) {
                    ForEach(groups, id: \.offset) { _, indices in
                        RegisterColumnBlock(
                            slave: slave,
                            indices: indices,
                            headerTitle: slave.columnHeaderTitle(for: indices.first ?? 0)
                        )
                    }
                }
                .frame(width: availableWidth, alignment: .topLeading)
                .padding(8)
            }
        }
    }
}

struct RegisterColumnBlock: View {
    @ObservedObject var slave: ModbusSlaveModel
    let indices: [Int]
    let headerTitle: String

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(slave.addressColumnTitle)
                    .fontWeight(.semibold)
                    .frame(width: slave.addressColumnWidth, alignment: .center)
                ColumnResizeHandle(
                    width: Binding(
                        get: { slave.addressColumnWidth },
                        set: { slave.setAddressColumnWidth($0) }
                    ),
                    minWidth: ModbusSlaveModel.minAddressColumnWidth,
                    style: .header
                )
                Text("名称")
                    .fontWeight(.semibold)
                    .frame(width: slave.nameColumnWidth, alignment: .center)
                ColumnResizeHandle(
                    width: Binding(
                        get: { slave.nameColumnWidth },
                        set: { slave.setNameColumnWidth($0) }
                    ),
                    minWidth: ModbusSlaveModel.minNameColumnWidth,
                    style: .header
                )
                Text(headerTitle)
                    .fontWeight(.semibold)
                    .frame(width: slave.valueColumnWidth, alignment: .center)
                ColumnResizeHandle(
                    width: Binding(
                        get: { slave.valueColumnWidth },
                        set: { slave.setValueColumnWidth($0) }
                    ),
                    minWidth: ModbusSlaveModel.minValueColumnWidth,
                    style: .header
                )
            }
            .padding(.horizontal, ModbusSlaveModel.columnHorizontalPadding)
            .frame(height: 32)
            .background(Color(NSColor.controlBackgroundColor))

            Divider()

            ForEach(indices, id: \.self) { index in
                HStack(spacing: 0) {
                    AddressCellView(slave: slave, index: index)
                        .frame(width: slave.addressColumnWidth, alignment: .leading)

                    Rectangle()
                        .fill(GridVisualStyle.rowSeparator)
                        .frame(width: ModbusSlaveModel.columnResizeHandleWidth)

                    RegisterNameEditor(slave: slave, index: index)
                        .frame(width: slave.nameColumnWidth, alignment: .leading)

                    Rectangle()
                        .fill(GridVisualStyle.rowSeparator)
                        .frame(width: ModbusSlaveModel.columnResizeHandleWidth)

                    RegisterValueEditor(slave: slave, index: index)
                        .frame(width: slave.valueColumnWidth, alignment: .trailing)

                    Rectangle()
                        .fill(GridVisualStyle.rowSeparator)
                        .frame(width: ModbusSlaveModel.columnResizeHandleWidth)
                }
                .padding(.horizontal, ModbusSlaveModel.columnHorizontalPadding)
                .frame(height: 32)
                .background(slave.isSelectedRow(index) ? GridVisualStyle.selectedRowFill : Color.clear)
                Divider()
            }
        }
        .frame(width: slave.blockWidth, alignment: .topLeading)
        .background(Color.white)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(Color.gray.opacity(0.5), lineWidth: 1)
        )
    }
}

struct ColumnResizeHandle: View {
    enum Style {
        case header
        case row
    }

    @Binding var width: CGFloat
    let minWidth: CGFloat
    let style: Style

    @State private var dragStartWidth: CGFloat?

    var body: some View {
        Rectangle()
            .fill(style == .header ? GridVisualStyle.headerSeparator : GridVisualStyle.rowSeparator)
            .frame(width: ModbusSlaveModel.columnResizeHandleWidth)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if dragStartWidth == nil {
                            dragStartWidth = width
                        }

                        let baseWidth = dragStartWidth ?? width
                        width = max(minWidth, baseWidth + value.translation.width)
                    }
                    .onEnded { _ in
                        dragStartWidth = nil
                    }
            )
            .overlay(
                Capsule()
                    .fill(style == .header ? GridVisualStyle.headerHandle : GridVisualStyle.rowHandle)
                    .frame(width: 2, height: 18)
            )
    }
}

struct StatusBadge: View {
    let title: String
    let color: Color

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(color.opacity(0.18))
            )
            .foregroundColor(.white)
    }
}

struct InfoChip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(NSColor.controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.gray.opacity(0.18), lineWidth: 1)
            )
    }
}

enum GridVisualStyle {
    static let headerSeparator = Color.gray.opacity(0.32)
    static let headerHandle = Color.gray.opacity(0.72)
    static let rowSeparator = Color.gray.opacity(0.14)
    static let rowHandle = Color.gray.opacity(0.28)
    static let selectedRowFill = Color.gray.opacity(0.08)
    static let selectedCellFill = Color.accentColor.opacity(0.10)
    static let focusedCellFill = Color.accentColor.opacity(0.16)
    static let selectedCellBorder = Color.accentColor.opacity(0.55)
    static let focusedCellBorder = Color.accentColor.opacity(0.7)
    static let invalidCellBorder = Color.red.opacity(0.85)
}

enum GridTextFieldCommand {
    case move(GridNavigationDirection)
    case cancel
}

final class KeyboardNavigableNSTextField: NSTextField {
    var onCommand: ((GridTextFieldCommand) -> Void)?
    var onActivate: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        super.mouseDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let didBecomeFirstResponder = super.becomeFirstResponder()
        if didBecomeFirstResponder {
            onActivate?()
        }
        return didBecomeFirstResponder
    }

    override func keyDown(with event: NSEvent) {
        if let editor = currentEditor() as? NSTextView, editor.hasMarkedText() {
            super.keyDown(with: event)
            return
        }

        switch event.keyCode {
        case 36, 76:
            onCommand?(.move(.down))
        case 48:
            let isShiftPressed = event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.shift)
            onCommand?(.move(isShiftPressed ? .backward : .forward))
        case 125:
            onCommand?(.move(.down))
        case 126:
            onCommand?(.move(.up))
        case 53:
            onCommand?(.cancel)
        default:
            super.keyDown(with: event)
        }
    }
}

struct GridKeyboardTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let alignment: NSTextAlignment
    let isFirstResponder: Bool
    let onFocusChange: (Bool) -> Void
    let onCommand: (GridTextFieldCommand) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> KeyboardNavigableNSTextField {
        let textField = KeyboardNavigableNSTextField(frame: .zero)
        textField.delegate = context.coordinator
        textField.isBordered = false
        textField.isBezeled = false
        textField.backgroundColor = .clear
        textField.focusRingType = .none
        textField.drawsBackground = false
        textField.isEditable = true
        textField.isSelectable = true
        textField.usesSingleLineMode = true
        textField.lineBreakMode = .byTruncatingTail
        textField.font = .systemFont(ofSize: NSFont.systemFontSize)
        textField.placeholderString = placeholder
        textField.alignment = alignment
        textField.stringValue = text
        textField.onCommand = onCommand
        textField.onActivate = {
            context.coordinator.parent.onFocusChange(true)
        }
        return textField
    }

    func updateNSView(_ nsView: KeyboardNavigableNSTextField, context: Context) {
        context.coordinator.parent = self
        nsView.placeholderString = placeholder
        nsView.alignment = alignment
        nsView.onCommand = onCommand
        nsView.onActivate = {
            context.coordinator.parent.onFocusChange(true)
        }

        let isEditing = (nsView.window?.firstResponder == nsView.currentEditor())
        if nsView.stringValue != text && !isEditing {
            nsView.stringValue = text
        }

        if isFirstResponder && !isEditing {
            DispatchQueue.main.async {
                guard context.coordinator.parent.isFirstResponder else { return }
                guard let window = nsView.window else { return }
                let currentResponder = window.firstResponder
                if currentResponder === nsView || currentResponder === nsView.currentEditor() {
                    return
                }
                window.makeFirstResponder(nsView)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: GridKeyboardTextField

        init(parent: GridKeyboardTextField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            parent.onFocusChange(true)
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let textField = obj.object as? NSTextField else { return }
            let value = textField.stringValue
            DispatchQueue.main.async {
                self.parent.text = value
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard let textField = obj.object as? NSTextField else { return }
            let value = textField.stringValue
            DispatchQueue.main.async {
                self.parent.text = value
                self.parent.onFocusChange(false)
            }
        }
    }
}

struct AddressCellView: View {
    @ObservedObject var slave: ModbusSlaveModel
    let index: Int

    var body: some View {
        Text(slave.visibleAddressLabel(for: index))
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 3)
                    .fill(slave.isSelectedCell(at: index, column: .address) ? GridVisualStyle.selectedCellFill : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(slave.isSelectedCell(at: index, column: .address) ? GridVisualStyle.selectedCellBorder : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                slave.selectCell(at: index, column: .address)
            }
    }
}

struct RegisterNameEditor: View {
    @ObservedObject var slave: ModbusSlaveModel
    let index: Int
    @State private var text = ""
    @State private var isFocused = false

    var body: some View {
        GridKeyboardTextField(
            text: $text,
            placeholder: "名称",
            alignment: .left,
            isFirstResponder: slave.isSelectedCell(at: index, column: .name),
            onFocusChange: handleFocusChange,
            onCommand: handleCommand
        )
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 3)
                .fill(
                    isFocused
                    ? GridVisualStyle.focusedCellFill
                    : (slave.isSelectedCell(at: index, column: .name) ? GridVisualStyle.selectedCellFill : Color.clear)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 3)
                .stroke(
                    isFocused
                    ? GridVisualStyle.focusedCellBorder
                    : (slave.isSelectedCell(at: index, column: .name) ? GridVisualStyle.selectedCellBorder : Color.clear),
                    lineWidth: 1
                )
        )
        .onTapGesture {
            slave.selectCell(at: index, column: .name)
        }
        .onAppear(perform: syncFromModel)
        .onChange(of: slave.registers[index].name) { _ in
            if !isFocused { syncFromModel() }
        }
    }

    private func handleFocusChange(_ focused: Bool) {
        isFocused = focused
        if focused {
            slave.selectCell(at: index, column: .name)
            return
        }
        commit()
    }

    private func handleCommand(_ command: GridTextFieldCommand) {
        switch command {
        case .move(let direction):
            commit()
            _ = slave.navigateSelection(from: index, column: .name, direction: direction)
        case .cancel:
            syncFromModel()
        }
    }

    private func syncFromModel() {
        text = slave.registers[index].name
    }

    private func commit() {
        guard slave.registers.indices.contains(index) else { return }
        if slave.registers[index].name != text {
            slave.registers[index].name = text
        }
        syncFromModel()
    }
}

struct RegisterValueEditor: View {
    @ObservedObject var slave: ModbusSlaveModel
    let index: Int

    @State private var text = ""
    @State private var isFocused = false
    @State private var hasValidationError = false

    var body: some View {
        GridKeyboardTextField(
            text: $text,
            placeholder: "输入数值",
            alignment: .right,
            isFirstResponder: slave.isSelectedCell(at: index, column: .value),
            onFocusChange: handleFocusChange,
            onCommand: handleCommand
        )
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            .background(
                RoundedRectangle(cornerRadius: 3)
                    .fill(
                        isFocused
                        ? GridVisualStyle.focusedCellFill
                        : (slave.isSelectedCell(at: index, column: .value) ? GridVisualStyle.selectedCellFill : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(
                        hasValidationError
                        ? GridVisualStyle.invalidCellBorder
                        : (isFocused
                        ? GridVisualStyle.focusedCellBorder
                        : (slave.isSelectedCell(at: index, column: .value) ? GridVisualStyle.selectedCellBorder : Color.clear)),
                        lineWidth: 1
                    )
            )
            .onTapGesture {
                slave.selectCell(at: index, column: .value)
            }
            .onAppear(perform: syncFromModel)
            .onChange(of: slave.displayFormat) { _ in
                if !isFocused { syncFromModel() }
            }
            .onChange(of: slave.addressBase) { _ in
                if !isFocused { syncFromModel() }
            }
            .onChange(of: slave.columnCount) { _ in
                if !isFocused { syncFromModel() }
            }
            .onChange(of: slave.displayString(for: index)) { _ in
                if !isFocused { syncFromModel() }
            }
            .onChange(of: text) { _ in
                if isFocused {
                    hasValidationError = false
                }
            }
    }

    private func syncFromModel() {
        text = slave.displayString(for: index)
        hasValidationError = false
    }

    private func handleFocusChange(_ focused: Bool) {
        isFocused = focused
        if focused {
            slave.selectCell(at: index, column: .value)
            return
        }
        _ = commit()
    }

    private func handleCommand(_ command: GridTextFieldCommand) {
        switch command {
        case .move(let direction):
            guard commit() else { return }
            _ = slave.navigateSelection(from: index, column: .value, direction: direction)
        case .cancel:
            syncFromModel()
        }
    }

    @discardableResult
    private func commit() -> Bool {
        if !slave.updateValue(at: index, from: text) {
            hasValidationError = true
            syncFromModel()
            return false
        }
        hasValidationError = false
        syncFromModel()
        return true
    }
}

struct ConnectionSetupView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss
    
    var body: some View {
        VStack(spacing: 20) {
            Text("连接设置").font(.headline)
            
            Form {
                Picker("连接方式：", selection: $appState.connectionMode) {
                    ForEach(ConnectionMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                
                if appState.connectionMode == .tcp {
                    Section("TCP/IP 服务") {
                        TextField(
                            "端口",
                            value: Binding(
                                get: { appState.tcpPort },
                                set: { appState.tcpPort = $0 }
                            ),
                            format: .number
                        )
                    }
                } else {
                    Section("串口") {
                        HStack {
                            if appState.availableSerialPorts.isEmpty {
                                Text("未发现可用串口")
                                    .foregroundColor(.secondary)
                            } else {
                                Picker(
                                    "端口",
                                    selection: Binding(
                                        get: { appState.serialConfig.portName },
                                        set: {
                                            var config = appState.serialConfig
                                            config.portName = $0
                                            appState.serialConfig = config
                                        }
                                    )
                                ) {
                                    ForEach(appState.availableSerialPorts, id: \.self) { port in
                                        Text(port).tag(port)
                                    }
                                }
                            }

                            Button("刷新") {
                                appState.refreshAvailableSerialPorts()
                            }
                        }

                        TextField(
                            "波特率",
                            value: Binding(
                                get: { appState.serialConfig.baudRate },
                                set: {
                                    var config = appState.serialConfig
                                    config.baudRate = $0
                                    appState.serialConfig = config
                                }
                            ),
                            format: .number
                        )

                        Picker(
                            "数据位",
                            selection: Binding(
                                get: { appState.serialConfig.dataBits },
                                set: {
                                    var config = appState.serialConfig
                                    config.dataBits = $0
                                    appState.serialConfig = config
                                }
                            )
                        ) {
                            Text("7").tag(7)
                            Text("8").tag(8)
                        }

                        Picker(
                            "停止位",
                            selection: Binding(
                                get: { appState.serialConfig.stopBits },
                                set: {
                                    var config = appState.serialConfig
                                    config.stopBits = $0
                                    appState.serialConfig = config
                                }
                            )
                        ) {
                            Text("1").tag(1)
                            Text("2").tag(2)
                        }

                        Picker(
                            "校验位",
                            selection: Binding(
                                get: { appState.serialConfig.parity },
                                set: {
                                    var config = appState.serialConfig
                                    config.parity = $0
                                    appState.serialConfig = config
                                }
                            )
                        ) {
                            Text("无").tag("None")
                            Text("偶校验").tag("Even")
                            Text("奇校验").tag("Odd")
                        }
                    }
                }
            }
            .padding()
            
            HStack {
                Button("确定") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                Button("取消") { dismiss() }
            }
            .padding(.bottom)
        }
        .frame(width: 400)
    }
}

struct SlaveDefinitionView: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var slave: ModbusSlaveModel
    
    var body: some View {
        VStack(spacing: 20) {
            Text("从站定义").font(.headline)
            
            Form {
                TextField("从站 ID：", value: $slave.slaveID, format: .number)
                Picker("功能码：", selection: $slave.function) {
                    ForEach(ModbusFunction.allCases) { fn in
                        Text(fn.description).tag(fn)
                    }
                }
                TextField("起始地址：", value: $slave.startAddress, format: .number)
                TextField("数量：", value: $slave.quantity, format: .number)
                Picker("显示格式：", selection: $slave.displayFormat) {
                    ForEach(ModbusDisplayFormat.allCases) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                Picker("地址模式：", selection: $slave.addressBase) {
                    ForEach(ModbusAddressBase.allCases) { base in
                        Text(base.displayName).tag(base)
                    }
                }
                Picker("列数：", selection: $slave.columnCount) {
                    ForEach(1...4, id: \.self) { count in
                        Text("\(count)").tag(count)
                    }
                }
            }
            .padding()
            
            HStack {
                Button("确定") {
                    slave.updateRegisters()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                Button("取消") { dismiss() }
            }
            .padding(.bottom)
        }
        .frame(width: 400)
    }
}

struct TrafficLoggerView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss
    
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("通信日志")
                    .font(.headline)
                Spacer()
                Button("清空") {
                    appState.logs.removeAll()
                }
                Button("关闭") {
                    dismiss()
                }
            }
            .padding()
            .background(Color(NSColor.windowBackgroundColor))
            
            List(appState.logs) { log in
                HStack {
                    Text(log.timeString)
                        .font(.system(.body, design: .monospaced))
                        .foregroundColor(.secondary)
                        .frame(width: 100, alignment: .leading)
                    
                    Text(log.direction.rawValue)
                        .fontWeight(.bold)
                        .foregroundColor(log.direction == .rx ? .blue : .green)
                        .frame(width: 30)
                    
                    Text(log.hexString)
                        .font(.system(.body, design: .monospaced))
                }
            }
        }
        .frame(width: 600, height: 400)
    }
}

struct BulkPasteValuesView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("批量粘贴数值")
                .font(.headline)

            Text("支持粘贴以逗号、空格、Tab 或换行分隔的多个数值，系统会按当前显示格式进行解析。")
                .font(.caption)
                .foregroundColor(.secondary)

            TextField(
                "起始行",
                value: Binding(
                    get: { appState.bulkPasteStartIndex },
                    set: { appState.bulkPasteStartIndex = max(0, $0) }
                ),
                format: .number
            )

            TextEditor(text: $appState.bulkPasteText)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 220)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.gray.opacity(0.25), lineWidth: 1)
                )

            HStack {
                Button("粘贴") {
                    appState.applyBulkPaste()
                    if !appState.showBulkPasteEditor {
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)

                Button("取消") {
                    dismiss()
                }
            }
        }
        .padding(20)
        .frame(width: 560, height: 380)
    }
}
