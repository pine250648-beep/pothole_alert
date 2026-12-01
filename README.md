# Pothole Alert — แอปแจ้งเตือนหลุมบนถนนด้วย AI (Android + iOS)

Flutter โค้ดชุดเดียว รันได้ทั้ง Android และ iOS
- แผนที่ Google Maps (ติดตามรถ เอียงมุมมอง หมุนตามทิศทาง)
- กล้องหลังสแกนถนนด้วย YOLOv8n (TFLite) บนเครื่อง ไม่ต้องใช้อินเทอร์เน็ต
- เจอหลุม → เสียงพูดภาษาไทย + สั่น + แบนเนอร์แดง + ปักหมุดบนแผนที่
- จำตำแหน่งหลุมไว้ แล้วเตือนอัตโนมัติเมื่อขับกลับมาถนนเส้นเดิม (เฉพาะหลุมที่อยู่ด้านหน้าในทิศที่ขับ)

## 1) เตรียมโปรเจกต์

```bash
flutter create --org com.example --project-name pothole_alert .
# คำสั่งนี้สร้างโฟลเดอร์ android/ และ ios/ (ไฟล์ lib/ และ pubspec.yaml ของเรารักษาไว้ ถ้าถูกเขียนทับให้คืนจากต้นฉบับ)
flutter pub upgrade
```

## 2) โมเดล AI (จำเป็น)

แอปต้องมี `assets/models/pothole.tflite` — ดู `tools/train_export.py`
(เทรน YOLOv8n จากชุดภาพหลุมถนน แล้ว export เป็น TFLite)
ถ้าไม่มีไฟล์นี้ แอปยังเปิดแผนที่และบันทึก/เตือนหลุมแบบกดเองได้ แต่สแกนด้วย AI ไม่ได้

## 3) Google Maps API Key

สร้างคีย์ใน Google Cloud Console แล้วเปิด **Maps SDK for Android** และ **Maps SDK for iOS**

### Android — `android/app/src/main/AndroidManifest.xml`
ก่อนแท็ก `<application>`:
```xml
<uses-permission android:name="android.permission.INTERNET"/>
<uses-permission android:name="android.permission.CAMERA"/>
<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"/>
<uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION"/>
<uses-permission android:name="android.permission.VIBRATE"/>
<uses-permission android:name="android.permission.WAKE_LOCK"/>
```
ภายใน `<application>`:
```xml
<meta-data android:name="com.google.android.geo.API_KEY" android:value="ใส่คีย์ของคุณ"/>
```
`android/app/build.gradle(.kts)`: ตั้ง `minSdk = 26` (tflite_flutter ต้องการ) และถ้าเจอปัญหา TFLite ตอน release ให้ปิด shrink หรือเพิ่ม keep rule สำหรับ `org.tensorflow.lite.**`

### iOS — `ios/Runner/Info.plist`
```xml
<key>NSCameraUsageDescription</key>
<string>ใช้กล้องเพื่อตรวจจับหลุมบนถนน</string>
<key>NSLocationWhenInUseUsageDescription</key>
<string>ใช้ตำแหน่งเพื่อแสดงแผนที่และแจ้งเตือนหลุม</string>
```
`ios/Runner/AppDelegate.swift`:
```swift
import GoogleMaps
// ใน application(_:didFinishLaunchingWithOptions:) ก่อน GeneratedPluginRegistrant.register
GMSServices.provideAPIKey("ใส่คีย์ของคุณ")
```
`ios/Podfile`: `platform :ios, '15.0'`

## 4) รัน

```bash
flutter run            # ต่อมือถือจริง (กล้อง/GPS ใช้ในโปรแกรมจำลองไม่ได้ผลจริง)
flutter build apk --release
flutter build ipa      # ต้องใช้ macOS + Xcode + Apple Developer account
```

## ข้อจำกัดที่ควรรู้
- แอปยังไม่ได้ทดสอบบนอุปกรณ์จริง ค่าความแม่นยำขึ้นกับโมเดลและชุดข้อมูลที่เทรน ควรลองขับจริงแล้วปรับ `scoreThreshold` ใน `pothole_detector.dart` และ `_hitsNeeded` ใน `map_screen.dart`
- ระยะหลุมที่แจ้งเป็นค่าประมาณจากตำแหน่งในภาพ ไม่ใช่การวัดจริง
- กล้องทำงานเบื้องหลังไม่ได้ ต้องเปิดแอปค้างหน้าจอไว้ (แอปกันจอดับให้เอง)
- ติดตั้งมือถือบนที่ตั้งให้กล้องเห็นถนนด้านหน้า ไม่บังทัศนวิสัย และห้ามกดใช้งานขณะขับ
- แอปเป็นตัวช่วยเตือนเท่านั้น ไม่ควรพึ่งพาแทนการสังเกตถนนด้วยตัวเอง
- โมเดลอ่านเฟรมแบบบีบเป็นสี่เหลี่ยมจัตุรัส (ไม่ทำ letterbox) ควรเทรนด้วยภาพมุมเดียวกับใช้งานจริง
