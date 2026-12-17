-- TÙY CHỌN, KHÔNG THỂ HOÀN TÁC. Xóa dữ liệu lab WordPress cũ (có thông tin cá nhân) và event localhost.
-- Đã chạy trên dtb ngày 2026-12-16 theo yêu cầu của chủ dự án. Chỉ chạy trên CSDL khác nếu bạn muốn xóa.
delete from lab.user_results;
delete from analytics.page_interactions where event_uuid in (select e.event_uuid from core.events e join core.pages p using (page_id) where p.page_host like 'localhost%');
delete from core.events where page_id in (select page_id from core.pages where page_host like 'localhost%');
delete from raw.posthog_events where properties ->> '$host' like 'localhost%';
delete from analytics.daily_heatmap_metrics where page_id in (select page_id from core.pages where page_host like 'localhost%');
delete from analytics.daily_page_metrics where page_id in (select page_id from core.pages where page_host like 'localhost%');
delete from analytics.daily_scroll_depth where page_id in (select page_id from core.pages where page_host like 'localhost%');
delete from core.sessions s where not exists (select 1 from core.events e where e.session_id = s.session_id);
delete from core.visitor_aliases a where not exists (select 1 from core.visitors v where v.distinct_id = a.distinct_id and exists (select 1 from core.events e where e.visitor_id = v.visitor_id));
delete from core.visitors v where not exists (select 1 from core.events e where e.visitor_id = v.visitor_id);
delete from core.pages where page_host like 'localhost%';
