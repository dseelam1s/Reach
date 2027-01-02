import 'dart:typed_data';

/// One Bluetooth packet holds 20 to 512 bytes, depending on the two phones, and
/// neither Android nor iOS splits what is longer. So we do.
///
/// A packet of a split message starts with [_mark], then the message's number,
/// the packet's position and the number of packets, two bytes each. Anything
/// that fits is sent as it is: that is JSON, which never starts with [_mark].
const _mark = 1;
const _head = 7;

/// [number] tells messages apart that arrive mixed.
List<Uint8List> splitForBle(Uint8List data, int packetSize, int number) {
  if (data.length <= packetSize) return [data];
  final room = packetSize - _head;
  final count = (data.length / room).ceil();
  if (room <= 0 || count > 0xFFFF) {
    throw ArgumentError('${data.length} bytes do not fit in $packetSize');
  }
  return [
    for (var i = 0; i < count; i++)
      (BytesBuilder(copy: false)
            ..addByte(_mark)
            ..add((ByteData(6)
                  ..setUint16(0, number & 0xFFFF)
                  ..setUint16(2, i)
                  ..setUint16(4, count))
                .buffer
                .asUint8List())
            ..add(Uint8List.sublistView(data, i * room,
                (i + 1) * room > data.length ? data.length : (i + 1) * room)))
          .takeBytes()
  ];
}

/// Puts the packets of each phone together again.
class BlePackets {
  /// Nothing we send is longer. Keeps a stranger from filling the memory.
  static const maxLength = 256 * 1024;

  /// A phone sends one or two messages at a time; older ones lost a packet.
  static const _maxOpen = 4;

  final _open = <String, Map<int, _Parts>>{}; // address -> number -> parts

  /// The whole message once it is there, otherwise null.
  Uint8List? add(String address, Uint8List packet) {
    if (packet.isEmpty || packet[0] != _mark) return packet;
    if (packet.length <= _head) return null;
    final head = ByteData.sublistView(packet, 1, _head);
    final number = head.getUint16(0);
    final index = head.getUint16(2), count = head.getUint16(4);
    if (index >= count) return null;

    final open = _open.putIfAbsent(address, () => {});
    var parts = open[number];
    if (parts == null || parts.count != count) {
      open.remove(number);
      if (open.length >= _maxOpen) open.remove(open.keys.first);
      parts = open[number] = _Parts(count);
    }
    if (parts.got.containsKey(index)) return null;
    parts.got[index] = Uint8List.sublistView(packet, _head);
    parts.length += packet.length - _head;
    if (parts.length > maxLength) {
      open.remove(number);
      return null;
    }
    if (parts.got.length < count) return null;
    open.remove(number);
    final whole = BytesBuilder(copy: false);
    for (var i = 0; i < count; i++) {
      whole.add(parts.got[i]!);
    }
    return whole.takeBytes();
  }

  void forget(String address) => _open.remove(address);
  void clear() => _open.clear();
}

class _Parts {
  _Parts(this.count);
  final int count;
  final got = <int, Uint8List>{};
  int length = 0;
}
