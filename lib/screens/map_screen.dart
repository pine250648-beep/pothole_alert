import 'dart:async';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../services/alert_service.dart';
import '../services/pothole_detector.dart';
import '../services/pothole_store.dart';

class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> with WidgetsBindingObserver {
  // ----- บริการ -----
  final _store = PotholeStore();
  final _alerts = AlertService();
  final _detector = PotholeDetector();

  // ----- แผนที่ / ตำแหน่ง -----
  GoogleMapController? _map;
  StreamSubscription<Position>? _posSub;
  Position? _pos;
  bool _follow = true;
  MapType _mapType = MapType.normal;

  // ----- กล้อง / AI -----
  CameraController? _cam;
  bool _detecting = false;
  bool _modelReady = false;
  bool _busy = false;
  DateTime _lastFrame = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastReport = DateTime.fromMillisecondsSinceEpoch(0);
  int _hits = 0;
  List<Detection> _lastDets = const [];

  // ----- เตือน -----
  final Map<String, DateTime> _alertedAt = {};
  String? _banner;
  Timer? _bannerTimer;

  static const _frameGap = Duration(milliseconds: 150);
  static const _hitsNeeded = 2; // ต้องเจอติดกันกี่เฟรมถึงยืนยัน
  static const _alertAheadMeters = 120.0;
  static const _realert = Duration(seconds: 90);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  Future<void> _init() async {
    await _alerts.init();
    await _store.load();
    _store.addListener(() => mounted ? setState(() {}) : null);
    _modelReady = await _detector.load();
    if (mounted) setState(() {});
    await _startLocation();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // กล้องทำงานเบื้องหลังไม่ได้ ปิดเมื่อออกจากแอป
    if (state == AppLifecycleState.paused && _detecting) {
      _stopDetection();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _posSub?.cancel();
    _bannerTimer?.cancel();
    _stopDetection();
    _detector.dispose();
    _alerts.dispose();
    _store.dispose();
    super.dispose();
  }

  // ======================= ตำแหน่ง GPS =======================

  Future<void> _startLocation() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      _toast('กรุณาเปิด GPS');
      return;
    }
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied ||
        perm == LocationPermission.deniedForever) {
      _toast('ต้องอนุญาตการเข้าถึงตำแหน่งเพื่อใช้งาน');
      return;
    }

    _posSub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: 3,
      ),
    ).listen(_onPosition);
  }

  void _onPosition(Position p) {
    _pos = p;
    if (_follow && _map != null) {
      _map!.animateCamera(CameraUpdate.newCameraPosition(CameraPosition(
        target: LatLng(p.latitude, p.longitude),
        zoom: 18,
        tilt: 50,
        bearing: _movingFast(p) ? p.heading : 0,
      )));
    }
    _checkKnownPotholes(p);
    if (mounted) setState(() {});
  }

  bool _movingFast(Position p) => p.speed > 1.5 && p.heading >= 0;

  /// เตือนหลุมที่เคยบันทึกไว้ เมื่อขับเข้าใกล้และอยู่ด้านหน้า
  void _checkKnownPotholes(Position p) {
    if (!_movingFast(p)) return;
    final now = DateTime.now();
    for (final h in _store.items) {
      final d = Geolocator.distanceBetween(p.latitude, p.longitude, h.lat, h.lng);
      if (d > _alertAheadMeters || d < 3) continue;

      final bearing =
          Geolocator.bearingBetween(p.latitude, p.longitude, h.lat, h.lng);
      var diff = (bearing - p.heading).abs() % 360;
      if (diff > 180) diff = 360 - diff;
      if (diff > 35) continue; // ไม่ได้อยู่ในทิศทางที่กำลังขับไป

      final last = _alertedAt[h.id];
      if (last != null && now.difference(last) < _realert) continue;
      _alertedAt[h.id] = now;

      final meters = ((d / 10).round() * 10).clamp(10, 999);
      _raise('ระวัง หลุมอยู่ข้างหน้า ประมาณ $meters เมตร');
    }
  }

  // ======================= กล้อง + AI =======================

  Future<void> _startDetection() async {
    if (!_modelReady) {
      _toast('ยังไม่มีไฟล์โมเดล (assets/models/pothole.tflite)');
      return;
    }
    final status = await Permission.camera.request();
    if (!status.isGranted) {
      _toast('ต้องอนุญาตการใช้กล้อง');
      return;
    }
    try {
      final cams = await availableCameras();
      final back = cams.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cams.first,
      );
      final ctrl = CameraController(
        back,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: defaultTargetPlatform == TargetPlatform.android
            ? ImageFormatGroup.yuv420
            : ImageFormatGroup.bgra8888,
      );
      await ctrl.initialize();
      await ctrl.startImageStream(_onFrame);
      await WakelockPlus.enable();
      _cam = ctrl;
      _hits = 0;
      setState(() => _detecting = true);
    } catch (e) {
      _toast('เปิดกล้องไม่สำเร็จ: $e');
    }
  }

  Future<void> _stopDetection() async {
    final c = _cam;
    _cam = null;
    _detecting = false;
    _lastDets = const [];
    if (c != null) {
      try {
        if (c.value.isStreamingImages) await c.stopImageStream();
      } catch (_) {}
      await c.dispose();
    }
    await WakelockPlus.disable();
    if (mounted) setState(() {});
  }

  void _onFrame(CameraImage img) {
    final now = DateTime.now();
    if (_busy || now.difference(_lastFrame) < _frameGap) return;
    _busy = true;
    _lastFrame = now;
    try {
      final rot = _cam?.description.sensorOrientation ?? 90;
      final dets = _detector.detect(img, rot);
      _lastDets = dets;
      _hits = dets.isNotEmpty ? _hits + 1 : 0;

      if (_hits >= _hitsNeeded &&
          now.difference(_lastReport) > const Duration(seconds: 3)) {
        _lastReport = now;
        _onConfirmed(dets.first);
      }
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint('detect error: $e');
    } finally {
      _busy = false;
    }
  }

  void _onConfirmed(Detection d) {
    final p = _pos;
    if (p == null) {
      _raise('ระวัง หลุมอยู่ข้างหน้า');
      return;
    }
    // ประมาณระยะ: ขอบล่างของกรอบยิ่งต่ำในภาพ = ยิ่งใกล้ (ค่าโดยประมาณ 4-30 ม.)
    final dist = (30 - 26 * d.box.bottom).clamp(4.0, 30.0);
    var lat = p.latitude, lng = p.longitude;
    if (_movingFast(p)) {
      final dest = _offset(LatLng(lat, lng), p.heading, dist);
      lat = dest.latitude;
      lng = dest.longitude;
    }
    final saved = _store.add(lat, lng, d.score);
    _alertedAt[saved.id] = DateTime.now(); // กันไม่ให้เตือนซ้ำจาก GPS ทันที

    final m = ((dist / 5).round() * 5).clamp(5, 30);
    _raise('ระวัง หลุมอยู่ข้างหน้า ประมาณ $m เมตร');
  }

  LatLng _offset(LatLng p, double bearingDeg, double meters) {
    const r = 6371000.0;
    final dd = meters / r;
    final b = bearingDeg * math.pi / 180;
    final lat1 = p.latitude * math.pi / 180;
    final lon1 = p.longitude * math.pi / 180;
    final lat2 = math.asin(
        math.sin(lat1) * math.cos(dd) + math.cos(lat1) * math.sin(dd) * math.cos(b));
    final lon2 = lon1 +
        math.atan2(math.sin(b) * math.sin(dd) * math.cos(lat1),
            math.cos(dd) - math.sin(lat1) * math.sin(lat2));
    return LatLng(lat2 * 180 / math.pi, lon2 * 180 / math.pi);
  }

  /// ผู้ใช้กดรายงานหลุมเอง (ผู้โดยสารกดให้ หรือกดตอนจอดเท่านั้น)
  void _manualReport() {
    final p = _pos;
    if (p == null) {
      _toast('ยังไม่ได้ตำแหน่ง GPS');
      return;
    }
    _store.add(p.latitude, p.longitude, 1.0);
    _toast('บันทึกหลุมที่ตำแหน่งนี้แล้ว');
  }

  // ======================= UI =======================

  void _raise(String text) {
    _alerts.alert(text);
    _bannerTimer?.cancel();
    if (mounted) setState(() => _banner = text);
    _bannerTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _banner = null);
    });
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Set<Marker> get _markers => {
        for (final h in _store.items)
          Marker(
            markerId: MarkerId(h.id),
            position: LatLng(h.lat, h.lng),
            icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueOrange),
            infoWindow: InfoWindow(title: 'หลุม', snippet: 'พบ ${h.count} ครั้ง'),
          ),
      };

  @override
  Widget build(BuildContext context) {
    final cam = _cam;
    final start = _pos != null
        ? LatLng(_pos!.latitude, _pos!.longitude)
        : const LatLng(13.7563, 100.5018); // กรุงเทพฯ (ก่อนได้ GPS)

    return Scaffold(
      body: Stack(
        children: [
          GoogleMap(
            initialCameraPosition: CameraPosition(target: start, zoom: 15),
            mapType: _mapType,
            myLocationEnabled: true,
            myLocationButtonEnabled: false,
            compassEnabled: false,
            zoomControlsEnabled: false,
            markers: _markers,
            onMapCreated: (c) => _map = c,
            onCameraMoveStarted: () {
              // ผู้ใช้เลื่อนแผนที่เองจะหยุดตามรถ
            },
          ),

          // แบนเนอร์เตือน
          if (_banner != null)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                child: Container(
                  margin: const EdgeInsets.all(12),
                  padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 16),
                  decoration: BoxDecoration(
                    color: Colors.red.shade700,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.warning_amber_rounded,
                          size: 40, color: Colors.white),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          _banner!,
                          style: const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                              color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // สถานะด้านบนซ้าย (เมื่อไม่มีแบนเนอร์)
          if (_banner == null)
            Positioned(
              top: 0,
              left: 0,
              child: SafeArea(
                child: Container(
                  margin: const EdgeInsets.all(12),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.65),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '${_modelReady ? "AI พร้อม" : "ไม่พบโมเดล AI"}  •  '
                    'หลุมที่รู้จัก ${_store.items.length}  •  '
                    '${_pos == null ? "รอ GPS" : "${(_pos!.speed * 3.6).clamp(0, 999).round()} กม./ชม."}',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ),
            ),

          // พรีวิวกล้องเล็ก ๆ มุมขวาบน
          if (_detecting && cam != null && cam.value.isInitialized)
            Positioned(
              right: 12,
              top: 70,
              child: SafeArea(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: SizedBox(
                    width: 100,
                    height: 140,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        CameraPreview(cam),
                        CustomPaint(painter: _BoxPainter(_lastDets)),
                      ],
                    ),
                  ),
                ),
              ),
            ),

          // ปุ่มด้านล่าง
          Positioned(
            left: 16,
            right: 16,
            bottom: 24,
            child: SafeArea(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Column(
                    children: [
                      FloatingActionButton.small(
                        heroTag: 'layer',
                        onPressed: () => setState(() => _mapType =
                            _mapType == MapType.normal
                                ? MapType.hybrid
                                : MapType.normal),
                        child: const Icon(Icons.layers),
                      ),
                      const SizedBox(height: 10),
                      FloatingActionButton.small(
                        heroTag: 'loc',
                        onPressed: () {
                          setState(() => _follow = true);
                          if (_pos != null) _onPosition(_pos!);
                        },
                        child: Icon(_follow ? Icons.my_location : Icons.location_searching),
                      ),
                      const SizedBox(height: 10),
                      FloatingActionButton.small(
                        heroTag: 'report',
                        onPressed: _manualReport,
                        child: const Icon(Icons.add_location_alt),
                      ),
                    ],
                  ),
                  const Spacer(),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
                      backgroundColor:
                          _detecting ? Colors.red.shade700 : Colors.green.shade700,
                    ),
                    onPressed: _detecting ? _stopDetection : _startDetection,
                    icon: Icon(_detecting ? Icons.stop : Icons.videocam),
                    label: Text(_detecting ? 'หยุดตรวจจับ' : 'เริ่มตรวจจับหลุม',
                        style: const TextStyle(fontSize: 16)),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _BoxPainter extends CustomPainter {
  _BoxPainter(this.dets);
  final List<Detection> dets;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.redAccent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final d in dets) {
      canvas.drawRect(
        Rect.fromLTRB(d.box.left * size.width, d.box.top * size.height,
            d.box.right * size.width, d.box.bottom * size.height),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _BoxPainter old) => true;
}
