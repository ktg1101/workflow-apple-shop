# Flow hoạt động của 3 workflow n8n

Ba file nằm trong `n8n/workflows/`. Cả ba đều được import ở trạng thái **tắt** (`active: false`) và dùng chung một credential Postgres tên **Supabase Postgres** (id `supabasePg01`), được tạo từ các biến `SUPABASE_DB_*` trong `.env`.

| File | Mục đích | Kích hoạt | Ghi vào Supabase |
|---|---|---|---|
| `user_collector.json` | Tạo user giả, đăng ký trên WordPress, đối chiếu WordPress + PostHog, lưu kết quả | Thủ công | `lab.runs`, `lab.user_results` |
| `posthog_to_supabase.json` | Kéo event từ PostHog về Supabase, chuẩn hoá và tổng hợp heatmap | Mỗi 5 phút + thủ công | `raw.*`, `core.*`, `analytics.*` |
| `posthog_heatmap_snapshot.json` | Lưu nguyên JSON heatmap gốc của PostHog để đối chiếu (thử nghiệm) | Hằng ngày 01:00 + thủ công | `raw.posthog_heatmap_snapshots` |

Biến môi trường n8n cần (đã khai báo trong `docker-compose.yml`): `WP_LAB_TOKEN`, `POSTHOG_API_HOST`, `POSTHOG_PROJECT_ID`, `POSTHOG_PERSONAL_API_KEY`.

---

## 1. `user_collector.json`: User Lab → Supabase

Thay cho bước xuất `users_*.csv` trước đây. Chạy thủ công để tạo dữ liệu thử.

```mermaid
flowchart TD
    A["Manual Trigger"] --> B["Faker: Generate Users"]
    B --> C["Playwright: Register & Browse"]
    C --> D["Wait for PostHog ingest (10s)"]
    D --> E["WordPress: List Users"]
    E --> F["PostHog: List Persons"]
    F --> G["Build Run Payload (Code)"]
    G --> H["Supabase: Save Run"]
```

| # | Node | Việc làm |
|---|---|---|
| 1 | Manual Trigger | Bắt đầu khi bạn bấm Execute. |
| 2 | Faker: Generate Users | `GET http://faker-service:8000/users?n=5&locale=vi_VN`. Trả về user giả: username, email, họ tên, điện thoại, thành phố, nghề, ngày sinh, cùng nhóm hành vi (`device` desktop/mobile, `persona` reader/explorer/buyer, `plan`, `utm_*`, `page_views`). Đổi `n` (tối đa 100) để tạo nhiều user hơn. |
| 3 | Playwright: Register & Browse | `POST http://playwright-service:8000/run` (timeout 15 phút, đồng thời 5 trình duyệt). Mỗi user: vào trang chủ (kèm UTM), cuộn và click theo `persona`, đăng ký ở `wp-login.php?action=register`, gọi `posthog.identify(email)` và gửi `lab_user_registered`, rồi duyệt thêm các trang khác. Trả về kết quả từng user: `register_status`, số trang, số tương tác, `posthog_loaded`, `tracking_ok`. |
| 4 | Wait for PostHog ingest | Chờ 10 giây để PostHog kịp nhận event. |
| 5 | WordPress: List Users | `GET /?rest_route=/lab/v1/users` với header `X-Lab-Token`. Trả về user thật trong WordPress (id, email, ngày đăng ký, role). |
| 6 | PostHog: List Persons | `GET /api/projects/{id}/persons/?limit=100` bằng Personal API key. Node này **không làm dừng workflow nếu lỗi** (`continueRegularOutput`); khi đó danh sách person coi như rỗng. |
| 7 | Build Run Payload | Code node ghép bốn nguồn (Faker, Playwright, WordPress, PostHog) theo **email viết thường** thành một payload `{ run, rows }`. `run` chứa số liệu tổng (đã đăng ký, thất bại, `tracking_ok`, số user WordPress/PostHog tìm thấy, thời gian chạy). |
| 8 | Supabase: Save Run | `SELECT lab.ingest_user_run($1::jsonb)`. Một lần gọi, một transaction. Ghi lại cùng `run_id` thì xoá và ghi lại các dòng của lần chạy đó. |

Điểm cần biết:
- User nào Playwright không chạy tới sẽ có `register_status = 'not_run'`.
- PostHog chỉ lấy 100 person gần nhất. Với lần chạy trên 100 user, cột `posthog_person_id` của phần dư có thể rỗng dù PostHog đã nhận dữ liệu.
- Xem kết quả: `select * from lab.runs order by started_at desc;` và view `lab.v_user_activity`.

---

## 2. `posthog_to_supabase.json`: PostHog → Supabase

Pipeline chính theo `Database Heatmap.md`: **Extract → Validate → Raw → Core → Analytics**. Có hai lối vào (lịch 5 phút và thủ công) cùng chạy một chuỗi.

```mermaid
flowchart TD
    T1["Every 5 minutes"] --> W["Get watermark"]
    T2["Manual Trigger"] --> W
    W --> H["Build HogQL (Code)"]
    H --> Q["PostHog: HogQL Query"]
    Q --> N["Normalize events (Code)"]
    N --> R["Ingest raw events"]
    R --> C["Transform to core"]
    C --> A["Aggregate analytics"]

    E["Error Trigger"] --> L["Log error"]
```

| # | Node | Việc làm |
|---|---|---|
| 1 | Every 5 minutes / Manual Trigger | Hai cách bắt đầu, cùng đi vào `Get watermark`. |
| 2 | Get watermark | SQL lấy mốc thời gian đã đồng bộ (`raw.get_watermark('posthog_hogql')`) và `to_ts = now() - 2 phút` (trễ cố ý để PostHog kịp ingest). Lần chạy đầu: lùi 24 giờ. |
| 3 | Build HogQL | Tạo truy vấn tăng dần: `timestamp > watermark - 300s` và `<= to_ts`. Chỉ lấy `$pageview`, `$pageleave`, `$autocapture`, `$identify`, `$rageclick`, `$dead_click` và mọi event bắt đầu bằng `lab_`. Giới hạn **10.000 dòng** mỗi lần. Đọc chồng 300 giây để không sót event đến muộn. |
| 4 | PostHog: HogQL Query | `POST /api/projects/{id}/query/`. Thử lại tối đa 3 lần, cách nhau 5 giây. |
| 5 | Normalize events | Chuyển hàng HogQL thành `{uuid, event, distinct_id, timestamp, properties}`. Nếu nhận đủ 10.000 dòng thì **mốc watermark mới chỉ nhích tới dòng cuối cùng nhận được**, để lần sau lấy tiếp phần còn lại thay vì bỏ sót. |
| 6 | Ingest raw events | `raw.ingest_posthog_events(...)`: kiểm tra UUID hợp lệ, bỏ bản ghi thiếu trường bắt buộc, loại trùng bằng `ON CONFLICT (event_uuid) DO NOTHING`, ghi một dòng vào `raw.ingestion_logs` (nhận / thêm / trùng / bị loại) và cập nhật watermark. Thử lại tối đa 3 lần. |
| 7 | Transform to core | `core.transform_raw_events(50000)`: từ các dòng `processed = false` tạo `core.visitors`, `core.visitor_aliases` (nối id ẩn danh với email sau `$identify`), `core.pages` (URL đã chuẩn hoá), `core.sessions`, `core.events`, và `analytics.page_interactions` (từ `lab_click` / `lab_scroll_milestone`, kèm `x_ratio`, `y_ratio`). Sau đó đánh dấu `processed = true`. Trả về khoảng ngày bị ảnh hưởng. |
| 8 | Aggregate analytics | `analytics.refresh_daily_metrics(min_date, max_date)`: **xoá rồi ghi lại** `daily_page_metrics`, `daily_heatmap_metrics` (lưới 100×100, tách theo `device_type`) và `daily_scroll_depth` cho các ngày đó. Chạy lại không đếm trùng. Nếu lần này không có dòng mới thì dùng mặc định hôm qua đến hôm nay (giờ Việt Nam). |
| E1 | Error Trigger | Chạy khi workflow lỗi ở bất kỳ bước nào. |
| E2 | Log error | Ghi `status = 'error'` kèm thông báo và tên node lỗi vào `raw.ingestion_logs`. |

Điểm cần biết:
- **Phải bật (Activate)** thì lịch 5 phút mới chạy. Nên chạy thủ công một lần trước để kiểm tra.
- Tính idempotent nằm trong SQL: chạy lặp lại hoặc đọc chồng đều không tạo dữ liệu trùng.
- Heatmap tự dựng chỉ có toạ độ từ hai event tuỳ chỉnh `lab_click` và `lab_scroll_milestone` (do mu-plugin WordPress gửi). Event `$autocapture` không có toạ độ nên chỉ góp vào số liệu pageview, session, visitor.
- Nếu một khung 5 phút có hơn 10.000 event, mỗi lần chạy chỉ lấy 10.000 dòng đầu; cần nâng `LIMIT` hoặc rút ngắn khoảng chạy.
- Kiểm tra sức khoẻ: `select * from raw.ingestion_logs order by started_at desc limit 10;`.

---

## 3. `posthog_heatmap_snapshot.json`: Snapshot heatmap gốc (thử nghiệm)

Lưu nguyên dữ liệu heatmap mà PostHog tự tổng hợp, dùng để đối chiếu với heatmap tự dựng ở workflow 2. Không phân tích gì thêm.

```mermaid
flowchart TD
    A["Daily 01:00"] --> C["PostHog: Heatmaps API"]
    B["Manual Trigger"] --> C
    C --> D["Store snapshot (JSON as-is)"]
```

| # | Node | Việc làm |
|---|---|---|
| 1 | Daily 01:00 / Manual Trigger | Lịch cron `0 1 * * *` (giờ `Asia/Ho_Chi_Minh`) hoặc chạy tay. |
| 2 | PostHog: Heatmaps API | `GET /api/projects/{id}/heatmaps/` với `type=click`, `date_from=-1d`, `aggregation=total_count`, `url_pattern=*`. Cần scope `heatmap:read`. |
| 3 | Store snapshot | `raw.ingest_heatmap_snapshot('click', '-1d', payload)`: lưu nguyên JSON vào `raw.posthog_heatmap_snapshots`. |

Điểm cần biết:
- Định dạng phản hồi của endpoint này chưa được kiểm tra với tài khoản PostHog thật. Hãy chạy thủ công một lần, xem kết quả trong Supabase, rồi mới bật lịch.
- Dữ liệu này nằm ở schema `raw` và **không** được đưa vào `core` hay `analytics`.

---

## Quan hệ giữa các workflow

```mermaid
flowchart LR
    W1["1. user_collector"] -- "tạo hành vi thật trên WordPress" --> PH["PostHog"]
    PH -- "HogQL, mỗi 5 phút" --> W2["2. posthog_to_supabase"]
    PH -- "Heatmaps API, hằng ngày" --> W3["3. heatmap_snapshot"]
    W1 --> LAB["lab.*"]
    W2 --> RCA["raw → core → analytics"]
    W3 --> SNAP["raw.posthog_heatmap_snapshots"]
```

Thứ tự thử đề xuất: (1) chạy workflow 1 để sinh dữ liệu → (2) đợi vài phút rồi chạy workflow 2 thủ công và kiểm tra `raw.ingestion_logs` → (3) bật lịch workflow 2 → (4) chạy thử workflow 3 khi đã quen dữ liệu.