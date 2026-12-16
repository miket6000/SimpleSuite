import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Calls a Flutter VM service extension over the VM service websocket.
/// Usage: `dart vmservice_call.dart <wsUrl> <method>`
void main(List<String> args) async {
  final wsUrl = args[0];
  final method = args[1];
  final socket = await WebSocket.connect(wsUrl);
  final id = 'dump-1';
  // resolve the main isolate first (service extensions are isolate-scoped)
  socket.add(jsonEncode({'jsonrpc': '2.0', 'id': 'vm', 'method': 'getVM'}));
  String? isolateId;
  var stage = 0;
  final done = Completer<void>();
  late final StreamSubscription<dynamic> sub;
  sub = socket.listen((data) {
    try {
      final msg = jsonDecode(data as String) as Map<String, dynamic>;
      if (stage == 0 && msg['id'] == 'vm') {
        final result = msg['result'] as Map<String, dynamic>;
        final isolates = result['isolates'] as List<dynamic>;
        isolateId = (isolates.first as Map<String, dynamic>)['id'] as String;
        stage = 1;
        socket.add(jsonEncode({
          'jsonrpc': '2.0',
          'id': id,
          'method': method,
          'params': <String, dynamic>{'isolateId': isolateId},
        }));
      } else if (stage == 1 && msg['id'] == id) {
        // ignore: avoid_print
        print('RESPONSE: ${msg['result'] ?? msg['error']}');
        sub.cancel();
        socket.close();
        if (!done.isCompleted) done.complete();
      }
    } catch (_) {
      // ignore non-json frames
    }
  }, onDone: () {
    if (!done.isCompleted) done.complete();
  });
  await done.future.timeout(const Duration(seconds: 30), onTimeout: () {
    // ignore: avoid_print
    print('TIMEOUT waiting for response');
  });
  exit(0);
}
