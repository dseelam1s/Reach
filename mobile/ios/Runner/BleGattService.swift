import CoreBluetooth
import Foundation

/// iOS equivalent of the Android BleGattService.
/// Runs a BLE peripheral (GATT server) that advertises a custom service,
/// accepts writes from connected centrals, and sends notifications.
class BleGattService: NSObject, CBPeripheralManagerDelegate {

    // Must match Android UUIDs exactly for cross-platform mesh
    static let serviceUUID       = CBUUID(string: "6e400001-b5a3-f393-e0a9-e50e24dcca9e")
    static let writeCharUUID     = CBUUID(string: "6e400002-b5a3-f393-e0a9-e50e24dcca9e")
    static let notifyCharUUID    = CBUUID(string: "6e400003-b5a3-f393-e0a9-e50e24dcca9e")

    private var peripheralManager: CBPeripheralManager?
    private var notifyCharacteristic: CBMutableCharacteristic?
    private var subscribedCentrals: [CBCentral] = []
    private var outbox: [Data] = []
    private var isAdvertising = false
    private var pendingStart = false
    private var shouldAdvertise = true
    private var isStarted = false // tracks user intent — lets us auto-recover on app resume

    // Callbacks to Flutter via EventChannel
    var onMessageReceived: ((_ data: [UInt8], _ address: String) -> Void)?
    var onDeviceConnected: ((_ address: String) -> Void)?
    var onDeviceDisconnected: ((_ address: String) -> Void)?

    /// advertise = false: accept and send messages, but don't announce this phone.
    func start(advertise: Bool) -> Bool {
        isStarted = true
        shouldAdvertise = advertise
        if peripheralManager == nil {
            peripheralManager = CBPeripheralManager(delegate: self, queue: nil)
            pendingStart = true
            // Actual setup happens in peripheralManagerDidUpdateState once BT is ready
            return true
        }

        if peripheralManager?.state == .poweredOn {
            setupService()
            return true
        }

        pendingStart = true
        return true
    }

    func stop() {
        isStarted = false
        pendingStart = false
        // Always: isAdvertising is only set once iOS has confirmed the start.
        peripheralManager?.stopAdvertising()
        isAdvertising = false
        peripheralManager?.removeAllServices()
        subscribedCentrals.removeAll()
        outbox.removeAll()
    }

    /// What fits in one packet for every phone that listens; 0 if none does.
    func packetSize() -> Int {
        return min(512, subscribedCentrals.map { $0.maximumUpdateValueLength }.min() ?? 0)
    }

    /// One packet. iOS refuses it while its own queue is full: keep it then.
    func sendToAll(_ data: Data) {
        guard !subscribedCentrals.isEmpty else { return }
        outbox.append(data)
        sendWaiting()
    }

    private func sendWaiting() {
        guard let characteristic = notifyCharacteristic, let pm = peripheralManager else { return }
        while let data = outbox.first,
              pm.updateValue(data, for: characteristic, onSubscribedCentrals: nil) {
            outbox.removeFirst()
        }
    }

    func getConnectedAddresses() -> [String] {
        return subscribedCentrals.map { $0.identifier.uuidString }
    }

    // MARK: - CBPeripheralManagerDelegate

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        if peripheral.state == .poweredOn && (pendingStart || isStarted) {
            // Either initial start or recovery after iOS suspended/killed the app
            pendingStart = false
            subscribedCentrals.removeAll()
            outbox.removeAll()
            setupService()
        }
    }

    func peripheralManager(
        _ peripheral: CBPeripheralManager,
        didAdd service: CBService,
        error: Error?
    ) {
        if let error = error {
            print("[BleGattService] Failed to add service: \(error.localizedDescription)")
            return
        }
        // Not before: a phone that connects at once would find nothing here.
        if isStarted { startAdvertising() }
    }

    func peripheralManagerDidStartAdvertising(
        _ peripheral: CBPeripheralManager,
        error: Error?
    ) {
        if let error = error {
            print("[BleGattService] Advertising failed: \(error.localizedDescription)")
            isAdvertising = false
        } else {
            isAdvertising = true
        }
    }

    // A central subscribed to our notify characteristic
    func peripheralManager(
        _ peripheral: CBPeripheralManager,
        central: CBCentral,
        didSubscribeTo characteristic: CBCharacteristic
    ) {
        if !subscribedCentrals.contains(where: { $0.identifier == central.identifier }) {
            subscribedCentrals.append(central)
            onDeviceConnected?(central.identifier.uuidString)
        }
    }

    // A central unsubscribed
    func peripheralManager(
        _ peripheral: CBPeripheralManager,
        central: CBCentral,
        didUnsubscribeFrom characteristic: CBCharacteristic
    ) {
        subscribedCentrals.removeAll { $0.identifier == central.identifier }
        if subscribedCentrals.isEmpty { outbox.removeAll() }
        onDeviceDisconnected?(central.identifier.uuidString)
    }

    // A central wrote data to our write characteristic
    func peripheralManager(
        _ peripheral: CBPeripheralManager,
        didReceiveWrite requests: [CBATTRequest]
    ) {
        for request in requests {
            if request.characteristic.uuid == BleGattService.writeCharUUID,
               let data = request.value {
                let bytes = [UInt8](data)
                let address = request.central.identifier.uuidString
                onMessageReceived?(bytes, address)
            }
        }
        // Once for all of them, as Apple asks.
        if let first = requests.first {
            peripheral.respond(to: first, withResult: .success)
        }
    }

    // Transmit queue has space again
    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        sendWaiting()
    }

    // MARK: - Private

    private func setupService() {
        // Write characteristic — centrals write messages to us
        let writeChar = CBMutableCharacteristic(
            type: BleGattService.writeCharUUID,
            properties: [.write, .writeWithoutResponse],
            value: nil, // nil = dynamic value
            permissions: [.writeable]
        )

        // Notify characteristic — we push messages to centrals
        let notifyChar = CBMutableCharacteristic(
            type: BleGattService.notifyCharUUID,
            properties: [.notify, .read],
            value: nil,
            permissions: [.readable]
        )
        notifyCharacteristic = notifyChar

        let service = CBMutableService(
            type: BleGattService.serviceUUID,
            primary: true
        )
        service.characteristics = [writeChar, notifyChar]

        peripheralManager?.removeAllServices()
        peripheralManager?.add(service)
    }

    private func startAdvertising() {
        guard shouldAdvertise, let pm = peripheralManager, pm.state == .poweredOn else { return }

        pm.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [BleGattService.serviceUUID],
            CBAdvertisementDataLocalNameKey: "Reach"
        ])
    }
}
