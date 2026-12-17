# Hướng dẫn cài đặt: WordPress → PostHog → n8n → Supabase PostgreSQL

## 1. Kiến trúc sau khi cập nhật

```
Faker ─► Playwright ─► WordPress (+ posthog-js, heatmap) ─► PostHog Cloud
                           │                                     │
                           │ REST /lab/v1/users                  │ HogQL (mỗi 5 phút)
                           ▼                                     ▼
                         n8n ───────────────────────────► Supabase PostgreSQL
                                                      raw → core → analytics (+ lab)
                                                                 │
                                                             Metabase (tuỳ chọn)
```

Thay đổi chính so với bản CSV:

| Trước | Sau |
|---|---|
| Ghi `users_*.csv` | Hàm `lab.ingest_user_run()` ghi vào `lab.runs` + `lab.user_results` |
| Không có pipeline dữ liệu | Workflow `PostHog -> Supabase` chạy mỗi 5 phút: raw → core → analytics |
| Heatmap chỉ xem trong PostHog | Thêm dữ liệu toạ độ vào Supabase (`analytics.daily_heatmap_metrics`) |

Postgres trong `docker-compose.yml` vẫn còn, nhưng **chỉ để n8n lưu workflow/credential**. Dữ liệu phân tích nằm ở Supabase.

## 2. Heatmap: thiết kế dựa trên `Database Heatmap.md`

Tài liệu nhấn mạnh: bảng `events` của HogQL **không** chắc có toạ độ x/y. Vì vậy dùng hai nguồn song song:

1. **Heatmap gốc của PostHog** (`enable_heatmaps: true`): xem trực quan trong PostHog (Toolbar hoặc mục Heatmaps). Dữ liệu `$$heatmap` do PostHog xử lý riêng; bản này **không** kéo toạ độ thô về Supabase.
2. **Event tuỳ chỉnh có toạ độ** (do `lab-posthog.php` gửi), đi qua HogQL vào Supabase:
   - `lab_click`: `lab_x`, `lab_y` (toạ độ trên cả trang), `lab_doc_w/h`, `lab_vw/vh`, `lab_selector`
   - `lab_scroll_milestone`: `lab_depth_pct` = 25 / 50 / 75 / 100

Chuẩn hoá: `x_ratio = x / doc_w`, `y_ratio = y / doc_h` (0–1) nên Desktop và Mobile so sánh được. Lưới 100×100: `grid_x = floor(x_ratio*100)`.

Khác biệt so với tài liệu (có chủ đích):
- `daily_heatmap_metrics` có thêm cột `device_type` trong khoá chính, vì Dashboard 4 cần so sánh Desktop/Mobile.
- Thêm `analytics.daily_scroll_depth`, bảng `raw.sync_state` (watermark), `raw.posthog_heatmap_snapshots`, `core.visitor_aliases` (nối id ẩn danh với email sau `identify`).
- Tổng hợp theo ngày **xoá rồi ghi lại cả khoảng ngày** nên chạy lại không bị đếm trùng (đúng cảnh báo ở mục 3.7 của tài liệu).

Workflow `posthog_heatmap_snapshot.json` (thử nghiệm, mặc định tắt) lưu nguyên JSON từ endpoint `/heatmaps/` của PostHog vào `raw.posthog_heatmap_snapshots` để đối chiếu. Định dạng phản hồi chưa được kiểm tra với tài khoản thật; chạy thủ công 1 lần và xem kết quả trước khi bật lịch.

## 3. Chuẩn bị Supabase

1. Tạo project tại supabase.com. Ghi lại **Project ref** và mật khẩu database.
2. **SQL Editor** → dán và chạy `supabase/migrations/001_init.sql`.
3. Mở `002_roles.sql`, **đổi hai mật khẩu `CHANGE_ME_*`**, rồi chạy. Tạo hai user: `n8n_etl` (ghi) và `bi_reader` (chỉ đọc, không thấy `raw`).
4. Lấy thông tin kết nối: **Connect → Session pooler** (host dạng `aws-0-<region>.pooler.supabase.com`, cổng 5432). Đăng nhập pooler dùng `n8n_etl.<project-ref>`.
   - Không dùng Direct connection nếu mạng không có IPv6.
   - Không dùng Transaction pooler (cổng 6543): hàm dùng bảng tạm.
5. **Settings → API → Exposed schemas**: đảm bảo `raw`, `core`, `analytics`, `lab` **không** nằm trong danh sách (đây là dữ liệu hành vi, không nên mở qua Data API).

## 4. Chuẩn bị PostHog

1. Tạo project (Cloud US hoặc EU). Lấy **Project API key** (`phc_...`) và **Project ID**.
2. **Settings → Project → Heatmaps**: bật *Enable heatmaps* (code cũng đã bật bằng `enable_heatmaps`).
3. Tạo **Personal API key** (`phx_...`) với scope tối thiểu `query:read`, `person:read`, `heatmap:read`. Khoá này chỉ dùng trong n8n, không đưa vào WordPress.
4. Tài khoản EU: đổi `POSTHOG_INGEST_HOST=https://eu.i.posthog.com` và `POSTHOG_API_HOST=https://eu.posthog.com`.

## 5. Cấu hình `.env`

```bash
cp .env.example .env
openssl rand -hex 32        # dán vào WP_LAB_TOKEN
```

Điền: mật khẩu các DB, `SUPABASE_DB_*`, `POSTHOG_*`. Không commit `.env`.

## 6. Chạy hệ thống

```bash
docker compose up -d --build
docker compose logs -f wp-init n8n-import    # chờ "[wp-init] done" và import xong
```

Thứ tự khởi động: postgres + MariaDB → WordPress → `wp-init` (cài WP, bật đăng ký, tạo 12 bài mẫu) → `n8n-import` (tạo credential + import workflow) → n8n.

Địa chỉ: WordPress http://localhost:8080 · n8n http://localhost:5678 · Faker http://localhost:8001/docs · Playwright http://localhost:8002/docs

**WordPress:** không cần cài tay. `wp-init` tự cài (admin lấy từ `.env`). Hai mu-plugin tự nạp, không cần kích hoạt:
- `lab-posthog.php`: tải posthog-js, bật heatmap, gửi `lab_click` / `lab_scroll_milestone`. Không theo dõi tài khoản admin; không gửi nội dung ô nhập liệu.
- `lab-rest-users.php`: route `/?rest_route=/lab/v1/users`, yêu cầu header `X-Lab-Token`.

Thử nhanh route: `curl -H "X-Lab-Token: <WP_LAB_TOKEN>" "http://localhost:8080/?rest_route=/lab/v1/users"`

## 7. Cấu hình n8n

1. Lần đầu mở http://localhost:5678, tạo tài khoản owner.
2. Kiểm tra credential **Supabase Postgres** đã có (Credentials). Mở và bấm *Test*.
3. Chạy thử từng workflow bằng **Manual Trigger**:
   - `User Lab - ...`: tạo 5 user, đăng ký + duyệt web, rồi ghi vào `lab.*`.
   - `PostHog -> Supabase`: chạy thủ công 1 lần; nếu OK thì **Activate** để chạy mỗi 5 phút.
4. Muốn nhiều user hơn: đổi `n` (tối đa 100) trong node *Faker*.

## 8. Kiểm tra dữ liệu (Supabase SQL Editor)

```sql
select * from lab.runs order by started_at desc limit 5;
select * from lab.v_user_activity order by 1 desc limit 20;
select * from raw.ingestion_logs order by started_at desc limit 5;   -- status, số bản ghi
select page_path, device_type, grid_x, grid_y, interaction_count
from analytics.v_heatmap_grid order by interaction_count desc limit 20;
select * from analytics.daily_scroll_depth order by metric_date desc limit 20;
```

Sau khi Playwright chạy, PostHog cần vài phút ingest; workflow trễ cố ý 2 phút so với hiện tại và đọc chồng 5 phút (trùng được loại theo `event_uuid`).

## 9. Metabase (tuỳ chọn)

`docker compose --profile bi up -d` → http://localhost:3000 → Add database → PostgreSQL, host/port như bước 3, user `bi_reader.<project-ref>`. Nên dùng các view `analytics.v_*`. Dashboard Heatmap: biểu đồ lưới (pivot `grid_x` × `grid_y`, tổng `interaction_count`), lọc theo `device_type`.

## 10. Xử lý sự cố

| Triệu chứng | Cách xử lý |
|---|---|
| `docker compose` báo thiếu `SUPABASE_DB_*` | Điền đủ trong `.env` (cố ý bắt buộc) |
| n8n-import lỗi kết nối | Kiểm tra user dạng `n8n_etl.<ref>`, dùng Session pooler |
| `tracking_ok = false` | Chưa đặt `POSTHOG_PROJECT_API_KEY`, hoặc container không ra được internet |
| `raw.ingestion_logs` không có dòng mới | Workflow chưa Activate, hoặc xem Executions và dòng `status='error'` |
| Heatmap trống | Cần `lab_click` có `lab_doc_w/h`; kiểm tra `core.events` có event `lab_click` |
| Heatmap trong PostHog trống ở chế độ in-app | Site bị chặn iframe; dùng Toolbar hoặc chỉnh Content-Security-Policy |

## 11. Giới hạn đã biết

- Chưa chạy end-to-end với Supabase, PostHog và `docker compose up` thật (môi trường kiểm tra không có tài khoản của bạn). Đã kiểm tra riêng: SQL trên Postgres 16 (chạy 2 lần, dữ liệu mẫu, dữ liệu lỗi), JavaScript trong các node Code, tracker trong Chromium (PostHog giả lập), cú pháp PHP/shell/JSON, `docker compose config`.
- Mỗi lần chạy lấy tối đa 10.000 event; nếu vượt, watermark chỉ nhích đến bản ghi cuối và lần sau lấy tiếp.
- Tag `n8nio/n8n:latest` nên được ghim phiên bản khi dùng thật.
