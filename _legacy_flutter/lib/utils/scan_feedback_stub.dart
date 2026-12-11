import 'package:flutter/services.dart';

void play(bool ok) {
  try {
    if (ok) {
      HapticFeedback.mediumImpact();
    } else {
      HapticFeedback.heavyImpact();
    }
    SystemSound.play(SystemSoundType.click);
  } catch (_) {}
}
