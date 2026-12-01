"""
เทรนโมเดลตรวจจับหลุม (YOLOv8n) แล้วส่งออกเป็น TFLite สำหรับแอป

ขั้นตอน
  1) pip install ultralytics
  2) ดาวน์โหลดชุดข้อมูลหลุมถนน (รูปแบบ YOLO) เช่นจาก Roboflow Universe หรือ Kaggle
     (เช็กลิขสิทธิ์/ไลเซนส์ของชุดข้อมูลก่อนใช้งานเชิงพาณิชย์)
     ให้ได้โฟลเดอร์ที่มี data.yaml  (names: ['pothole'])
  3) python tools/train_export.py --data /path/to/data.yaml
  4) คัดลอก pothole.tflite ที่ได้ไปไว้ที่ assets/models/pothole.tflite

คำแนะนำเพื่อความแม่นยำ: ใช้ภาพที่ถ่ายจากกล้องหน้ารถ/มือถือติดคอนโซล
มุมมองแบบเดียวกับตอนใช้งานจริงให้มากที่สุด รวมกลางวัน กลางคืน ฝนตก
"""
import argparse
import shutil
from pathlib import Path

from ultralytics import YOLO


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True, help="path ของ data.yaml")
    ap.add_argument("--epochs", type=int, default=100)
    ap.add_argument("--imgsz", type=int, default=320,
                    help="ต้องตรงกับที่แอปใช้ (แอปอ่านขนาดจากโมเดลอัตโนมัติ)")
    ap.add_argument("--out", default="assets/models/pothole.tflite")
    args = ap.parse_args()

    model = YOLO("yolov8n.pt")
    model.train(data=args.data, epochs=args.epochs, imgsz=args.imgsz,
                batch=32, patience=20)

    metrics = model.val()
    print("mAP50:", metrics.box.map50)

    exported = model.export(format="tflite", imgsz=args.imgsz)  # float32/16
    exported = Path(exported)
    if exported.is_dir():  # บางเวอร์ชันได้เป็นโฟลเดอร์
        exported = next(exported.glob("*_float32.tflite"))
    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    shutil.copy(exported, args.out)
    print("บันทึกโมเดลที่", args.out)


if __name__ == "__main__":
    main()
