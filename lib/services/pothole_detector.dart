import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

class Detection {
  Detection(this.box, this.score);

  /// กรอบแบบ normalized 0..1 (left, top, right, bottom) ในภาพที่หมุนตั้งตรงแล้ว
  final Rect box;
  final double score;
}

/// ตรวจจับหลุมด้วยโมเดล YOLOv8 (TFLite, 1 คลาส: pothole)
///
/// รองรับเอาต์พุตทั้งแบบ [1, 4+C, N] และ [1, N, 4+C]
class PotholeDetector {
  static const modelAsset = 'assets/models/pothole.tflite';

  Interpreter? _interp;
  int _size = 320;
  late List<int> _outShape;
  late bool _channelFirst;
  late Float32List _input;

  double scoreThreshold = 0.45;
  double iouThreshold = 0.5;

  bool get isReady => _interp != null;

  Future<bool> load() async {
    try {
      final options = InterpreterOptions()..threads = 2;
      final interp = await Interpreter.fromAsset(modelAsset, options: options);
      final inShape = interp.getInputTensor(0).shape; // [1, H, W, 3]
      _size = inShape[1];
      _outShape = interp.getOutputTensor(0).shape;
      _channelFirst = _outShape[1] < _outShape[2];
      _input = Float32List(_size * _size * 3);
      _interp = interp;
      return true;
    } catch (e) {
      debugPrint('โหลดโมเดลไม่สำเร็จ: $e');
      return false;
    }
  }

  void dispose() {
    _interp?.close();
    _interp = null;
  }

  /// [rotation] = องศาที่ต้องหมุนภาพจากกล้องให้ตั้งตรง (ใช้ sensorOrientation)
  List<Detection> detect(CameraImage image, int rotation) {
    final interp = _interp;
    if (interp == null) return const [];

    _fillInput(image, rotation);

    final output = List.generate(
      _outShape[0],
      (_) => List.generate(
        _outShape[1],
        (_) => List<double>.filled(_outShape[2], 0.0),
      ),
    );
    interp.run(_input.reshape([1, _size, _size, 3]), output);

    return _parse(output[0]);
  }

  // ---------- แปลงภาพกล้อง -> อินพุตโมเดล (สุ่มตัวอย่างแบบ nearest) ----------

  void _fillInput(CameraImage img, int rotation) {
    final sw = img.width;
    final sh = img.height;
    final swap = rotation == 90 || rotation == 270;
    final rw = swap ? sh : sw; // ขนาดภาพหลังหมุน
    final rh = swap ? sw : sh;

    final isYuv = img.format.group == ImageFormatGroup.yuv420;
    final yPlane = img.planes[0];
    final yBytes = yPlane.bytes;
    final yRow = yPlane.bytesPerRow;

    Uint8List? uBytes, vBytes;
    int uvRow = 0, uvPix = 1;
    if (isYuv) {
      uBytes = img.planes[1].bytes;
      vBytes = img.planes[2].bytes;
      uvRow = img.planes[1].bytesPerRow;
      uvPix = img.planes[1].bytesPerPixel ?? 1;
    }

    var o = 0;
    for (var oy = 0; oy < _size; oy++) {
      final ry = (oy * rh) ~/ _size;
      for (var ox = 0; ox < _size; ox++) {
        final rx = (ox * rw) ~/ _size;

        int sx, sy;
        switch (rotation) {
          case 90:
            sx = ry;
            sy = sh - 1 - rx;
            break;
          case 180:
            sx = sw - 1 - rx;
            sy = sh - 1 - ry;
            break;
          case 270:
            sx = sw - 1 - ry;
            sy = rx;
            break;
          default:
            sx = rx;
            sy = ry;
        }

        double r, g, b;
        if (isYuv) {
          final y = yBytes[sy * yRow + sx];
          final uvIdx = (sy >> 1) * uvRow + (sx >> 1) * uvPix;
          final u = uBytes![uvIdx] - 128;
          final v = vBytes![uvIdx] - 128;
          r = y + 1.402 * v;
          g = y - 0.344136 * u - 0.714136 * v;
          b = y + 1.772 * u;
        } else {
          // BGRA8888 (iOS)
          final idx = sy * yRow + sx * 4;
          b = yBytes[idx].toDouble();
          g = yBytes[idx + 1].toDouble();
          r = yBytes[idx + 2].toDouble();
        }

        _input[o++] = (r.clamp(0, 255)) / 255.0;
        _input[o++] = (g.clamp(0, 255)) / 255.0;
        _input[o++] = (b.clamp(0, 255)) / 255.0;
      }
    }
  }

  // ---------- แปลงเอาต์พุต + NMS ----------

  List<Detection> _parse(List<List<double>> out) {
    final channels = _channelFirst ? _outShape[1] : _outShape[2];
    final n = _channelFirst ? _outShape[2] : _outShape[1];
    double at(int c, int i) => _channelFirst ? out[c][i] : out[i][c];

    // ถ้าค่าพิกัดมากกว่า ~1.5 แสดงว่าเป็นพิกเซล ต้องหารด้วยขนาดภาพ
    var maxCoord = 0.0;
    for (var i = 0; i < n; i += 10) {
      maxCoord = math.max(maxCoord, at(2, i));
    }
    final div = maxCoord > 1.5 ? _size.toDouble() : 1.0;

    final cands = <Detection>[];
    for (var i = 0; i < n; i++) {
      var score = 0.0;
      for (var c = 4; c < channels; c++) {
        score = math.max(score, at(c, i));
      }
      if (score < scoreThreshold) continue;

      final cx = at(0, i) / div;
      final cy = at(1, i) / div;
      final w = at(2, i) / div;
      final h = at(3, i) / div;
      cands.add(Detection(
        Rect.fromLTRB(
          (cx - w / 2).clamp(0.0, 1.0),
          (cy - h / 2).clamp(0.0, 1.0),
          (cx + w / 2).clamp(0.0, 1.0),
          (cy + h / 2).clamp(0.0, 1.0),
        ),
        score,
      ));
    }
    return _nms(cands);
  }

  List<Detection> _nms(List<Detection> dets) {
    dets.sort((a, b) => b.score.compareTo(a.score));
    final keep = <Detection>[];
    for (final d in dets) {
      if (keep.every((k) => _iou(k.box, d.box) < iouThreshold)) {
        keep.add(d);
        if (keep.length >= 10) break;
      }
    }
    return keep;
  }

  double _iou(Rect a, Rect b) {
    final inter = a.intersect(b);
    if (inter.width <= 0 || inter.height <= 0) return 0;
    final i = inter.width * inter.height;
    final u = a.width * a.height + b.width * b.height - i;
    return u <= 0 ? 0 : i / u;
  }
}
