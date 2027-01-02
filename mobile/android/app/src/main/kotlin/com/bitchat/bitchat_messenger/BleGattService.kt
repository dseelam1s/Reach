package com.bitchat.bitchat_messenger

import android.bluetooth.*
import android.bluetooth.le.*
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.ParcelUuid
import android.util.Log
import java.util.UUID

class BleGattService(private val context: Context) {

    companion object {
        private const val TAG = "BleGattService"
        val SERVICE_UUID: UUID = UUID.fromString("6e400001-b5a3-f393-e0a9-e50e24dcca9e")
        val WRITE_CHAR_UUID: UUID = UUID.fromString("6e400002-b5a3-f393-e0a9-e50e24dcca9e")
        val NOTIFY_CHAR_UUID: UUID = UUID.fromString("6e400003-b5a3-f393-e0a9-e50e24dcca9e")
        val CCCD_UUID: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
    }

    private var bluetoothManager: BluetoothManager? = null
    private var gattServer: BluetoothGattServer? = null
    private var advertiser: BluetoothLeAdvertiser? = null
    private var isAdvertising = false
    private val connectedDevices = mutableSetOf<BluetoothDevice>()
    private val listeners = mutableSetOf<BluetoothDevice>() // asked for our messages
    private val packetSizes = mutableMapOf<String, Int>()
    private val outbox = ArrayDeque<Pair<BluetoothDevice, ByteArray>>()
    private var sending: BluetoothDevice? = null
    private val handler = Handler(Looper.getMainLooper())
    private val sendingStuck = Runnable { sent() }
    private var onMessageReceived: ((ByteArray, String) -> Unit)? = null
    private var onDeviceConnected: ((String) -> Unit)? = null
    private var onDeviceDisconnected: ((String) -> Unit)? = null

    fun setCallbacks(
        onMessage: (ByteArray, String) -> Unit,
        onConnected: (String) -> Unit,
        onDisconnected: (String) -> Unit
    ) {
        onMessageReceived = onMessage
        onDeviceConnected = onConnected
        onDeviceDisconnected = onDisconnected
    }

    /** advertise = false: accept and send messages, but don't announce this phone. */
    fun start(advertise: Boolean): Boolean {
        bluetoothManager = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
        val adapter = bluetoothManager?.adapter ?: return false
        if (!adapter.isEnabled) return false

        advertiser = adapter.bluetoothLeAdvertiser ?: return false

        return try {
            startGattServer()
            if (advertise) startAdvertising()
            true
        } catch (e: SecurityException) {
            Log.e(TAG, "Permission denied: ${e.message}")
            false
        }
    }

    private fun startGattServer() {
        gattServer = bluetoothManager?.openGattServer(context, gattServerCallback)

        val service = BluetoothGattService(SERVICE_UUID, BluetoothGattService.SERVICE_TYPE_PRIMARY)

        // Characteristic for receiving messages (write from client)
        val writeChar = BluetoothGattCharacteristic(
            WRITE_CHAR_UUID,
            BluetoothGattCharacteristic.PROPERTY_WRITE or BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE,
            BluetoothGattCharacteristic.PERMISSION_WRITE
        )

        // Characteristic for sending messages (notify to client)
        val notifyChar = BluetoothGattCharacteristic(
            NOTIFY_CHAR_UUID,
            BluetoothGattCharacteristic.PROPERTY_NOTIFY or BluetoothGattCharacteristic.PROPERTY_READ,
            BluetoothGattCharacteristic.PERMISSION_READ
        )
        val cccd = BluetoothGattDescriptor(
            CCCD_UUID,
            BluetoothGattDescriptor.PERMISSION_WRITE or BluetoothGattDescriptor.PERMISSION_READ
        )
        notifyChar.addDescriptor(cccd)

        service.addCharacteristic(writeChar)
        service.addCharacteristic(notifyChar)

        gattServer?.addService(service)
    }

    private fun startAdvertising() {
        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY)
            .setConnectable(true)
            .setTimeout(0)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_HIGH)
            .build()

        val data = AdvertiseData.Builder()
            .setIncludeDeviceName(false)
            .addServiceUuid(ParcelUuid(SERVICE_UUID))
            .build()

        try {
            advertiser?.startAdvertising(settings, data, advertiseCallback)
        } catch (e: SecurityException) {
            Log.e(TAG, "Advertise permission denied: ${e.message}")
        }
    }

    /** What fits in one packet for every phone that listens; 0 if none does. */
    @Synchronized
    fun packetSize(): Int =
        listeners.minOfOrNull { (packetSizes[it.address] ?: 23) - 3 }?.coerceAtMost(512) ?: 0

    /** One packet. Android drops what is sent before the last one has left. */
    @Synchronized
    fun sendToAll(data: ByteArray) {
        for (device in listeners) outbox.add(device to data)
        sendNext()
    }

    @Synchronized
    private fun sendNext() {
        if (sending != null) return
        val (device, data) = outbox.removeFirstOrNull() ?: return
        val notifyChar = gattServer?.getService(SERVICE_UUID)
            ?.getCharacteristic(NOTIFY_CHAR_UUID)
        val started = try {
            notifyChar?.value = data
            notifyChar != null &&
                gattServer?.notifyCharacteristicChanged(device, notifyChar, false) == true
        } catch (e: SecurityException) {
            Log.e(TAG, "Notify permission denied: ${e.message}")
            false
        }
        if (started) {
            sending = device
            handler.postDelayed(sendingStuck, 3000)
        } else {
            handler.post { sendNext() }
        }
    }

    @Synchronized
    private fun sent() {
        handler.removeCallbacks(sendingStuck)
        sending = null
        sendNext()
    }

    @Synchronized
    private fun listen(device: BluetoothDevice, on: Boolean) {
        listeners.remove(device)
        if (on) {
            listeners.add(device)
            return
        }
        outbox.removeAll { it.first == device }
        if (sending == device) sent()
    }

    fun stop() {
        try {
            if (isAdvertising) {
                advertiser?.stopAdvertising(advertiseCallback)
                isAdvertising = false
            }
            gattServer?.close()
            connectedDevices.clear()
            synchronized(this) {
                handler.removeCallbacks(sendingStuck)
                listeners.clear()
                packetSizes.clear()
                outbox.clear()
                sending = null
            }
        } catch (e: SecurityException) {
            Log.e(TAG, "Stop permission denied: ${e.message}")
        }
    }

    fun getConnectedAddresses(): List<String> {
        return connectedDevices.map { it.address }
    }

    private val advertiseCallback = object : AdvertiseCallback() {
        override fun onStartSuccess(settingsInEffect: AdvertiseSettings?) {
            isAdvertising = true
            Log.d(TAG, "BLE advertising started")
        }

        override fun onStartFailure(errorCode: Int) {
            isAdvertising = false
            Log.e(TAG, "BLE advertising failed: $errorCode")
        }
    }

    private val gattServerCallback = object : BluetoothGattServerCallback() {
        override fun onConnectionStateChange(device: BluetoothDevice, status: Int, newState: Int) {
            try {
                if (newState == BluetoothProfile.STATE_CONNECTED) {
                    connectedDevices.add(device)
                    onDeviceConnected?.invoke(device.address)
                } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                    connectedDevices.remove(device)
                    listen(device, false)
                    synchronized(this@BleGattService) { packetSizes.remove(device.address) }
                    onDeviceDisconnected?.invoke(device.address)
                }
            } catch (e: SecurityException) {
                Log.e(TAG, "Connection state permission denied: ${e.message}")
            }
        }

        override fun onCharacteristicWriteRequest(
            device: BluetoothDevice,
            requestId: Int,
            characteristic: BluetoothGattCharacteristic,
            preparedWrite: Boolean,
            responseNeeded: Boolean,
            offset: Int,
            value: ByteArray?
        ) {
            try {
                if (characteristic.uuid == WRITE_CHAR_UUID && value != null) {
                    onMessageReceived?.invoke(value, device.address)
                }
                if (responseNeeded) {
                    gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, null)
                }
            } catch (e: SecurityException) {
                Log.e(TAG, "Write request permission denied: ${e.message}")
            }
        }

        override fun onMtuChanged(device: BluetoothDevice, mtu: Int) {
            synchronized(this@BleGattService) { packetSizes[device.address] = mtu }
        }

        override fun onNotificationSent(device: BluetoothDevice, status: Int) = sent()

        override fun onDescriptorWriteRequest(
            device: BluetoothDevice,
            requestId: Int,
            descriptor: BluetoothGattDescriptor,
            preparedWrite: Boolean,
            responseNeeded: Boolean,
            offset: Int,
            value: ByteArray?
        ) {
            try {
                if (descriptor.uuid == CCCD_UUID && value != null) {
                    listen(device, value.isNotEmpty() && value[0].toInt() != 0)
                }
                if (responseNeeded) {
                    gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, null)
                }
            } catch (e: SecurityException) {
                Log.e(TAG, "Descriptor write permission denied: ${e.message}")
            }
        }
    }
}
