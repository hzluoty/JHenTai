import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

// Only builds that bundle the accelerator opt in. Missing symbols still fall back to Dart.
const _enabled = bool.fromEnvironment('JH_RUST');
final _bindings = _enabled ? _load() : null;

({Pointer<Utf8> Function(int, Pointer<Uint8>, int) run, void Function(Pointer<Utf8>) free})? _load() {
  try {
    final DynamicLibrary library;
    if (Platform.isIOS || Platform.isMacOS) {
      library = DynamicLibrary.executable();
    } else if (Platform.isWindows) {
      library = DynamicLibrary.open('${File(Platform.resolvedExecutable).parent.path}/jhentai_ffi.dll');
    } else if (Platform.isLinux && const bool.fromEnvironment('dart.vm.product')) {
      library = DynamicLibrary.open('${File(Platform.resolvedExecutable).parent.path}/lib/libjhentai_ffi.so');
    } else {
      library = DynamicLibrary.open('libjhentai_ffi.so');
    }
    return (
      run: library.lookupFunction<Pointer<Utf8> Function(Uint32, Pointer<Uint8>, Size), Pointer<Utf8> Function(int, Pointer<Uint8>, int)>('jh_compute_v1'),
      free: library.lookupFunction<Void Function(Pointer<Utf8>), void Function(Pointer<Utf8>)>('jh_free_v1'),
    );
  } on ArgumentError {
    return null;
  }
}

enum NativeOutcome { disabled, unavailable, unsupported, sizeLimit, rejected, panic, invalidResult, native }

enum NativeOp {
  natural(1),
  image(3),
  thumbnails(4),
  counts(6),
  unblocked(8),
  thumbnailList(9);

  const NativeOp(this.code);
  final int code;

  static bool get available => _enabled && _bindings != null;

  // Isolate-local test evidence only. Never retain input, output or exception text.
  static NativeOutcome? _lastOutcome;
  static NativeOutcome? takeOutcome() {
    final outcome = _lastOutcome;
    _lastOutcome = null;
    return outcome;
  }

  static void _record(NativeOutcome outcome) {
    assert(() {
      _lastOutcome = outcome;
      return true;
    }());
  }

  List<T>? select<T>(List<T> items, Object? Function() input) => tryRun(input, (rows) {
        final result = <T>[];
        int previous = -1;
        for (final int index in rows) {
          if (index <= previous) {
            throw const FormatException('Invalid native selection');
          }
          result.add(items[index]);
          previous = index;
        }
        return result;
      });

  // Keep both adapters pure: on rejection the caller replays the original input in Dart.
  T? tryRun<T>(Object? Function() input, T Function(dynamic) decode) {
    if (!_enabled) {
      _record(NativeOutcome.disabled);
      return null;
    }
    final ffi = _bindings;
    if (ffi == null) {
      _record(NativeOutcome.unavailable);
      return null;
    }
    try {
      final payload = input();
      if (payload == null) {
        _record(NativeOutcome.unsupported);
        return null;
      }
      final bytes = payload is Uint8List ? payload : utf8.encode(jsonEncode(payload));
      if (bytes.isEmpty || bytes.length > 64 * 1024 * 1024) {
        _record(NativeOutcome.sizeLimit);
        return null;
      }
      final buffer = malloc<Uint8>(bytes.length);
      try {
        buffer.asTypedList(bytes.length).setAll(0, bytes);
        final output = ffi.run(code, buffer, bytes.length);
        if (output == nullptr) {
          _record(NativeOutcome.rejected);
          return null;
        }
        try {
          final value = jsonDecode(output.toDartString());
          if (value == null) {
            _record(NativeOutcome.panic);
            return null;
          }
          final result = decode(value);
          _record(result == null ? NativeOutcome.unsupported : NativeOutcome.native);
          return result;
        } finally {
          ffi.free(output);
        }
      } finally {
        malloc.free(buffer);
      }
    } catch (_) {
      _record(NativeOutcome.invalidResult);
      return null;
    }
  }
}
