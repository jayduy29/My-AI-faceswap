# FaceSwap Auto — Phiên bản Web (Chạy trên mọi trình duyệt)

Phiên bản Web đồng bộ tính năng với ứng dụng Flutter (`lib/main.dart`):
- Khuôn mặt gốc & lưu/chọn nhiều mẫu khuôn mặt (Face Presets)
- Tùy chỉnh giới hạn số ảnh mỗi đợt: **20 / 50 / 100 / 200 / Không giới hạn**, hỗ trợ kéo-thả & thêm nhiều đợt
- Quản lý nhiều tài khoản `aifaceswap.io`, điểm danh hằng ngày, **tự động chuyển tài khoản khác khi hết credits**
- Tối ưu RAM (lưu file trực tiếp xuống đĩa, lazy-load ảnh, pipeline tải & lưu tối đa 3 ảnh song song)
- Thư viện kết quả theo thư mục (`Mặc định`, `Theo ngày`, `Tùy chỉnh`) + so sánh **Trước/Sau**

## 1. Deploy miễn phí lên Cloud (Mở trực tiếp trên Samsung Internet, Safari iOS, Chrome, Edge...)

### Cách A: Hugging Face Spaces (Miễn phí 16GB RAM — Khuyên dùng)
1. Vào https://huggingface.co/new-space → đặt tên Space (ví dụ `my-ai-faceswap`), chọn **SDK: Docker (Blank)** → **Create Space**.
2. Upload toàn bộ file trong thư mục `web_app/` (`Dockerfile`, `package.json`, `server.js`, `public/`) lên Space (hoặc đồng bộ từ GitHub).
3. Chờ ~1 phút build xong → mở link `https://<ten-ban>-my-ai-faceswap.hf.space` trên **Samsung Internet** hay bất kỳ trình duyệt nào là chạy thẳng 1 chạm!

### Cách B: Render.com (1-Click từ GitHub)
1. Vào https://dashboard.render.com/blueprints → kết nối repo `jayduy29/My-AI-faceswap`.
2. Render tự đọc file `render.yaml` và deploy `web_app/Dockerfile` → cấp link `https://my-ai-faceswap-web.onrender.com`.

## 2. Chạy cục bộ trên máy tính

```bash
cd web_app
npm install
npx playwright install chromium
npm start
```

Mở trình duyệt tại `http://localhost:3456`.
