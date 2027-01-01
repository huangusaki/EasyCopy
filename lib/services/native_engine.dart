import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

typedef _Progress = Void Function(UintPtr, UintPtr, Pointer<Void>);

@Native<
  Pointer<Utf8> Function(
    Pointer<Utf8>,
    Pointer<Uint8>,
    UintPtr,
    Pointer<NativeFunction<_Progress>>,
  )
>(symbol: 'easycopy_run')
external Pointer<Utf8> _run(
  Pointer<Utf8> request,
  Pointer<Uint8> bytes,
  int length,
  Pointer<NativeFunction<_Progress>> progress,
);

@Native<Void Function(Pointer<Utf8>)>(symbol: 'easycopy_free')
external void _free(Pointer<Utf8> result);

@Native<Void Function(Pointer<Void>, Bool)>(symbol: 'easycopy_ack')
external void _ack(Pointer<Void> token, bool proceed);

class NativeCancelled implements Exception {
  const NativeCancelled();
}

abstract final class NativeEngine {
  /// Run inside the page parser's isolate. Keep the full document out of JSON.
  static Map<String, Object?> parsePage(
    String html,
    Map<String, Object?> rules,
  ) => _invoke('html', rules, bytes: utf8.encode(html)) as Map<String, Object?>;

  static Future<String?> searchEndpoint(String html) => Isolate.run(
    () =>
        _invoke('html', const {
              'operation': 'searchEndpoint',
            }, bytes: utf8.encode(html))
            as String?,
  );

  static Future<dynamic> archive(
    Map<String, Object?> args, {
    void Function(int, int)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (onProgress == null && isCancelled == null) {
      return _runArchive(args, 0);
    }
    (Object, StackTrace)? failure;
    final callback = NativeCallable<_Progress>.listener((
      int done,
      int total,
      Pointer<Void> token,
    ) {
      try {
        onProgress?.call(done, total);
        if (isCancelled?.call() == true) throw const NativeCancelled();
      } catch (error, stack) {
        failure = (error, stack);
      } finally {
        _ack(token, failure == null);
      }
    });
    try {
      return await _runArchive(args, callback.nativeFunction.address);
    } finally {
      callback.close();
      final stopped = failure;
      if (stopped != null) Error.throwWithStackTrace(stopped.$1, stopped.$2);
    }
  }

  // Keep UI callbacks out of the closure transferred to the worker.
  static Future<dynamic> _runArchive(Map<String, Object?> args, int callback) =>
      Isolate.run(() => _invoke('archive', args, callback: callback));

  /// Only call from a worker isolate. Binary image data never goes through JSON.
  static dynamic _invoke(
    String module,
    Map<String, Object?> args, {
    Uint8List? bytes,
    int callback = 0,
  }) => using((arena) {
    final request = jsonEncode([module, args]).toNativeUtf8(allocator: arena);
    final length = bytes?.length ?? 0;
    final data = length == 0 ? nullptr.cast<Uint8>() : arena<Uint8>(length);
    if (length != 0) data.asTypedList(length).setAll(0, bytes!);
    final result = _run(request, data, length, Pointer.fromAddress(callback));
    try {
      final response = jsonDecode(result.toDartString()) as Map;
      if (response['Err'] case final String error) throw FormatException(error);
      return response['Ok'];
    } finally {
      _free(result);
    }
  });

  // Reuse one worker across chapter downloads. Rust parallelizes file batches.
  static final Future<SendPort> _images = _startImageWorker();

  static Future<SendPort> _startImageWorker() async {
    final ready = ReceivePort();
    await Isolate.spawn(_imageWorker, ready.sendPort, debugName: 'image-check');
    return await ready.first as SendPort;
  }

  static void _imageWorker(SendPort ready) {
    final requests = ReceivePort();
    ready.send(requests.sendPort);
    requests.listen((message) {
      final (args, bytes, reply) =
          message as (Map<String, Object?>, Uint8List?, SendPort);
      try {
        reply.send(_invoke('images', args, bytes: bytes));
      } catch (error) {
        reply.send(error);
      }
    });
  }

  static Future<bool?> checkImage(Uint8List bytes) async =>
      await _validateImages(const {}, bytes) as bool?;

  static Future<List<bool?>> checkFiles(List<String> paths) async {
    final List results = await _validateImages({'paths': paths}, null);
    return results.cast<bool?>();
  }

  static Future<dynamic> _validateImages(
    Map<String, Object?> args,
    Uint8List? bytes,
  ) async {
    final worker = await _images;
    final reply = ReceivePort();
    worker.send((args, bytes, reply.sendPort));
    final result = await reply.first;
    if (result is Exception || result is Error) throw result;
    return result;
  }
}
