# FaceSwap Auto — Phiên bản Web

Phiên bản Web đồng bộ tính năng với ứng dụng Flutter (`lib/main.dart`):
- Khuôn mặt gốc & lưu/chọn nhiều mẫu khuôn mặt (Face Presets)
- Tùy chỉnh giới hạn số ảnh mỗi đợt: **20 / 50 / 100 / 200 / Không giới hạn**, hỗ trợ kéo-thả & thêm nhiều đợt
- Quản lý nhiều tài khoản `aifaceswap.io`, điểm danh hằng ngày, **tự động chuyển tài khoản khác khi hết credits**
- Tối ưu RAM (lưu file trực tiếp xuống đĩa, lazy-load ảnh, pipeline tải & lưu tối đa 3 ảnh song song)
- Thư viện kết quả theo thư mục (`Mặc định`, `Theo ngày`, `Tùy chỉnh`) + so sánh **Trước/Sau**

## Cách chạy

```bash
cd web_app
npm install
npx playwright install chromium
npm start
```

Mở trình duyệt tại `http://localhost:3456`.
