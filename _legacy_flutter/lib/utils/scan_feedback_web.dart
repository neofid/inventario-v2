import 'dart:convert';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:web/web.dart' as web;

/// WAV mono 16 bits generado en memoria: una sucesión de tonos (frecuencia Hz, duración ms; 0 Hz = silencio).
String _wavDataUri(List<(int, int)> tones) {
  const rate = 22050;
  final samples = <int>[];
  for (final (freq, ms) in tones) {
    final n = rate * ms ~/ 1000;
    for (var i = 0; i < n; i++) {
      final fade = math.min(1.0, math.min(i, n - i) / (rate * 0.008)); // sin "clic" al empezar/terminar
      final v = freq == 0 ? 0.0 : math.sin(2 * math.pi * freq * i / rate) * 0.85 * fade;
      samples.add((v * 32767).round());
    }
  }
  final data = ByteData(44 + samples.length * 2);
  void str(int off, String s) {
    for (var i = 0; i < s.length; i++) {
      data.setUint8(off + i, s.codeUnitAt(i));
    }
  }

  str(0, 'RIFF');
  data.setUint32(4, 36 + samples.length * 2, Endian.little);
  str(8, 'WAVE');
  str(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, rate, Endian.little);
  data.setUint32(28, rate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  str(36, 'data');
  data.setUint32(40, samples.length * 2, Endian.little);
  for (var i = 0; i < samples.length; i++) {
    data.setInt16(44 + i * 2, samples[i], Endian.little);
  }
  return 'data:audio/wav;base64,${base64Encode(data.buffer.asUint8List())}';
}

String? _okUri;
String? _errUri;

void play(bool ok) {
  try {
    final src = ok ? (_okUri ??= _wavDataUri([(1250, 70), (0, 25), (1750, 110)])) : (_errUri ??= _wavDataUri([(260, 170), (0, 60), (260, 220)]));
    final audio = web.HTMLAudioElement()..src = src;
    audio.play();
  } catch (_) {}
  try {
    web.window.navigator.vibrate((ok ? 70 : 220).toJS);
  } catch (_) {}
}
