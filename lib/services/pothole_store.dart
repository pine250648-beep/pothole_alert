import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

class Pothole {
  Pothole({
    required this.id,
    required this.lat,
    required this.lng,
    required this.confidence,
    this.count = 1,
    DateTime? lastSeen,
  }) : lastSeen = lastSeen ?? DateTime.now();

  final String id;
  double lat;
  double lng;
  double confidence;
  int count;
  DateTime lastSeen;

  Map<String, dynamic> toJson() => {
        'id': id,
        'lat': lat,
        'lng': lng,
        'c': confidence,
        'n': count,
        't': lastSeen.millisecondsSinceEpoch,
      };

  factory Pothole.fromJson(Map<String, dynamic> j) => Pothole(
        id: j['id'] as String,
        lat: (j['lat'] as num).toDouble(),
        lng: (j['lng'] as num).toDouble(),
        confidence: (j['c'] as num).toDouble(),
        count: (j['n'] as num).toInt(),
        lastSeen: DateTime.fromMillisecondsSinceEpoch((j['t'] as num).toInt()),
      );
}

/// เก็บตำแหน่งหลุมที่ตรวจเจอไว้ในเครื่อง เพื่อเตือนซ้ำเมื่อขับผ่านถนนเส้นเดิม
class PotholeStore extends ChangeNotifier {
  static const _key = 'potholes_v1';
  static const mergeRadiusMeters = 12.0;

  final List<Pothole> items = [];

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return;
    try {
      final list = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
      items
        ..clear()
        ..addAll(list.map(Pothole.fromJson));
      notifyListeners();
    } catch (_) {
      // ข้อมูลเสียหาย: เริ่มใหม่
    }
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(items.map((e) => e.toJson()).toList()));
  }

  /// เพิ่มหลุมใหม่ หรือรวมกับหลุมเดิมถ้าอยู่ใกล้กัน (ภายใน 12 ม.)
  Pothole add(double lat, double lng, double confidence) {
    for (final p in items) {
      if (Geolocator.distanceBetween(lat, lng, p.lat, p.lng) <= mergeRadiusMeters) {
        p.count++;
        p.lastSeen = DateTime.now();
        p.confidence = confidence > p.confidence ? confidence : p.confidence;
        notifyListeners();
        _save();
        return p;
      }
    }
    final p = Pothole(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      lat: lat,
      lng: lng,
      confidence: confidence,
    );
    items.add(p);
    notifyListeners();
    _save();
    return p;
  }

  Future<void> clear() async {
    items.clear();
    notifyListeners();
    await _save();
  }
}
