import 'package:flutter_tts/flutter_tts.dart';
import 'package:vibration/vibration.dart';

/// แจ้งเตือนด้วยเสียงพูด + สั่น
class AlertService {
  final FlutterTts _tts = FlutterTts();
  bool _ready = false;
  DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);

  Future<void> init() async {
    try {
      await _tts.setLanguage('th-TH');
      await _tts.setSpeechRate(0.5);
      await _tts.setVolume(1.0);
      await _tts.awaitSpeakCompletion(false);
      _ready = true;
    } catch (_) {
      _ready = false;
    }
  }

  /// เตือนไม่ถี่เกินไป (อย่างน้อยห่างกัน [minGap])
  Future<void> alert(String text,
      {Duration minGap = const Duration(seconds: 3)}) async {
    final now = DateTime.now();
    if (now.difference(_last) < minGap) return;
    _last = now;

    try {
      if (await Vibration.hasVibrator() == true) {
        Vibration.vibrate(pattern: [0, 250, 100, 250]);
      }
    } catch (_) {}

    if (_ready) {
      try {
        await _tts.stop();
        await _tts.speak(text);
      } catch (_) {}
    }
  }

  Future<void> dispose() async {
    try {
      await _tts.stop();
    } catch (_) {}
  }
}
