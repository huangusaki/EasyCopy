import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:reader/services/native_engine.dart';

Future<bool> isCompleteImage(Uint8List bytes) async {
  final valid = await NativeEngine.checkImage(bytes);
  return valid ??
      await _platformDecode(ui.ImmutableBuffer.fromUint8List(bytes));
}

/// Bound the work between cancellation checks. The native workers open files
/// directly, including when validating chapters restored from an old manifest.
Stream<List<bool>> validateImageBatches(List<String> paths) async* {
  const batchSize = 8;
  for (int start = 0; start < paths.length; start += batchSize) {
    final batch = paths.sublist(
      start,
      math.min(start + batchSize, paths.length),
    );
    final results = await NativeEngine.checkFiles(batch);
    yield [
      for (int i = 0; i < batch.length; i++)
        results[i] ??
            await _platformDecode(ui.ImmutableBuffer.fromFilePath(batch[i])),
    ];
  }
}

/// AVIF and formats requiring platform-specific codecs.
Future<bool> _platformDecode(Future<ui.ImmutableBuffer> source) async {
  ui.Codec? codec;
  try {
    codec = await ui.instantiateImageCodecFromBuffer(
      await source,
      targetWidth: 1,
      targetHeight: 1,
    );
    final ui.FrameInfo frame = await codec.getNextFrame();
    final bool valid = frame.image.width > 0 && frame.image.height > 0;
    frame.image.dispose();
    return valid;
  } catch (_) {
    return false;
  } finally {
    codec?.dispose();
  }
}
