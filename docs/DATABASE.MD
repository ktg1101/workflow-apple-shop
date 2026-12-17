# DATABASE_DOCUMENTATION

Tài liệu kiến trúc database của pipeline **WordPress → PostHog → n8n → Supabase PostgreSQL**.

> **Cách tài liệu được tạo và độ tin cậy.** Mọi thông tin cấu trúc (bảng, cột, kiểu, ràng buộc, index, hàm, view, quyền, RLS) được đọc trực tiếp từ `pg_catalog` của một Postgres 16 tạm thời sau khi chạy `supabase/migrations/001_init.sql` và `002_roles.sql` (đã thay mật khẩu giả). Không có thay đổi hay migration nào được chạy trên Supabase thật của bạn. Hai nhãn được dùng: **[Đã xác minh]** = có trong migration/catalog/code; **[Suy luận]** = suy ra từ ngữ cảnh. Mục không xác định được ghi `Unknown / Requires confirmation`.

## Mục lục
- [PART 1 – Database Overview](#part-1-database-overview)
- [PART 2 – Database Flow](#part-2-database-flow)
- [PART 3 – Schema Architecture](#part-3-schema-architecture)
- [PART 4 – Table Documentation](#part-4-table-documentation)
- [PART 5 – Column / Attribute Dictionary](#part-5-column-attribute-dictionary)
- [PART 6 – Relationships & Data Integrity](#part-6-relationships-data-integrity)
- [PART 7 – Data Lifecycle & Security](#part-7-data-lifecycle-security)
- [Final Verification](#final-verification)

## PART 1 – Database Overview

**Vấn đề giải quyết.** Dữ liệu hành vi người dùng trên website WordPress (pageview, click, cuộn trang, đăng ký) nằm trong PostHog. Database này gom dữ liệu đó về PostgreSQL để chuẩn hoá, tổng hợp theo ngày, dựng heatmap vị trí click và độ sâu cuộn, so sánh Desktop/Mobile, và kiểm tra pipeline bằng người dùng giả. [Đã xác minh: mục tiêu nêu trong `Database Heatmap.md` và code migration]

**Nghiệp vụ phục vụ:** thống kê website (pageview, visitor, phiên, chuyển đổi = đăng ký), phân tích tương tác (click, cuộn), heatmap theo ô lưới, và kiểm thử đầu-cuối (lab).

| Hạng mục | Giá trị |
|---|---|
| Công nghệ | PostgreSQL (Supabase); logic bằng PL/pgSQL và SQL thuần; ETL bằng n8n; nguồn PostHog (HogQL) |
| Số schema | **4** (`analytics`, `core`, `lab`, `raw`) |
| Số bảng | **15** |
| Số cột | **133** |
| Số view | **3** |
| Số hàm | **10** (không có trigger, không có procedure) |
| Số sequence (identity) | **6** |
| Database role tạo trong migration | `n8n_etl` (ghi), `bi_reader` (đọc) |

**Nguyên tắc phân chia dữ liệu** (theo mức xử lý, từ gốc đến báo cáo):
1. `raw`: dữ liệu nguyên bản, chưa biến đổi, có thể xử lý lại.
2. `core`: dữ liệu chuẩn hoá, có khoá ngoại, một visitor/trang/phiên/event một dòng.
3. `analytics`: dữ liệu tương tác chi tiết và bảng tổng hợp phục vụ báo cáo.
4. `lab`: dữ liệu thử nghiệm, tách riêng để không lẫn với dữ liệu phân tích thật.

Không dùng schema `public`. Bốn schema trên **không** nên được đưa vào danh sách Exposed schemas của Supabase Data API (xem Part 7).

## PART 2 – Database Flow

| Giai đoạn | Mô tả | Trạng thái |
|---|---|---|
| Data Source | Trình duyệt người dùng trên WordPress; mu-plugin `lab-posthog.php` nạp posthog-js và gửi thêm `lab_click`, `lab_scroll_milestone`. Với dữ liệu thử: Faker + Playwright, WordPress REST `/lab/v1/users`, PostHog Persons API. | [Đã xác minh] |
| Data Collection | posthog-js gửi event lên PostHog. n8n (mỗi 5 phút) truy vấn HogQL theo watermark rồi gọi `raw.ingest_posthog_events`. | [Đã xác minh] |
| Data Validation | Node Code chuẩn hoá hàng HogQL; trong SQL: UUID đúng định dạng, `event`, `distinct_id`, `timestamp` không NULL; trùng `event_uuid` bị bỏ; số liệu nhận/thêm/trùng/loại ghi vào `raw.ingestion_logs`. Dữ liệu số xấu được chuyển bằng `core.try_numeric` (NULL thay vì lỗi). | [Đã xác minh] |
| Data Processing | `core.transform_raw_events` (raw → core + `analytics.page_interactions`), rồi `analytics.refresh_daily_metrics` (tổng hợp theo ngày, xoá rồi ghi lại). | [Đã xác minh] |
| Data Storage | Supabase PostgreSQL: `raw` → `core` → `analytics`; `lab` cho dữ liệu thử. | [Đã xác minh] |
| Data Consumption | View `analytics.v_*` và `lab.v_user_activity`; truy vấn SQL trực tiếp; Metabase (service tuỳ chọn trong `docker-compose.yml`, profile `bi`). Việc Metabase thực sự được dùng: Unknown / Requires confirmation. | [Đã xác minh] / [Suy luận] |

```mermaid
flowchart TD
    WP["WordPress + posthog-js<br/>(pageview, autocapture,<br/>lab_click, lab_scroll_milestone)"] --> PH["PostHog Cloud"]
    FK["Faker"] --> PW["Playwright"] --> WP
    PH -- "HogQL, mỗi 5 phút" --> N8N["n8n: posthog_to_supabase"]
    N8N -- "raw.ingest_posthog_events<br/>(validate + dedupe)" --> RAW[("raw.posthog_events<br/>raw.ingestion_logs<br/>raw.sync_state")]
    RAW -- "core.transform_raw_events" --> CORE[("core.visitors / visitor_aliases<br/>pages / sessions / events")]
    CORE --> PI[("analytics.page_interactions")]
    PI -- "analytics.refresh_daily_metrics" --> AGG[("analytics.daily_page_metrics<br/>daily_heatmap_metrics<br/>daily_scroll_depth")]
    CORE -- "refresh_daily_metrics" --> AGG
    AGG --> V["Views analytics.v_*"] --> BI["Metabase / SQL"]
    PH -- "Heatmaps API, hằng ngày" --> SNAP[("raw.posthog_heatmap_snapshots")]
    N8N2["n8n: user_collector"] -- "lab.ingest_user_run" --> LAB[("lab.runs<br/>lab.user_results")]
    PW --> N8N2
```

## PART 3 – Schema Architecture

### Schema `analytics`

| Mục | Nội dung |
|---|---|
| Business Purpose | Dữ liệu tương tác chi tiết và bảng tổng hợp theo ngày phục vụ báo cáo/heatmap. |
| Data Ownership | n8n (hàm `analytics.refresh_daily_metrics`) [Đã xác minh: quyền ghi chỉ cấp cho `n8n_etl`] |
| Tables (4) | `analytics.daily_heatmap_metrics`, `analytics.daily_page_metrics`, `analytics.daily_scroll_depth`, `analytics.page_interactions` |
| Views | `analytics.v_daily_page_metrics`, `analytics.v_heatmap_grid` |
| Quyền truy cập | `n8n_etl`: đọc/ghi. `bi_reader`: SELECT. |
| Quan hệ với schema khác | Đọc từ `core`; tham chiếu `core.pages`, `core.visitors` bằng FK. |

### Schema `core`

| Mục | Nội dung |
|---|---|
| Business Purpose | Dữ liệu đã chuẩn hoá (visitor, trang, phiên, event) có khoá ngoại. |
| Data Ownership | n8n (hàm `core.transform_raw_events`) [Đã xác minh: quyền ghi chỉ cấp cho `n8n_etl`] |
| Tables (5) | `core.events`, `core.pages`, `core.sessions`, `core.visitor_aliases`, `core.visitors` |
| Views | — |
| Quyền truy cập | `n8n_etl`: đọc/ghi. `bi_reader`: SELECT. |
| Quan hệ với schema khác | Đọc từ `raw`; được `analytics` và `lab.v_user_activity` dùng. |

### Schema `lab`

| Mục | Nội dung |
|---|---|
| Business Purpose | Kết quả chạy thử Faker + Playwright (thay cho CSV). |
| Data Ownership | n8n (workflow `user_collector`) [Đã xác minh: quyền ghi chỉ cấp cho `n8n_etl`] |
| Tables (2) | `lab.runs`, `lab.user_results` |
| Views | `lab.v_user_activity` |
| Quyền truy cập | `n8n_etl`: đọc/ghi. `bi_reader`: SELECT. |
| Quan hệ với schema khác | Độc lập; view `lab.v_user_activity` đọc từ `core`. |

### Schema `raw`

| Mục | Nội dung |
|---|---|
| Business Purpose | Lưu dữ liệu gốc từ PostHog và nhật ký/trạng thái nạp. |
| Data Ownership | n8n (role `n8n_etl`) [Đã xác minh: quyền ghi chỉ cấp cho `n8n_etl`] |
| Tables (4) | `raw.ingestion_logs`, `raw.posthog_events`, `raw.posthog_heatmap_snapshots`, `raw.sync_state` |
| Views | — |
| Quyền truy cập | `n8n_etl`: SELECT/INSERT/UPDATE/DELETE. `bi_reader`: không có quyền (đã xác minh: không có USAGE). |
| Quan hệ với schema khác | Nguồn cho `core`. Không bị `core`/`analytics` tham chiếu bằng FK. |

```mermaid
flowchart LR
    subgraph raw["raw (4 bảng)"]
        raw_posthog_events["posthog_events"]
        raw_ingestion_logs["ingestion_logs"]
        raw_sync_state["sync_state"]
        raw_posthog_heatmap_snapshots["posthog_heatmap_snapshots"]
    end
    subgraph core["core (5 bảng)"]
        core_visitors["visitors"]
        core_visitor_aliases["visitor_aliases"]
        core_pages["pages"]
        core_sessions["sessions"]
        core_events["events"]
    end
    subgraph analytics["analytics (4 bảng)"]
        analytics_page_interactions["page_interactions"]
        analytics_daily_page_metrics["daily_page_metrics"]
        analytics_daily_heatmap_metrics["daily_heatmap_metrics"]
        analytics_daily_scroll_depth["daily_scroll_depth"]
    end
    subgraph lab["lab (2 bảng)"]
        lab_runs["runs"]
        lab_user_results["user_results"]
    end
    raw -- transform --> core --> analytics
    core -. v_user_activity .-> lab
```

Ghi chú: các mũi tên là luồng xử lý (hàm), không phải khoá ngoại. Khoá ngoại thực tế xem Part 6.

## PART 4 – Table Documentation

#### Table: `analytics.daily_heatmap_metrics`

1. **Purpose:** Heatmap click đã gộp theo ô lưới 100×100, ngày, trang và thiết bị.
2. **Business Context:** Dashboard Heatmap Metrics.
3. **Data Source:** `analytics.page_interactions`.
4. **Data Owner:** n8n.
5. **Data Consumers:** View `analytics.v_heatmap_grid`.
6. **Dependencies:** `core.pages` (FK); `core.pages`.
7. **Related Tables:** `analytics.page_interactions`.

#### Table: `analytics.daily_page_metrics`

1. **Purpose:** Chỉ số theo ngày và trang.
2. **Business Context:** Dashboard Website Overview.
3. **Data Source:** `core.events`.
4. **Data Owner:** n8n (`analytics.refresh_daily_metrics`).
5. **Data Consumers:** View `analytics.v_daily_page_metrics`, Metabase/SQL.
6. **Dependencies:** `core.pages` (FK); `core.pages`.
7. **Related Tables:** `analytics.daily_heatmap_metrics`.

#### Table: `analytics.daily_scroll_depth`

1. **Purpose:** Số phiên đạt từng mốc độ sâu cuộn theo ngày, trang, thiết bị.
2. **Business Context:** Dashboard User Behavior.
3. **Data Source:** `analytics.page_interactions` (loại `scroll`).
4. **Data Owner:** n8n.
5. **Data Consumers:** Truy vấn trực tiếp / Metabase (không có view riêng).
6. **Dependencies:** `core.pages` (FK); `core.pages`.
7. **Related Tables:** `analytics.page_interactions`.

#### Table: `analytics.page_interactions`

1. **Purpose:** Một dòng cho mỗi click hoặc mốc cuộn có toạ độ/độ sâu, kèm tỷ lệ chuẩn hoá.
2. **Business Context:** Dữ liệu chi tiết để dựng heatmap vị trí.
3. **Data Source:** `core.events` loại `lab_click`, `lab_scroll_milestone`.
4. **Data Owner:** n8n.
5. **Data Consumers:** Các bảng tổng hợp `daily_heatmap_metrics`, `daily_scroll_depth`.
6. **Dependencies:** `core.pages` (FK), `core.visitors` (FK); `core.pages`, `core.visitors`.
7. **Related Tables:** `core.events` (logic).

#### Table: `core.events`

1. **Purpose:** Event đã chuẩn hoá và liên kết với visitor, phiên, trang.
2. **Business Context:** Nền của mọi thống kê.
3. **Data Source:** `raw.posthog_events`.
4. **Data Owner:** n8n.
5. **Data Consumers:** `analytics.*`, view `lab.v_user_activity`.
6. **Dependencies:** `core.pages` (FK), `core.sessions` (FK), `core.visitors` (FK); `core.visitors`, `core.sessions`, `core.pages`.
7. **Related Tables:** `analytics.page_interactions` (logic qua `event_uuid`).

#### Table: `core.pages`

1. **Purpose:** Danh mục trang đã chuẩn hoá để join và nhóm.
2. **Business Context:** Mọi báo cáo theo trang.
3. **Data Source:** `$current_url` của event.
4. **Data Owner:** n8n.
5. **Data Consumers:** `core.events`, `core.sessions`, `analytics.*`, views.
6. **Dependencies:** `raw.posthog_events`.
7. **Related Tables:** `core.events`, `core.sessions`, `analytics.*`.

#### Table: `core.sessions`

1. **Purpose:** Phiên truy cập: thời gian, visitor, trang đầu tiên, thiết bị.
2. **Business Context:** Đếm phiên, trang đích.
3. **Data Source:** `$session_id` của event.
4. **Data Owner:** n8n.
5. **Data Consumers:** `core.events`, `analytics.daily_page_metrics`.
6. **Dependencies:** `core.pages` (FK), `core.visitors` (FK); `core.visitors`, `core.pages`.
7. **Related Tables:** `core.events`.

#### Table: `core.visitor_aliases`

1. **Purpose:** Nối id ẩn danh trước đăng ký với id định danh sau `identify`, để gộp hành vi một người.
2. **Business Context:** Phân tích hành trình trước và sau đăng ký.
3. **Data Source:** Event `$identify` (`$anon_distinct_id`).
4. **Data Owner:** n8n.
5. **Data Consumers:** View `lab.v_user_activity`.
6. **Dependencies:** `raw.posthog_events`.
7. **Related Tables:** `core.visitors` (logic: `distinct_id`, không có FK).

#### Table: `core.visitors`

1. **Purpose:** Mỗi visitor (distinct_id) một dòng, kèm thiết bị và thời gian xuất hiện.
2. **Business Context:** Đếm visitor duy nhất, phân tích theo thiết bị.
3. **Data Source:** Suy ra từ `raw.posthog_events` bởi `core.transform_raw_events`.
4. **Data Owner:** n8n (hàm transform).
5. **Data Consumers:** `analytics`, view `lab.v_user_activity`, Metabase/SQL.
6. **Dependencies:** `raw.posthog_events` (dữ liệu nguồn).
7. **Related Tables:** `core.sessions`, `core.events`, `analytics.page_interactions`, `core.visitor_aliases` (logic).

#### Table: `lab.runs`

1. **Purpose:** Một dòng cho mỗi lần chạy workflow sinh user thử nghiệm.
2. **Business Context:** Môi trường thử nghiệm (lab), thay cho file CSV.
3. **Data Source:** Workflow `user_collector` qua `lab.ingest_user_run`.
4. **Data Owner:** n8n.
5. **Data Consumers:** Người phát triển / kiểm thử.
6. **Dependencies:** Không.
7. **Related Tables:** `lab.user_results`.

#### Table: `lab.user_results`

1. **Purpose:** Kết quả từng user giả: thông tin Faker, kết quả đăng ký, đối chiếu WordPress và PostHog.
2. **Business Context:** Kiểm tra pipeline đầu-cuối (đăng ký → tracking).
3. **Data Source:** Faker + Playwright + WordPress + PostHog, ghép bởi n8n.
4. **Data Owner:** n8n.
5. **Data Consumers:** View `lab.v_user_activity`.
6. **Dependencies:** `lab.runs` (FK); `lab.runs`.
7. **Related Tables:** `core.visitors` (logic qua email).

#### Table: `raw.ingestion_logs`

1. **Purpose:** Nhật ký mỗi lần nạp: số bản ghi nhận/thêm/trùng/loại và lỗi.
2. **Business Context:** Giám sát chất lượng pipeline.
3. **Data Source:** `raw.ingest_posthog_events` và node `Log error` của workflow.
4. **Data Owner:** n8n.
5. **Data Consumers:** Người vận hành / truy vấn kiểm tra sức khoẻ pipeline.
6. **Dependencies:** Không.
7. **Related Tables:** `raw.posthog_events` (logic), `raw.sync_state`.

#### Table: `raw.posthog_events`

1. **Purpose:** Lưu event PostHog nguyên bản, chưa biến đổi, để có thể xử lý lại bất cứ lúc nào.
2. **Business Context:** Tầng RAW của pipeline Collect → Raw → Core → Analytics.
3. **Data Source:** Workflow n8n `posthog_to_supabase` (HogQL) qua hàm `raw.ingest_posthog_events`.
4. **Data Owner:** n8n (role ghi dữ liệu); không có người dùng cuối.
5. **Data Consumers:** `core.transform_raw_events`.
6. **Dependencies:** Không phụ thuộc bảng nào (liên kết lô nạp bằng `batch_id`, không có FK).
7. **Related Tables:** `raw.ingestion_logs` (logic, qua `batch_id`), `core.events` (qua `event_uuid`).

#### Table: `raw.posthog_heatmap_snapshots`

1. **Purpose:** Lưu nguyên JSON heatmap do PostHog tự tổng hợp, dùng đối chiếu với heatmap tự dựng.
2. **Business Context:** Workflow thử nghiệm `posthog_heatmap_snapshot`.
3. **Data Source:** PostHog Heatmaps API qua `raw.ingest_heatmap_snapshot`.
4. **Data Owner:** n8n.
5. **Data Consumers:** Chưa có thành phần nào đọc tự động (Unknown / Requires confirmation: dự định phân tích sau).
6. **Dependencies:** Không.
7. **Related Tables:** Không có quan hệ.

#### Table: `raw.sync_state`

1. **Purpose:** Lưu watermark để mỗi lần chỉ kéo phần dữ liệu mới (incremental).
2. **Business Context:** Điều khiển cửa sổ truy vấn HogQL.
3. **Data Source:** `raw.ingest_posthog_events`.
4. **Data Owner:** n8n.
5. **Data Consumers:** `raw.get_watermark`.
6. **Dependencies:** Không.
7. **Related Tables:** `raw.ingestion_logs`.

## PART 5 – Column / Attribute Dictionary

Cột *Constraint* gồm PK / FK / UNIQUE / CHECK và index liên quan (IDX); `NOT NULL` thể hiện ở cột *Nullable*. Mọi cột trong catalog đều có mô tả (script sinh tài liệu dừng nếu thiếu).

### `analytics.daily_heatmap_metrics` (7 cột)

| Column | Data Type | Nullable | Default | Constraint | Description |
|---|---|---|---|---|---|
| `metric_date` | `date` | No | — | PK (composite) | Ngày theo giờ Việt Nam. |
| `page_id` | `bigint` | No | — | FK → core.pages.page_id<br>PK (composite) | Trang (FK `core.pages`). |
| `device_type` | `text` | No | `'unknown'::text` | PK (composite) | Loại thiết bị; `unknown` nếu không xác định. Thêm so với thiết kế gốc để so sánh Desktop/Mobile. |
| `interaction_type` | `text` | No | — | PK (composite) | Loại tương tác; hiện chỉ `click` được tổng hợp. |
| `grid_x` | `integer` | No | — | CHECK (((grid_x >= 0) AND (grid_x <= 99)))<br>PK (composite) | Ô lưới ngang 0–99: `floor(x_ratio × 100)`. |
| `grid_y` | `integer` | No | — | CHECK (((grid_y >= 0) AND (grid_y <= 99)))<br>PK (composite) | Ô lưới dọc 0–99: `floor(y_ratio × 100)`. |
| `interaction_count` | `bigint` | No | — | — | Số tương tác rơi vào ô lưới đó. |

### `analytics.daily_page_metrics` (7 cột)

| Column | Data Type | Nullable | Default | Constraint | Description |
|---|---|---|---|---|---|
| `metric_date` | `date` | No | — | PK (composite) | Ngày theo giờ Việt Nam (`Asia/Ho_Chi_Minh`). |
| `page_id` | `bigint` | No | — | FK → core.pages.page_id<br>PK (composite) | Trang (FK `core.pages`). |
| `pageviews` | `bigint` | No | `0` | — | Số event `$pageview`. |
| `unique_visitors` | `bigint` | No | `0` | — | Số visitor khác nhau có event trên trang trong ngày. |
| `sessions` | `bigint` | No | `0` | — | Số phiên khác nhau có event trên trang trong ngày. |
| `clicks` | `bigint` | No | `0` | — | Số event `lab_click`. |
| `conversions` | `bigint` | No | `0` | — | Số event `lab_user_registered` (định nghĩa chuyển đổi hiện tại: đăng ký thành công). |

### `analytics.daily_scroll_depth` (5 cột)

| Column | Data Type | Nullable | Default | Constraint | Description |
|---|---|---|---|---|---|
| `metric_date` | `date` | No | — | PK (composite) | Ngày theo giờ Việt Nam. |
| `page_id` | `bigint` | No | — | FK → core.pages.page_id<br>PK (composite) | Trang (FK `core.pages`). |
| `device_type` | `text` | No | `'unknown'::text` | PK (composite) | Loại thiết bị; `unknown` nếu không xác định. |
| `depth_pct` | `integer` | No | — | PK (composite) | Mốc độ sâu cuộn: 25, 50, 75 hoặc 100. |
| `sessions` | `bigint` | No | — | — | Số phiên đạt mốc đó (đếm khác nhau theo `session_id`). |

### `analytics.page_interactions` (17 cột)

| Column | Data Type | Nullable | Default | Constraint | Description |
|---|---|---|---|---|---|
| `interaction_id` | `bigint` | No | `GENERATED ALWAYS AS IDENTITY` | PK | Khoá tự tăng của một tương tác. |
| `event_uuid` | `uuid` | No | — | UNIQUE<br>IDX `page_interactions_event_uuid_key` | UUID event nguồn (unique). Một event tạo tối đa một tương tác. Không có FK tới `core.events`. |
| `page_id` | `bigint` | Yes | — | FK → core.pages.page_id<br>IDX `idx_interactions_page_date` | Trang xảy ra tương tác (FK `core.pages`). |
| `visitor_id` | `bigint` | Yes | — | FK → core.visitors.visitor_id | Visitor thực hiện (FK `core.visitors`). |
| `session_id` | `text` | Yes | — | — | Mã phiên dạng text. Không có FK tới `core.sessions` (khác với thiết kế trong `Database Heatmap.md`). |
| `device_type` | `text` | Yes | — | — | Loại thiết bị (`$device_type`) tại thời điểm tương tác. |
| `interaction_type` | `text` | No | — | — | `click` (từ `lab_click`) hoặc `scroll` (từ `lab_scroll_milestone`). Không có check constraint. |
| `x` | `numeric` | Yes | — | — | Toạ độ ngang click theo pixel trên toàn trang (`lab_x`). NULL với `scroll`. |
| `y` | `numeric` | Yes | — | — | Toạ độ dọc click theo pixel trên toàn trang (`lab_y`). NULL với `scroll`. |
| `viewport_width` | `integer` | Yes | — | — | Chiều rộng cửa sổ trình duyệt (`lab_vw`), pixel. |
| `viewport_height` | `integer` | Yes | — | — | Chiều cao cửa sổ trình duyệt (`lab_vh`), pixel. |
| `doc_width` | `integer` | Yes | — | — | Chiều rộng toàn bộ tài liệu (`lab_doc_w`), pixel. |
| `doc_height` | `integer` | Yes | — | — | Chiều cao toàn bộ tài liệu (`lab_doc_h`), pixel. |
| `x_ratio` | `numeric` | Yes | — | CHECK (((x_ratio IS NULL) OR ((x_ratio >= (0)::numeric) AND (x_ratio <= (1)::numeric)))) | `x / doc_width`, kẹp trong [0, 0.9999]; NULL nếu thiếu x hoặc doc_width. Check 0..1. |
| `y_ratio` | `numeric` | Yes | — | CHECK (((y_ratio IS NULL) OR ((y_ratio >= (0)::numeric) AND (y_ratio <= (1)::numeric)))) | Với `click`: `y / doc_height` (kẹp [0, 0.9999]). Với `scroll`: độ sâu cuộn 0.25/0.5/0.75/1.0 (`lab_depth_pct / 100`). Check 0..1. |
| `element_selector` | `text` | Yes | — | — | Selector rút gọn của phần tử được click (tối đa 300 ký tự), ví dụ `div.card>a.btn`. NULL với `scroll`. |
| `occurred_at` | `timestamp with time zone` | No | — | IDX `idx_interactions_page_date` | Thời điểm tương tác. |

### `core.events` (8 cột)

| Column | Data Type | Nullable | Default | Constraint | Description |
|---|---|---|---|---|---|
| `event_id` | `bigint` | No | `GENERATED ALWAYS AS IDENTITY` | PK | Khoá thay thế tự tăng của event đã chuẩn hoá. |
| `event_uuid` | `uuid` | No | — | UNIQUE<br>IDX `events_event_uuid_key` | UUID event của PostHog (unique), cùng giá trị với `raw.posthog_events.event_uuid`. |
| `visitor_id` | `bigint` | Yes | — | FK → core.visitors.visitor_id<br>IDX `idx_events_visitor` | Visitor phát sinh event (FK `core.visitors`, join theo `distinct_id`). |
| `session_id` | `text` | Yes | — | FK → core.sessions.session_id | Phiên của event (FK `core.sessions`); NULL nếu event không có `$session_id`. |
| `page_id` | `bigint` | Yes | — | FK → core.pages.page_id<br>IDX `idx_events_page` | Trang của event (FK `core.pages`); NULL nếu không có `$current_url`. |
| `event_name` | `text` | No | — | IDX `idx_events_name` | Tên event. |
| `occurred_at` | `timestamp with time zone` | No | — | IDX `idx_events_name`<br>IDX `idx_events_timestamp` | Thời điểm xảy ra. |
| `properties` | `jsonb` | No | `'{}'::jsonb` | — | Bản sao JSON properties của event. |

### `core.pages` (5 cột)

| Column | Data Type | Nullable | Default | Constraint | Description |
|---|---|---|---|---|---|
| `page_id` | `bigint` | No | `GENERATED ALWAYS AS IDENTITY` | PK | Khoá thay thế tự tăng của trang. |
| `page_url` | `text` | No | — | UNIQUE<br>IDX `pages_page_url_key` | URL đã chuẩn hoá (`core.normalize_url`): bỏ fragment, bỏ tham số theo dõi, chỉ giữ `p`, `page_id`, `cat`, `tag`, `paged`, bỏ dấu `/` cuối. Unique. |
| `page_host` | `text` | Yes | — | — | Host lấy từ URL. |
| `page_path` | `text` | No | — | — | Phần đường dẫn (kèm query giữ lại) của URL; `/` cho trang chủ. |
| `page_title` | `text` | Yes | — | — | Tiêu đề trang. Unknown / Requires confirmation: pipeline hiện tại không điền cột này (luôn NULL). |

### `core.sessions` (6 cột)

| Column | Data Type | Nullable | Default | Constraint | Description |
|---|---|---|---|---|---|
| `session_id` | `text` | No | — | PK | Mã phiên (`$session_id` của PostHog), khoá chính dạng text. |
| `visitor_id` | `bigint` | Yes | — | FK → core.visitors.visitor_id | Visitor của event đầu tiên trong phiên (FK `core.visitors`). |
| `started_at` | `timestamp with time zone` | No | — | — | Event sớm nhất của phiên. |
| `ended_at` | `timestamp with time zone` | No | — | — | Event muộn nhất của phiên. |
| `landing_page_id` | `bigint` | Yes | — | FK → core.pages.page_id | Trang của event đầu tiên có URL trong phiên (FK `core.pages`). |
| `device_type` | `text` | Yes | — | — | Loại thiết bị của phiên (`$device_type` đầu tiên có giá trị). |

### `core.visitor_aliases` (3 cột)

| Column | Data Type | Nullable | Default | Constraint | Description |
|---|---|---|---|---|---|
| `alias_distinct_id` | `text` | No | — | PK | Id ẩn danh cũ (`$anon_distinct_id`) của một lần `$identify`. Khoá chính. |
| `distinct_id` | `text` | No | — | IDX `ix_aliases_distinct` | Id sau khi định danh (thường là email) mà alias trỏ tới. |
| `linked_at` | `timestamp with time zone` | No | `now()` | — | Thời điểm dòng alias được tạo lần đầu (không cập nhật khi alias bị ghi đè). |

### `core.visitors` (8 cột)

| Column | Data Type | Nullable | Default | Constraint | Description |
|---|---|---|---|---|---|
| `visitor_id` | `bigint` | No | `GENERATED ALWAYS AS IDENTITY` | PK | Khoá thay thế tự tăng của visitor. |
| `distinct_id` | `text` | No | — | UNIQUE<br>IDX `visitors_distinct_id_key` | Định danh visitor của PostHog (unique). Có thể là email sau `identify`. |
| `email` | `text` | Yes | — | — | Email lấy từ `properties.$set.email` của event gần nhất có giá trị. NULL nếu chưa từng `identify`. |
| `first_seen_at` | `timestamp with time zone` | No | — | — | Event sớm nhất đã thấy của visitor. |
| `last_seen_at` | `timestamp with time zone` | No | — | — | Event muộn nhất đã thấy của visitor. |
| `device_type` | `text` | Yes | — | — | Loại thiết bị (`$device_type`) ở event gần nhất có giá trị, ví dụ Desktop/Mobile. |
| `browser` | `text` | Yes | — | — | Trình duyệt (`$browser`) ở event gần nhất có giá trị. |
| `operating_system` | `text` | Yes | — | — | Hệ điều hành (`$os`) ở event gần nhất có giá trị. |

### `lab.runs` (11 cột)

| Column | Data Type | Nullable | Default | Constraint | Description |
|---|---|---|---|---|---|
| `run_id` | `uuid` | No | `gen_random_uuid()` | PK | Mã một lần chạy workflow `user_collector` (UUID). |
| `started_at` | `timestamp with time zone` | No | `now()` | — | Thời điểm bắt đầu (từ payload hoặc lúc ghi). |
| `finished_at` | `timestamp with time zone` | Yes | — | — | Lần ghi/cập nhật gần nhất. |
| `requested_users` | `integer` | Yes | — | — | Số user được Faker sinh ra. |
| `registered` | `integer` | Yes | — | — | Số user đăng ký thành công. |
| `failed` | `integer` | Yes | — | — | Số user không đăng ký được (gồm `not_run`, `failed`, `error`). |
| `tracking_ok` | `integer` | Yes | — | — | Số user mà Playwright xác nhận đã gửi event tới PostHog. |
| `wp_users_found` | `integer` | Yes | — | — | Số user WordPress trả về từ REST route `/lab/v1/users`. |
| `ph_persons_found` | `integer` | Yes | — | — | Số person PostHog trả về (tối đa 100 do `limit`). |
| `duration_sec` | `numeric` | Yes | — | — | Thời gian Playwright chạy (giây). |
| `meta` | `jsonb` | Yes | — | — | JSON nguyên bản của khối `run` trong payload (gồm `n8n_execution_id`). |

### `lab.user_results` (27 cột)

| Column | Data Type | Nullable | Default | Constraint | Description |
|---|---|---|---|---|---|
| `run_id` | `uuid` | No | — | FK → lab.runs.run_id ON DELETE CASCADE<br>PK (composite) | Lần chạy chứa dòng này (FK `lab.runs`, `ON DELETE CASCADE`). |
| `email` | `text` | No | — | PK (composite)<br>IDX `ix_lab_results_email` | Email user (viết thường). Cùng `run_id` tạo thành khoá chính. |
| `username` | `text` | Yes | — | — | Tên đăng nhập sinh bởi Faker. |
| `first_name` | `text` | Yes | — | — | Tên (dữ liệu giả). |
| `last_name` | `text` | Yes | — | — | Họ (dữ liệu giả). |
| `phone` | `text` | Yes | — | — | Số điện thoại (dữ liệu giả). |
| `city` | `text` | Yes | — | — | Thành phố (dữ liệu giả). |
| `job` | `text` | Yes | — | — | Nghề nghiệp (dữ liệu giả). |
| `birthdate` | `date` | Yes | — | — | Ngày sinh (dữ liệu giả). |
| `persona` | `text` | Yes | — | — | Nhóm hành vi: reader / explorer / buyer; quyết định độ sâu cuộn. |
| `device` | `text` | Yes | — | — | Thiết bị giả lập: desktop hoặc mobile. |
| `plan` | `text` | Yes | — | — | Gói giả định: free / pro / enterprise. |
| `utm_source` | `text` | Yes | — | — | Nguồn UTM gán cho user (có thể NULL). |
| `utm_campaign` | `text` | Yes | — | — | Chiến dịch UTM gán cho user (có thể NULL). |
| `register_status` | `text` | Yes | — | — | Kết quả đăng ký: `registered`, `failed`, `error`, `unknown` hoặc `not_run`. |
| `register_error` | `text` | Yes | — | — | Thông báo lỗi khi đăng ký thất bại. |
| `pages_visited` | `integer` | Yes | — | — | Số trang Playwright đã mở. |
| `interactions_sent` | `integer` | Yes | — | — | Số click mô phỏng đã thực hiện (cột nguồn `interactions`). |
| `posthog_loaded` | `boolean` | Yes | — | — | `true` nếu posthog-js tải xong trong trang. |
| `tracking_ok` | `boolean` | Yes | — | — | `true` nếu số request PostHog thành công ≥ số trang đã mở. |
| `wp_user_id` | `bigint` | Yes | — | — | ID user trong WordPress (NULL nếu không tìm thấy). |
| `wp_registered` | `timestamp with time zone` | Yes | — | — | Thời điểm đăng ký trong WordPress (UTC). |
| `wp_role` | `text` | Yes | — | — | Role WordPress, nhiều role nối bằng `\|`. |
| `posthog_person_id` | `text` | Yes | — | — | UUID person trong PostHog nếu khớp (theo email hoặc distinct_id). |
| `posthog_created_at` | `timestamp with time zone` | Yes | — | — | Thời điểm tạo person trong PostHog. |
| `posthog_distinct_ids` | `text` | Yes | — | — | Các distinct_id của person, nối bằng `\|`. |
| `collected_at` | `timestamp with time zone` | No | `now()` | — | Thời điểm dòng được ghi vào Supabase. |

### `raw.ingestion_logs` (12 cột)

| Column | Data Type | Nullable | Default | Constraint | Description |
|---|---|---|---|---|---|
| `batch_id` | `uuid` | No | `gen_random_uuid()` | PK | Mã lô nạp, sinh tự động bằng `gen_random_uuid()`. |
| `source` | `text` | No | — | — | Nguồn dữ liệu, hiện dùng `posthog_hogql`. |
| `status` | `text` | No | `'running'::text` | — | Trạng thái lô: `running`, `success` hoặc `error` (không có check constraint; giá trị do code đặt). |
| `window_start` | `timestamp with time zone` | Yes | — | — | Đầu cửa sổ thời gian của truy vấn HogQL (đã trừ phần đọc chồng). |
| `window_end` | `timestamp with time zone` | Yes | — | — | Cuối cửa sổ thời gian của truy vấn; cũng là mốc watermark mới. |
| `started_at` | `timestamp with time zone` | No | `now()` | — | Thời điểm bắt đầu lô. |
| `finished_at` | `timestamp with time zone` | Yes | — | — | Thời điểm kết thúc lô; NULL khi đang chạy. |
| `records_received` | `integer` | No | `0` | — | Số event nhận được trong mảng JSON đầu vào. |
| `records_inserted` | `integer` | No | `0` | — | Số event thực sự được thêm vào `raw.posthog_events`. |
| `records_duplicate` | `integer` | No | `0` | — | Số event hợp lệ nhưng đã tồn tại (trùng `event_uuid`). |
| `records_rejected` | `integer` | No | `0` | — | Số event bị loại vì thiếu trường bắt buộc hoặc UUID sai định dạng. |
| `error_message` | `text` | Yes | — | — | Nội dung lỗi (workflow ghi khi lỗi: thông báo + node lỗi). NULL khi thành công. |

### `raw.posthog_events` (9 cột)

| Column | Data Type | Nullable | Default | Constraint | Description |
|---|---|---|---|---|---|
| `id` | `bigint` | No | `GENERATED ALWAYS AS IDENTITY` | PK<br>IDX `ix_raw_events_unprocessed` (partial) | Khoá nội bộ tự tăng của dòng raw; dùng để xử lý theo thứ tự (`order by id`) và đánh dấu đã xử lý. |
| `event_uuid` | `uuid` | No | — | IDX `ux_raw_events_uuid` | UUID của event do PostHog cấp. Khoá chống trùng (unique index `ux_raw_events_uuid`). |
| `event_name` | `text` | No | — | — | Tên event, ví dụ `$pageview`, `$autocapture`, `lab_click`. |
| `distinct_id` | `text` | No | — | — | Định danh visitor của PostHog. Là id ẩn danh trước `identify`, và là email sau `identify` (theo workflow/tracker hiện tại). |
| `occurred_at` | `timestamp with time zone` | No | — | IDX `ix_raw_events_occurred` | Thời điểm event xảy ra theo PostHog (`timestamp`), múi giờ UTC lưu bằng timestamptz. |
| `received_at` | `timestamp with time zone` | No | `now()` | — | Thời điểm dòng được ghi vào Supabase. |
| `properties` | `jsonb` | No | `'{}'::jsonb` | — | JSON nguyên bản các properties của event (không biến đổi). |
| `processed` | `boolean` | No | `false` | — | `false` = chưa chuyển sang `core`; hàm `core.transform_raw_events` đặt `true` sau khi xử lý. |
| `batch_id` | `uuid` | Yes | — | — | Mã lô nạp (`raw.ingestion_logs.batch_id`) đã đưa dòng này vào. Không có foreign key (đã xác minh). |

### `raw.posthog_heatmap_snapshots` (5 cột)

| Column | Data Type | Nullable | Default | Constraint | Description |
|---|---|---|---|---|---|
| `snapshot_id` | `bigint` | No | `GENERATED ALWAYS AS IDENTITY` | PK | Khoá tự tăng của snapshot. |
| `captured_at` | `timestamp with time zone` | No | `now()` | — | Thời điểm lưu snapshot. |
| `heatmap_type` | `text` | No | — | — | Loại heatmap đã gọi API (hiện workflow dùng `click`). |
| `date_from` | `text` | Yes | — | — | Tham số `date_from` đã gửi cho API (ví dụ `-1d`), lưu dạng text. |
| `payload` | `jsonb` | No | — | — | JSON phản hồi nguyên bản của endpoint heatmaps của PostHog. |

### `raw.sync_state` (3 cột)

| Column | Data Type | Nullable | Default | Constraint | Description |
|---|---|---|---|---|---|
| `source` | `text` | No | — | PK | Tên nguồn đồng bộ (khoá chính), ví dụ `posthog_hogql`. |
| `watermark` | `timestamp with time zone` | No | — | — | Mốc thời gian đã đồng bộ đến. Chỉ tăng (`greatest`). |
| `updated_at` | `timestamp with time zone` | No | `now()` | — | Lần cập nhật watermark gần nhất. |

## PART 6 – Relationships & Data Integrity

### 6.1 Khoá chính

| Bảng | Primary Key |
|---|---|
| `analytics.daily_heatmap_metrics` | (metric_date, page_id, device_type, interaction_type, grid_x, grid_y) |
| `analytics.daily_page_metrics` | (metric_date, page_id) |
| `analytics.daily_scroll_depth` | (metric_date, page_id, device_type, depth_pct) |
| `analytics.page_interactions` | (interaction_id) |
| `core.events` | (event_id) |
| `core.pages` | (page_id) |
| `core.sessions` | (session_id) |
| `core.visitor_aliases` | (alias_distinct_id) |
| `core.visitors` | (visitor_id) |
| `lab.runs` | (run_id) |
| `lab.user_results` | (run_id, email) |
| `raw.ingestion_logs` | (batch_id) |
| `raw.posthog_events` | (id) |
| `raw.posthog_heatmap_snapshots` | (snapshot_id) |
| `raw.sync_state` | (source) |

### 6.2 Khoá ngoại (11)

| # | Bảng | Cột | Tham chiếu | Hành vi khi xoá | Bắt buộc? |
|---|---|---|---|---|---|
| 1 | `analytics.daily_heatmap_metrics` | `page_id` | `core.pages.page_id` | NO ACTION (mặc định) | Có (NOT NULL) |
| 2 | `analytics.daily_page_metrics` | `page_id` | `core.pages.page_id` | NO ACTION (mặc định) | Có (NOT NULL) |
| 3 | `analytics.daily_scroll_depth` | `page_id` | `core.pages.page_id` | NO ACTION (mặc định) | Có (NOT NULL) |
| 4 | `analytics.page_interactions` | `page_id` | `core.pages.page_id` | NO ACTION (mặc định) | Không (nullable) |
| 5 | `analytics.page_interactions` | `visitor_id` | `core.visitors.visitor_id` | NO ACTION (mặc định) | Không (nullable) |
| 6 | `core.events` | `page_id` | `core.pages.page_id` | NO ACTION (mặc định) | Không (nullable) |
| 7 | `core.events` | `session_id` | `core.sessions.session_id` | NO ACTION (mặc định) | Không (nullable) |
| 8 | `core.events` | `visitor_id` | `core.visitors.visitor_id` | NO ACTION (mặc định) | Không (nullable) |
| 9 | `core.sessions` | `landing_page_id` | `core.pages.page_id` | NO ACTION (mặc định) | Không (nullable) |
| 10 | `core.sessions` | `visitor_id` | `core.visitors.visitor_id` | NO ACTION (mặc định) | Không (nullable) |
| 11 | `lab.user_results` | `run_id` | `lab.runs.run_id` | ON DELETE CASCADE | Có (NOT NULL) |

### 6.3 Cardinality

- **One-to-Many:** `core.visitors` → `core.sessions`; `core.visitors` → `core.events`; `core.sessions` → `core.events`; `core.pages` → `core.events`; `core.pages` → `core.sessions` (trang đích); `core.pages` → `analytics.page_interactions`; `core.visitors` → `analytics.page_interactions`; `core.pages` → từng bảng `analytics.daily_*`; `lab.runs` → `lab.user_results`.
- **One-to-One (logic, không bắt buộc bằng FK):** `core.events.event_uuid` ↔ `analytics.page_interactions.event_uuid` (mỗi event tối đa một tương tác); `core.events.event_uuid` ↔ `raw.posthog_events.event_uuid`.
- **Many-to-Many:** không có bảng nối. Quan hệ visitor ↔ id ẩn danh nhiều-một thể hiện qua `core.visitor_aliases` (logic).
- **Quan hệ logic không có FK [Đã xác minh]:** `raw.posthog_events.batch_id` → `raw.ingestion_logs.batch_id`; `analytics.page_interactions.session_id` → `core.sessions.session_id`; `core.visitor_aliases.distinct_id` → `core.visitors.distinct_id`.

### 6.4 Unique và Check constraints

| Bảng | Loại | Định nghĩa |
|---|---|---|
| `analytics.daily_heatmap_metrics` | CHECK | `CHECK (((grid_x >= 0) AND (grid_x <= 99)))` |
| `analytics.daily_heatmap_metrics` | CHECK | `CHECK (((grid_y >= 0) AND (grid_y <= 99)))` |
| `analytics.page_interactions` | CHECK | `CHECK (((x_ratio IS NULL) OR ((x_ratio >= (0)::numeric) AND (x_ratio <= (1)::numeric))))` |
| `analytics.page_interactions` | CHECK | `CHECK (((y_ratio IS NULL) OR ((y_ratio >= (0)::numeric) AND (y_ratio <= (1)::numeric))))` |
| `analytics.page_interactions` | UNIQUE | `UNIQUE (event_uuid)` |
| `core.events` | UNIQUE | `UNIQUE (event_uuid)` |
| `core.pages` | UNIQUE | `UNIQUE (page_url)` |
| `core.visitors` | UNIQUE | `UNIQUE (distinct_id)` |

Unique index không thuộc constraint: `ux_raw_events_uuid` trên `raw.posthog_events`.

### 6.5 Toàn vẹn tham chiếu

- Thứ tự trong `core.transform_raw_events` (visitors → pages → sessions → events → interactions) bảo đảm FK luôn có dòng cha khi chèn.
- Không có FK `ON DELETE CASCADE` ngoại trừ `lab.user_results.run_id`. Xoá dòng ở `core.*` khi còn dòng con sẽ bị chặn (NO ACTION).
- Dữ liệu số xấu từ client (`lab_x` không phải số, `doc_width = 0`) cho ra `x_ratio`/`y_ratio` = NULL, nên không vi phạm check 0..1 và không làm hỏng cả lô. [Đã xác minh bằng test]

### 6.6 ER Diagram

```mermaid
erDiagram
    core_pages ||--o{ analytics_daily_heatmap_metrics : "page_id"
    core_pages ||--o{ analytics_daily_page_metrics : "page_id"
    core_pages ||--o{ analytics_daily_scroll_depth : "page_id"
    core_pages |o--o{ analytics_page_interactions : "page_id"
    core_visitors |o--o{ analytics_page_interactions : "visitor_id"
    core_pages |o--o{ core_events : "page_id"
    core_sessions |o--o{ core_events : "session_id"
    core_visitors |o--o{ core_events : "visitor_id"
    core_pages |o--o{ core_sessions : "landing_page_id"
    core_visitors |o--o{ core_sessions : "visitor_id"
    lab_runs ||--o{ lab_user_results : "run_id"
    analytics_daily_heatmap_metrics {
        date metric_date PK
        bigint page_id PK, FK
        text device_type PK
        text interaction_type PK
        integer grid_x PK
        integer grid_y PK
    }
    analytics_daily_page_metrics {
        date metric_date PK
        bigint page_id PK, FK
    }
    analytics_daily_scroll_depth {
        date metric_date PK
        bigint page_id PK, FK
        text device_type PK
        integer depth_pct PK
    }
    analytics_page_interactions {
        bigint interaction_id PK
        bigint page_id FK
        bigint visitor_id FK
    }
    core_events {
        bigint event_id PK
        bigint visitor_id FK
        text session_id FK
        bigint page_id FK
    }
    core_pages {
        bigint page_id PK
    }
    core_sessions {
        text session_id PK
        bigint visitor_id FK
        bigint landing_page_id FK
    }
    core_visitor_aliases {
        text alias_distinct_id PK
    }
    core_visitors {
        bigint visitor_id PK
    }
    lab_runs {
        uuid run_id PK
    }
    lab_user_results {
        uuid run_id PK, FK
        text email PK
    }
    raw_ingestion_logs {
        uuid batch_id PK
    }
    raw_posthog_events {
        bigint id PK
    }
    raw_posthog_heatmap_snapshots {
        bigint snapshot_id PK
    }
    raw_sync_state {
        text source PK
    }
```

Sơ đồ chỉ vẽ cột khoá. Quan hệ logic không có FK (mục 6.3) không được vẽ.

### 6.7 Hàm và View

| Hàm | Tham số | Trả về | Vai trò |
|---|---|---|---|
| `analytics.day_start` | `p_day date` | `timestamp with time zone` | Đổi một ngày (giờ Việt Nam) thành mốc `timestamptz` đầu ngày. |
| `analytics.local_date` | `p_ts timestamp with time zone` | `date` | Đổi `timestamptz` thành ngày theo giờ Việt Nam. |
| `analytics.refresh_daily_metrics` | `p_from date, p_to date` | `jsonb` | Tổng hợp theo ngày (xoá rồi ghi lại khoảng ngày). Được n8n gọi. |
| `core.normalize_url` | `p_url text` | `text` | Chuẩn hoá URL (bỏ fragment và tham số theo dõi; giữ `p`, `page_id`, `cat`, `tag`, `paged`). |
| `core.transform_raw_events` | `p_limit integer` | `jsonb` | Chuyển dòng chưa xử lý từ raw sang core và `analytics.page_interactions`. Được n8n gọi. |
| `core.try_numeric` | `p_text text` | `numeric` | Ép text sang numeric, trả NULL thay vì lỗi. |
| `lab.ingest_user_run` | `p jsonb` | `jsonb` | Lưu một lần chạy user giả (runs + user_results). Được n8n gọi. |
| `raw.get_watermark` | `p_source text, p_default_hours integer` | `timestamp with time zone` | Trả về watermark của nguồn (mặc định lùi 24 giờ). |
| `raw.ingest_heatmap_snapshot` | `p_type text, p_date_from text, p_payload jsonb` | `bigint` | Lưu JSON heatmap gốc của PostHog. |
| `raw.ingest_posthog_events` | `p_events jsonb, p_window_start timestamp with time zone, p_window_end timestamp with time zone, p_source text` | `jsonb` | Nạp mảng event JSON vào raw: validate, loại trùng, ghi log, cập nhật watermark. Được n8n gọi. |

| View | Nguồn | Mục đích |
|---|---|---|
| `analytics.v_daily_page_metrics` | `analytics.daily_page_metrics` ⨝ `core.pages` | Chỉ số theo ngày kèm host/path dễ đọc. |
| `analytics.v_heatmap_grid` | `analytics.daily_heatmap_metrics` ⨝ `core.pages` | Lưới heatmap kèm host/path, dùng cho Metabase. |
| `lab.v_user_activity` | `lab.user_results`, `core.visitor_aliases`, `core.visitors`, `core.events` | Số pageview/click/cuộn/đăng ký của từng user giả, gộp cả id ẩn danh. |

Hàm đều `SECURITY INVOKER` (migration không dùng `SECURITY DEFINER`). Không có trigger, không có stored procedure.

Ví dụ truy vấn:

```sql
-- Top ô click của trang chủ, riêng Mobile, 7 ngày gần nhất
select grid_x, grid_y, sum(interaction_count) as clicks
from analytics.v_heatmap_grid
where page_path = '/' and device_type = 'Mobile'
  and metric_date >= (now() at time zone 'Asia/Ho_Chi_Minh')::date - 7
group by 1, 2 order by clicks desc limit 20;
```

## PART 7 – Data Lifecycle & Security

### 7.1 Vòng đời dữ liệu

| Bảng | Create | Update | Delete |
|---|---|---|---|
| `analytics.daily_heatmap_metrics` | `analytics.refresh_daily_metrics` | Như trên | Như trên |
| `analytics.daily_page_metrics` | `analytics.refresh_daily_metrics` | Không (xoá rồi ghi lại cả khoảng ngày) | Hàm tự xoá khoảng ngày trước khi ghi lại |
| `analytics.daily_scroll_depth` | `analytics.refresh_daily_metrics` | Như trên | Như trên |
| `analytics.page_interactions` | `core.transform_raw_events` (bỏ qua trùng) | Không | Không có |
| `core.events` | `core.transform_raw_events` (bỏ qua trùng) | Không | Không có |
| `core.pages` | `core.transform_raw_events` (bỏ qua nếu đã có) | Không (kể cả `page_title`) | Không có |
| `core.sessions` | `core.transform_raw_events` (upsert) | Cùng hàm (mở rộng khoảng thời gian) | Không có |
| `core.visitor_aliases` | `core.transform_raw_events` (upsert) | Cùng hàm (ghi đè `distinct_id`) | Không có |
| `core.visitors` | `core.transform_raw_events` (upsert) | Cùng hàm (mở rộng first/last seen, ưu tiên giá trị mới không NULL) | Không có |
| `lab.runs` | `lab.ingest_user_run` (upsert theo `run_id`) | Cùng hàm | Không có (xoá tay sẽ cascade `lab.user_results`) |
| `lab.user_results` | `lab.ingest_user_run` | Không (xoá và ghi lại toàn bộ dòng của run) | Hàm xoá dòng của run trước khi ghi lại; cascade khi xoá `lab.runs` |
| `raw.ingestion_logs` | `raw.ingest_posthog_events`; node `Log error` (insert trực tiếp) | Cùng hàm cập nhật `running` → `success` | Không có |
| `raw.posthog_events` | `raw.ingest_posthog_events` (insert, bỏ qua trùng) | Chỉ cột `processed` (do `core.transform_raw_events`) | Không có (chưa có retention) |
| `raw.posthog_heatmap_snapshots` | `raw.ingest_heatmap_snapshot` | Không | Không có |
| `raw.sync_state` | `raw.ingest_posthog_events` (upsert) | Cùng hàm (watermark chỉ tăng) | Không có |

- **Read:** n8n (hàm và workflow), view `analytics.v_*`, `lab.v_user_activity`, người dùng `bi_reader` (không đọc được `raw`).
- **Archive / Retention:** không có cấu hình trong migration. `raw.posthog_events` sẽ tăng không giới hạn. [Đã xác minh: không có]. Khuyến nghị cân nhắc retention hoặc partition theo `occurred_at` khi dữ liệu lớn.
- **Backup / Recovery:** không cấu hình trong migration (Supabase có cơ chế sao lưu theo gói dịch vụ). Unknown / Requires confirmation: gói và lịch backup của project của bạn.

### 7.2 Database roles và quyền (đã xác minh trên catalog)

| Role | Schema USAGE | Quyền bảng |
|---|---|---|
| `n8n_etl` | `raw`, `core`, `analytics`, `lab` | SELECT, INSERT, UPDATE, DELETE trên mọi bảng; USAGE/SELECT sequence; EXECUTE hàm (kèm default privileges cho đối tượng mới) |
| `bi_reader` | `core`, `analytics`, `lab` | SELECT trên `core`, `analytics`, `lab` (không có `raw`) |
| `anon` | không có | Đã `REVOKE ALL` |
| `authenticated` | không có | Đã `REVOKE ALL` |

Mật khẩu hai role trong `002_roles.sql` là placeholder `CHANGE_ME_*` và phải đổi trước khi chạy.

### 7.3 Row Level Security (RLS)

**Kết quả đã xác minh: RLS không bật trên cả 15/15 bảng và có 0 policy.** Migration không chứa `ENABLE ROW LEVEL SECURITY` hay `CREATE POLICY`.

Ý nghĩa và rủi ro:
- Thiết lập hiện tại bảo vệ dữ liệu bằng **phân quyền** (thu hồi quyền của `anon`/`authenticated`, các role này không có USAGE trên 4 schema) và việc **không expose** schema qua Data API, không bằng RLS.
- Tuỳ chọn Supabase "Enable RLS on new tables automatically" ghi trong project instructions chỉ áp dụng cho schema `public` (theo mô tả của chính tuỳ chọn). [Suy luận] Vì vậy bảng ở `raw/core/analytics/lab` không tự bật RLS.
- Nếu về sau một trong bốn schema bị thêm vào Exposed schemas, hoặc cấp quyền lại cho `anon`/`authenticated`, dữ liệu sẽ truy cập được qua API mà không có lớp RLS nào chặn. Khuyến nghị (chưa thực hiện, chờ bạn xác nhận): bật RLS trên tất cả bảng như lớp bảo vệ bổ sung (không cần policy: mặc định từ chối với `anon`/`authenticated`; role `postgres`/`service_role` vẫn bypass).
- **Unknown / Requires confirmation:** cấu hình thật trên Supabase của bạn (Exposed schemas, quyền hiện tại, đã chạy `002_roles.sql` hay chưa). Tài liệu này dựa trên migration, không dựa trên database đang chạy.
- Nếu n8n đăng nhập bằng role `postgres.<project-ref>` thay vì `n8n_etl.<project-ref>` (như trong file `.env` bạn đã gửi), kết nối đó có quyền cao và **bỏ qua** các hạn chế ở mục 7.2. [Đã xác minh từ tên user trong `.env`]

### 7.4 Dữ liệu nhạy cảm

| Vị trí | Loại dữ liệu | Ghi chú |
|---|---|---|
| `core.visitors.email`, `core.visitors.distinct_id` | Email thật của người dùng (distinct_id = email sau `identify`) | PII nếu dùng cho người thật |
| `core.visitor_aliases.distinct_id` | Email | PII |
| `raw.posthog_events.properties`, `core.events.properties` | JSON nguyên bản; có thể chứa email (`$set`), URL kèm query, thuộc tính địa lý/IP do PostHog gắn | [Suy luận] nội dung cụ thể phụ thuộc cấu hình PostHog |
| `analytics.page_interactions.element_selector`, `lab_text` trong properties | Selector và tối đa 50 ký tự văn bản của phần tử được click (không lấy với ô nhập liệu) | Có thể chứa chữ trên giao diện |
| `lab.user_results` (email, họ tên, điện thoại, ngày sinh, thành phố, nghề) | Dữ liệu **giả** từ Faker | Không phải PII thật nếu chỉ dùng cho lab |

Mật khẩu, thẻ thanh toán và token API **không** được lưu trong database này. [Đã xác minh: không có cột nào dành cho chúng]

### 7.5 Ví dụ kiểm tra bảo mật

```sql
-- Bảng nào chưa bật RLS
select n.nspname, c.relname, c.relrowsecurity
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname in ('raw','core','analytics','lab') and c.relkind = 'r';

-- Schema nào đang được expose cho API (chạy trên Supabase thật)
select * from pg_settings where name = 'pgrst.db_schemas';
```

## Final Verification

| Hạng mục | Catalog (thực tế) | Tài liệu | Kết quả |
|---|---|---|---|
| Số schema | 4 | 4 | Khớp |
| Số bảng | 15 | 15 (`raw` 4, `core` 5, `analytics` 4, `lab` 2) | Khớp |
| Số cột | 133 | 133 | Khớp |
| Foreign key | 11 | 11 | Khớp |
| Tổng constraint (PK/FK/UNIQUE/CHECK) | 34 | hiển thị ở Part 5 và 6 | Đọc từ catalog, chưa đối chiếu độc lập |
| Index | 29 | hiển thị theo cột ở Part 5 | Đọc từ catalog, chưa đối chiếu độc lập |
| Hàm / View / Trigger | 10 / 3 / 0 | 10 / 3 / 0 | Khớp |
| RLS policy | 0 | 0 | Cùng nguồn catalog; migration cũng không có `CREATE POLICY` (đã grep) |

Số cột theo bảng:

| Bảng | Catalog | Tài liệu |
|---|---|---|
| `analytics.daily_heatmap_metrics` | 7 | 7 |
| `analytics.daily_page_metrics` | 7 | 7 |
| `analytics.daily_scroll_depth` | 5 | 5 |
| `analytics.page_interactions` | 17 | 17 |
| `core.events` | 8 | 8 |
| `core.pages` | 5 | 5 |
| `core.sessions` | 6 | 6 |
| `core.visitor_aliases` | 3 | 3 |
| `core.visitors` | 8 | 8 |
| `lab.runs` | 11 | 11 |
| `lab.user_results` | 27 | 27 |
| `raw.ingestion_logs` | 12 | 12 |
| `raw.posthog_events` | 9 | 9 |
| `raw.posthog_heatmap_snapshots` | 5 | 5 |
| `raw.sync_state` | 3 | 3 |

Đối chiếu bổ sung: số `CREATE TABLE` trong `001_init.sql` = số bảng trong catalog (15).

### Thành phần chưa xác định được (Unknown / Requires confirmation)

1. Cấu hình thật trên Supabase: Exposed schemas, quyền hiện tại, `002_roles.sql` đã chạy chưa.
2. `core.pages.page_title`: không có cơ chế điền; luôn NULL.
3. Ngưỡng và cách tính "bounce/exit", và định nghĩa conversion ngoài `lab_user_registered` (chưa có).
4. Việc Metabase được dùng thật và có dashboard nào.
5. Chính sách backup, retention, archive.
6. Định dạng phản hồi của endpoint PostHog Heatmaps nên chưa thể mô tả cấu trúc bên trong `raw.posthog_heatmap_snapshots.payload`.

### Phần chưa được tài liệu hoá / khác biệt so với `Database Heatmap.md`

- Không có `FK` ở `analytics.page_interactions.session_id` và `raw.posthog_events.batch_id` (tài liệu thiết kế ghi FK cho cột đầu).
- `daily_heatmap_metrics` có thêm `device_type` trong khoá chính; có thêm bảng `daily_scroll_depth`, `sync_state`, `posthog_heatmap_snapshots`, `visitor_aliases` ngoài danh sách trong tài liệu thiết kế.
- Nội dung JSON bên trong các cột `properties`/`payload`/`meta` không được mô tả từng khoá (chỉ mô tả các khoá pipeline dùng).
- Tài liệu phản ánh migration trong repo, không phải trạng thái database đang chạy.