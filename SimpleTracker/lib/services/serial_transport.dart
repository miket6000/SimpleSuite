import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_libserialport/flutter_libserialport.dart'
    if (dart.library.html) 'unsupported_stub.dart';
import 'package:usb_serial/usb_serial.dart';

/// Device information for a detected serial port.
class SerialDeviceInfo {
  final String portName;
  final String? productName;
  final String? manufacturerName;
  final int? vendorId;
  final int? productId;
  final String? serialNumber;

  SerialDeviceInfo({
    required this.portName,
    this.productName,
    this.manufacturerName,
    this.vendorId,
    this.productId,
    this.serialNumber,
  });

  /// True if this is a SimpleTracker device
  /// (VID=0xcafe, PID=0x4000, or product name contains "SimpleTracker").
  bool get isSimpleTracker {
    if (vendorId == 0xcafe && productId == 0x4000) {
      return true;
    }
    return productName?.toLowerCase().contains('simpletracker') ?? false;
  }

  @override
  String toString() =>
      '$portName (${productName ?? manufacturerName ?? 'Unknown'})';
}

/// Cross-platform serial service facade.
///
/// Implementations deliver RAW bytes (pre-framing — the V2 protocol is
/// binary; framing happens in V2FrameCodec, never here). Implementations
/// MUST assert DTR/RTS after open: the firmware gates transmission on
/// `tud_cdc_n_connected()`, which is DTR-driven.
///
/// Port of SimpleTrackerJava `core/.../platform/SerialTransport.java`.
abstract interface class SerialTransport {
  /// Refresh and return the list of available serial ports.
  Future<List<String>> listPorts();

  /// Detailed device info for a port, or null if unavailable.
  Future<SerialDeviceInfo?> getDeviceInfo(String portName);

  /// Device info for all ports filtered to SimpleTracker devices.
  Future<List<SerialDeviceInfo>> getSimpleTrackerDevices();

  bool get isOpen;

  /// Clear any buffered input (and internal buffer state).
  Future<void> flushInputBuffer();

  /// Open; returns false if the port cannot be opened.
  Future<bool> openPort(String portName, int baudRate);

  Future<void> closePort();

  /// Send raw bytes (binary V2 frames — no encoding).
  void send(List<int> data);

  /// Invoked with raw received bytes.
  void onDataReceived(void Function(List<int> data) listener);

  /// Invoked when the transport hits a read/send error.
  void onError(void Function(Object error) listener);

  /// Invoked when the input stream is closed unexpectedly (fired at most
  /// once per open — see the disconnect latch in the implementations).
  void onDone(void Function() listener);

  /// Dispose all resources.
  Future<void> dispose();
}

/// Platform-selected byte-raw serial transport
/// (desktop: flutter_libserialport; Android: usb_serial).
class PlatformSerialTransport implements SerialTransport {
  late final SerialTransport _impl;

  PlatformSerialTransport() {
    if (Platform.isAndroid) {
      _impl = _AndroidSerialImpl();
    } else {
      _impl = _DesktopSerialImpl();
    }
  }

  @override
  Future<List<String>> listPorts() => _impl.listPorts();

  @override
  Future<SerialDeviceInfo?> getDeviceInfo(String portName) =>
      _impl.getDeviceInfo(portName);

  @override
  Future<List<SerialDeviceInfo>> getSimpleTrackerDevices() =>
      _impl.getSimpleTrackerDevices();

  @override
  bool get isOpen => _impl.isOpen;

  @override
  Future<void> flushInputBuffer() => _impl.flushInputBuffer();

  @override
  Future<bool> openPort(String portName, int baudRate) =>
      _impl.openPort(portName, baudRate);

  @override
  Future<void> closePort() => _impl.closePort();

  @override
  void send(List<int> data) => _impl.send(data);

  @override
  void onDataReceived(void Function(List<int> data) listener) =>
      _impl.onDataReceived(listener);

  @override
  void onError(void Function(Object error) listener) =>
      _impl.onError(listener);

  @override
  void onDone(void Function() listener) => _impl.onDone(listener);

  @override
  Future<void> dispose() => _impl.dispose();
}

/// Shared plumbing for the platform implementations: listener registry and
/// the PORT_DISCONNECTED once-latch. jSerialComm needed the latch because it
/// keeps firing the disconnect event after the device is gone; the reader
/// streams here behave similarly on some platforms (repeated onDone after
/// an unplug), so the latch is kept for all implementations.
mixin _TransportBase implements SerialTransport {
  void Function(List<int> data)? _dataListener;
  void Function(Object error)? _errorListener;
  void Function()? _doneListener;
  bool _doneFired = false;

  @override
  void onDataReceived(void Function(List<int> data) listener) {
    _dataListener = listener;
  }

  @override
  void onError(void Function(Object error) listener) {
    _errorListener = listener;
  }

  @override
  void onDone(void Function() listener) {
    _doneListener = listener;
  }

  /// Deliver raw bytes to the session.
  void deliverData(List<int> data) => _dataListener?.call(data);

  /// Deliver a read/send error (never the done latch).
  void deliverError(Object error) => _errorListener?.call(error);

  /// Fire onDone at most once per open (the disconnect latch), then tear
  /// down the port.
  void fireDoneOnce() {
    if (_doneFired) return;
    _doneFired = true;
    _doneListener?.call();
  }

  /// Re-arm the latch (call on every successful open).
  void resetDoneLatch() => _doneFired = false;
}

/// Desktop implementation using flutter_libserialport (byte-raw).
class _DesktopSerialImpl with _TransportBase implements SerialTransport {
  SerialPort? _port;
  SerialPortReader? _reader;
  StreamSubscription<Uint8List>? _readerSubscription;

  _DesktopSerialImpl();

  @override
  Future<List<String>> listPorts() async {
    try {
      return SerialPort.availablePorts;
    } catch (e) {
      return <String>[];
    }
  }

  @override
  Future<SerialDeviceInfo?> getDeviceInfo(String portName) async {
    // Read each descriptor field independently: some fields fail with
    // EINVAL on CDC-ACM ports under libserialport (observed on this
    // bench) — a partial device info is still enough for classification.
    String? productName;
    String? manufacturerName;
    int? vendorId;
    int? productId;
    String? serialNumber;
    try {
      final port = SerialPort(portName);
      try {
        String? read(String? Function() f) {
          try {
            return f();
          } catch (_) {
            return null;
          }
        }

        productName = read(() => port.productName);
        manufacturerName = read(() => port.manufacturer);
        serialNumber = read(() => port.serialNumber);
        int? readInt(int? Function() f) {
          try {
            final v = f();
            if (v == null) return null;
            return v < 0 ? null : v;
          } catch (_) {
            return null;
          }
        }

        vendorId = readInt(() => port.vendorId);
        productId = readInt(() => port.productId);
      } finally {
        port.dispose();
      }
      return SerialDeviceInfo(
        portName: portName,
        productName: productName,
        manufacturerName: manufacturerName,
        vendorId: vendorId,
        productId: productId,
        serialNumber: serialNumber,
      );
    } catch (e) {
      debugPrint('Desktop getDeviceInfo error: $e');
      return null;
    }
  }

  @override
  Future<List<SerialDeviceInfo>> getSimpleTrackerDevices() async {
    final ports = await listPorts();
    final devices = <SerialDeviceInfo>[];
    for (final port in ports) {
      final info = await getDeviceInfo(port);
      if (info != null && info.isSimpleTracker) {
        devices.add(info);
      }
    }
    return devices;
  }

  @override
  bool get isOpen => _port?.isOpen ?? false;

  @override
  Future<void> flushInputBuffer() async {
    try {
      if (_port != null) _port!.flush(SerialPortBuffer.input);
    } catch (_) {}
  }

  @override
  Future<bool> openPort(String portName, int baudRate) async {
    await closePort();
    try {
      // Java's transport resolves arbitrary port paths (by-id symlinks
      // included) via getCommPort — don't require the port to appear in
      // the enumeration list.
      _port = SerialPort(portName);

      final config = SerialPortConfig()
        ..baudRate = baudRate
        ..bits = 8
        ..stopBits = 1
        ..parity = SerialPortParity.none
        ..setFlowControl(SerialPortFlowControl.none)
        // The firmware gates TX on tud_cdc_n_connected() (DTR-driven);
        // assert DTR and RTS explicitly, like the Java reference.
        ..dtr = SerialPortDtr.on
        ..rts = SerialPortRts.on;

      if (!_port!.openReadWrite()) {
        _port = null;
        return false;
      }

      try {
        _port!.config = config;
      } catch (error) {
        // A failed DTR/RTS assert leaves the port open but the firmware
        // silent (TX is DTR-gated) — surface it via the transport error
        // channel (Serial view + log file) instead of swallowing it.
        deliverError(error);
      }

      resetDoneLatch();
      _reader = SerialPortReader(_port!);
      _readerSubscription = _reader!.stream.listen((Uint8List data) {
        // raw bytes — no decoding; framing is V2FrameCodec's job
        deliverData(data);
      }, onError: (err) {
        // a dead reader after unplug surfaces as an error on some
        // platforms — treat the first one as the disconnect latch
        fireDoneOnce();
        deliverError(err ?? StateError('Unknown read error'));
      }, onDone: () {
        fireDoneOnce();
      });

      return true;
    } catch (e) {
      debugPrint('Desktop openPort error: $e');
      return false;
    }
  }

  @override
  Future<void> closePort() async {
    try {
      await _readerSubscription?.cancel();
    } catch (_) {}
    _readerSubscription = null;
    try {
      _reader?.close();
    } catch (_) {}
    try {
      _port?.close();
    } catch (_) {}
    try {
      _port?.dispose();
    } catch (_) {}
    _reader = null;
    _port = null;
  }

  @override
  void send(List<int> data) {
    try {
      final port = _port;
      if (port != null && port.isOpen) {
        port.write(Uint8List.fromList(data));
      } else {
        deliverError(StateError('Port not open'));
      }
    } catch (e) {
      deliverError(e);
    }
  }

  @override
  Future<void> dispose() async => closePort();
}

/// Android implementation using usb_serial ^0.6.0 (byte-raw).
class _AndroidSerialImpl with _TransportBase implements SerialTransport {
  UsbPort? _port;
  StreamSubscription<dynamic>? _inputSub;
  bool _isOpen = false;

  _AndroidSerialImpl();

  @override
  Future<List<String>> listPorts() async {
    try {
      final devices = await UsbSerial.listDevices();
      return devices.map((d) {
        final name =
            d.productName ?? d.manufacturerName ?? 'device:${d.deviceId}';
        return '${d.deviceId}|$name';
      }).toList();
    } catch (e) {
      debugPrint('Android listPorts error: $e');
      return <String>[];
    }
  }

  @override
  Future<SerialDeviceInfo?> getDeviceInfo(String portName) async {
    try {
      final parts = portName.split('|');
      if (parts.isEmpty) return null;
      final id = int.tryParse(parts[0]);
      if (id == null) return null;

      final devices = await UsbSerial.listDevices();
      final UsbDevice device;
      try {
        device = devices.firstWhere((d) => d.deviceId == id);
      } catch (e) {
        return null;
      }

      return SerialDeviceInfo(
        portName: portName,
        productName: device.productName,
        manufacturerName: device.manufacturerName,
        vendorId: device.vid,
        productId: device.pid,
        serialNumber: null,
      );
    } catch (e) {
      debugPrint('Android getDeviceInfo error: $e');
      return null;
    }
  }

  @override
  Future<List<SerialDeviceInfo>> getSimpleTrackerDevices() async {
    final ports = await listPorts();
    final devices = <SerialDeviceInfo>[];
    for (final port in ports) {
      final info = await getDeviceInfo(port);
      if (info != null && info.isSimpleTracker) {
        devices.add(info);
      }
    }
    return devices;
  }

  @override
  bool get isOpen => _isOpen;

  @override
  Future<void> flushInputBuffer() async {
    try {
      await _inputSub?.cancel();
      _inputSub = null;
      // re-attach the input listener so a re-open of the same port object
      // keeps delivering (usb_serial inputStream is single-subscription)
      _listenInput();
    } catch (_) {}
  }

  void _listenInput() {
    final port = _port;
    final input = port?.inputStream;
    if (port == null || input == null || _inputSub != null) return;
    _inputSub = input.listen((dynamic data) {
      try {
        final bytes = data is Uint8List
            ? data
            : Uint8List.fromList(List<int>.from(data));
        // raw bytes — no decoding; framing is V2FrameCodec's job
        deliverData(bytes);
      } catch (e) {
        debugPrint('Android raw data error: $e');
      }
    }, onError: (e) {
      fireDoneOnce();
      deliverError(e ?? StateError('Unknown input error'));
    }, onDone: () {
      fireDoneOnce();
    });
  }

  @override
  Future<bool> openPort(String portName, int baudRate) async {
    await closePort();
    try {
      final parts = portName.split('|');
      if (parts.isEmpty) return false;
      final id = int.tryParse(parts[0]);
      if (id == null) return false;

      final devices = await UsbSerial.listDevices();
      final UsbDevice device;
      try {
        device = devices.firstWhere((d) => d.deviceId == id);
      } catch (e) {
        return false;
      }

      final port = await device.create();
      if (port == null) return false;
      final opened = await port.open();
      if (!opened) return false;

      // Configure 8-N-1
      try {
        await port.setPortParameters(baudRate, UsbPort.DATABITS_8,
            UsbPort.STOPBITS_1, UsbPort.PARITY_NONE);
      } catch (e) {
        debugPrint('Failed to set port params: $e');
      }

      // The firmware gates TX on tud_cdc_n_connected() (DTR-driven); assert
      // DTR and RTS explicitly after open, like the Java reference.
      try {
        await port.setDTR(true);
        await port.setRTS(true);
      } catch (e) {
        debugPrint('DTR/RTS assert failed: $e');
      }

      _port = port;
      _isOpen = true;
      resetDoneLatch();
      _listenInput();

      return true;
    } catch (e) {
      debugPrint('Android openPort error: $e');
      return false;
    }
  }

  @override
  Future<void> closePort() async {
    try {
      await _inputSub?.cancel();
    } catch (_) {}
    _inputSub = null;
    try {
      await _port?.close();
    } catch (_) {}
    _port = null;
    _isOpen = false;
  }

  @override
  void send(List<int> data) {
    final port = _port;
    if (port != null && _isOpen) {
      // usb_serial write is async — fire and forget (errors surface via the
      // input stream / port scan); Java's send is synchronous but the
      // session contract only requires that bytes leave the host.
      unawaited(port.write(Uint8List.fromList(data)));
    } else {
      deliverError(StateError('Port not open'));
    }
  }

  @override
  Future<void> dispose() async => closePort();
}
