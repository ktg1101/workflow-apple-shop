# Northern heatmap — chạy bằng Docker

Đường đi của dữ liệu: **site Northern → PostHog → n8n (mỗi 10 phút) → Supabase `dtb` → dashboard**.
Độ trễ chấp nhận được: 5–15 phút. PostHog vẫn là nguồn gốc; `dtb` giữ bản đã chuẩn hóa.

Gói này gồm:

| Thư mục | Nội dung |
|---|---|
| `docker-compose.yml` | n8n (kèm Postgres nội bộ chỉ để n8n lưu workflow) và dashboard |
| `n8n/workflows/` | 5 workflow (ID cố định, nối sẵn nhau và gắn sẵn WF-05 làm Error Workflow) |
| `n8n/scripts/init-credentials.js` | Tạo credential từ `.env` lúc khởi động, không có khóa nào trong file |
| `supabase/migrations/` | Migration 003–007 áp lên `dtb` (sau 001, 002 của dự án lab cũ ở thư mục gốc của repo) |
| `dashboard/` | Next.js, 6 trang tiếng Việt, đăng nhập bằng liên kết email |

## Chạy lần đầu

1. **Migration.** `dtb` đã áp 003–006. Với Supabase khác: chạy 003 → 006 theo thứ tự trong SQL editor (007 là tùy chọn, xóa dữ liệu cá nhân của lab cũ, không hoàn tác được).
2. **Đặt mật khẩu hai vai trò** (trong SQL editor, đừng gửi mật khẩu cho ai):
   ```sql
   alter role n8n_ingest password '<mật khẩu mạnh>';
   alter role dashboard_ro password '<mật khẩu mạnh khác>';
   ```
3. **Khóa PostHog chỉ đọc**: PostHog → Personal API keys, scope `query:read` và `heatmap:read`.
4. **Supabase Auth** (cho dashboard): Authentication → URL Configuration → thêm `http://localhost:3000/auth/callback` vào Redirect URLs.
5. `cp .env.example .env`, điền các ô trống (`openssl rand -hex 32` cho `N8N_ENCRYPTION_KEY`; chuỗi kết nối lấy ở Supabase → Connect → Session pooler).
6. `docker compose up -d --build`
7. Mở n8n tại http://localhost:5678, tạo tài khoản chủ sở hữu, rồi **bật (Active)** theo thứ tự: WF-05 → WF-02 → WF-01 → WF-03 → WF-04.
   - Trước khi bật lịch, chạy tay WF-01 một lần và kiểm `raw.ingestion_logs`, `core.events`.
   - Lần đầu WF-01 tự bù tối đa 24 giờ mỗi lượt từ mốc đã lưu.
8. Dashboard: http://localhost:3000 (chỉ email trong `ALLOWED_EMAILS` vào được).

## Chưa kiểm chứng
- WF-03: đường dẫn và tham số API heatmap của PostHog chưa xác minh; hàm dựng lưới từ bản chụp chưa có, WF-03 hiện chỉ lưu bản chụp. Heatmap trên dashboard dùng dữ liệu `lab_click` mà site tự gửi.
- Các workflow mới được kiểm cú pháp JSON và liên kết node, chưa chạy trên n8n thật; image Docker chưa được dựng thử trong môi trường soạn thảo.

## Bảo mật
- Không có khóa nào trong repo; `.env` bị `.gitignore` chặn. Cổng n8n và dashboard chỉ mở trên `127.0.0.1`.
- Không đặt service-role key ở trình duyệt. Dashboard đọc DB phía máy chủ, bằng `dashboard_ro` (chỉ `select` trên schema `dash`).
- Thêm HTTPS và đổi `N8N_SECURE_COOKIE` nếu đưa ra ngoài localhost.
