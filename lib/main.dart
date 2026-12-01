import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'screens/map_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // ล็อกแนวตั้ง เพื่อให้การหมุนภาพจากกล้องคงที่
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  runApp(const PotholeApp());
}

class PotholeApp extends StatelessWidget {
  const PotholeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Pothole Alert',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: Colors.orange,
        useMaterial3: true,
        brightness: Brightness.dark,
      ),
      home: const MapScreen(),
    );
  }
}
