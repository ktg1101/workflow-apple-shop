-- Bảo mật, view dash, vai trò. Vai trò được tạo KHÔNG có mật khẩu: tự đặt (xem README).
alter function analytics.day_start(date) set search_path = pg_catalog;
alter function analytics.local_date(timestamptz) set search_path = pg_catalog;
alter function analytics.refresh_daily_metrics(date,date) set search_path = pg_catalog, public;
alter function core.normalize_url(text) set search_path = pg_catalog;
alter function core.try_numeric(text) set search_path = pg_catalog;
alter function lab.ingest_user_run(jsonb) set search_path = pg_catalog, public;
alter function raw.get_watermark(text,integer) set search_path = pg_catalog, public;
alter function raw.ingest_heatmap_snapshot(text,text,jsonb) set search_path = pg_catalog, public;
alter function raw.ingest_posthog_events(jsonb,timestamptz,timestamptz,text) set search_path = pg_catalog, public;
revoke execute on function public.rls_auto_enable() from public, anon, authenticated;

create or replace view dash.v_overview as
select e.traffic_source,
  count(*) as events_7d,
  count(*) filter (where e.event_name = '$pageview') as pageviews_7d,
  count(distinct e.session_id) as sessions_7d,
  count(distinct e.visitor_id) as visitors_7d,
  count(*) filter (where e.event_name = 'product_viewed') as product_views_7d,
  count(*) filter (where e.event_name = 'add_to_cart') as add_to_cart_7d,
  max(e.occurred_at) as last_event_at
from core.events e where e.occurred_at >= now() - interval '7 days'
group by e.traffic_source;

create or replace view dash.v_recent_events as
select e.occurred_at, e.event_name, e.traffic_source, p.page_path, e.product_id, e.product_category, e.list_name, e.position, e.site_env
from core.events e left join core.pages p using (page_id)
order by e.occurred_at desc limit 200;

create or replace view dash.v_top_products as
select m.metric_date, m.product_id, p.name as product_name, p.category, m.traffic_source, m.views, m.clicks, m.add_to_carts, m.visitors
from analytics.daily_product_metrics m join core.products p using (product_id)
where m.metric_date >= current_date - 30;

create or replace view dash.v_top_categories as
select metric_date, category, traffic_source, views, clicks, add_to_carts, visitors
from analytics.daily_category_metrics where metric_date >= current_date - 30;

create or replace view dash.v_heatmap_grid as
select metric_date, page_host, page_path, device_type, interaction_type, grid_x, grid_y, interaction_count
from analytics.v_heatmap_grid where metric_date >= current_date - 30;

create or replace view dash.v_pipeline_health as
select 'sync_lag_minutes' as metric, round(extract(epoch from (now() - s.watermark)) / 60)::text as value from raw.sync_state s where s.source = 'posthog_hogql'
union all select 'unprocessed_raw_events', count(*)::text from raw.posthog_events where not processed
union all select 'rejected_events_24h', count(*)::text from raw.rejected_events where rejected_at > now() - interval '24 hours'
union all select 'last_run_status:' || r.workflow, r.status || ' @ ' || to_char(r.started_at at time zone 'Asia/Ho_Chi_Minh', 'YYYY-MM-DD HH24:MI')
  from (select distinct on (workflow) * from ops.pipeline_runs order by workflow, started_at desc) r
union all select 'alerts_24h', count(*)::text from ops.alert_log where created_at > now() - interval '24 hours';

do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'n8n_ingest') then create role n8n_ingest login; end if;
  if not exists (select 1 from pg_roles where rolname = 'dashboard_ro') then create role dashboard_ro login; end if;
end $$;
alter role dashboard_ro set statement_timeout = '8s';
alter role n8n_ingest set statement_timeout = '120s';

revoke all on schema dash, ops from public, anon, authenticated;
revoke all on all tables in schema dash, ops from public, anon, authenticated;
revoke execute on all functions in schema raw, core, analytics, ops from public, anon, authenticated;

grant usage on schema dash to dashboard_ro;
grant select on all tables in schema dash to dashboard_ro;

grant usage on schema raw, core, analytics, ops to n8n_ingest;
grant select, insert, update on raw.posthog_events, raw.posthog_heatmap_snapshots, raw.sync_state, raw.ingestion_logs to n8n_ingest;
grant select, insert on raw.rejected_events to n8n_ingest;
grant usage, select on all sequences in schema raw, ops to n8n_ingest;
grant select, insert, update on ops.pipeline_runs to n8n_ingest;
grant select, insert on ops.alert_log to n8n_ingest;
grant select, insert, update, delete on all tables in schema core, analytics to n8n_ingest;
grant usage, select on all sequences in schema core, analytics to n8n_ingest;
grant execute on function raw.get_watermark(text,integer), raw.ingest_heatmap_snapshot(text,text,jsonb),
  raw.ingest_posthog_events(jsonb,timestamptz,timestamptz,text), raw.acquire_lock(text,text,int), raw.release_lock(text,text),
  core.transform_raw_events(integer), analytics.refresh_daily_metrics(date,date), analytics.refresh_product_metrics(date,date),
  core.classify_traffic(jsonb,text), core.normalize_url(text), core.try_numeric(text), analytics.local_date(timestamptz), analytics.day_start(date)
  to n8n_ingest;
