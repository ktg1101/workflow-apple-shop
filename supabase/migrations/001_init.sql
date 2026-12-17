-- =============================================================================
-- 001_init.sql  -  Analytics warehouse on Supabase PostgreSQL
-- Schemas: raw -> core -> analytics (+ lab for the Faker/Playwright demo runs)
-- Idempotent: safe to run more than once (CREATE ... IF NOT EXISTS / OR REPLACE).
-- Run in: Supabase Dashboard -> SQL Editor (or `psql`).
-- =============================================================================

create schema if not exists raw;
create schema if not exists core;
create schema if not exists analytics;
create schema if not exists lab;

-- -----------------------------------------------------------------------------
-- Helpers
-- -----------------------------------------------------------------------------

-- Reporting timezone: all "daily" metrics are bucketed by Vietnam local date.
create or replace function analytics.day_start(p_day date) returns timestamptz
language sql stable as $$
  select (p_day::timestamp at time zone 'Asia/Ho_Chi_Minh')
$$;

create or replace function analytics.local_date(p_ts timestamptz) returns date
language sql stable as $$
  select (p_ts at time zone 'Asia/Ho_Chi_Minh')::date
$$;

-- Cast that returns NULL instead of raising (bad client data must not abort a batch).
create or replace function core.try_numeric(p_text text) returns numeric
language plpgsql immutable as $$
begin
  return p_text::numeric;
exception when others then
  return null;
end
$$;

-- Normalise a URL: drop #fragment and tracking params, keep only params that
-- identify WordPress content (plain permalinks use /?p=123), drop trailing slash
-- (except the site root).
create or replace function core.normalize_url(p_url text) returns text
language sql immutable as $$
  with a as (
    select split_part(split_part(p_url, '#', 1), '?', 1) as base,
           case when position('?' in split_part(p_url, '#', 1)) > 0
                then substr(split_part(p_url, '#', 1), position('?' in split_part(p_url, '#', 1)) + 1)
                else '' end as qs
  ),
  k as (
    select string_agg(kv, '&' order by kv) as keep
    from (select unnest(string_to_array(a.qs, '&')) as kv from a) s
    where split_part(kv, '=', 1) in ('p', 'page_id', 'cat', 'tag', 'paged')
  )
  select case when p_url is null or p_url = '' then null
              else regexp_replace(a.base, '^(.*://[^/]+/.*[^/])/+$', '\1') || coalesce('?' || k.keep, '')
         end
  from a, k
$$;

-- =============================================================================
-- RAW  -  original payloads, never transformed
-- =============================================================================

create table if not exists raw.posthog_events (
  id           bigint generated always as identity primary key,
  event_uuid   uuid        not null,
  event_name   text        not null,
  distinct_id  text        not null,
  occurred_at  timestamptz not null,
  received_at  timestamptz not null default now(),
  properties   jsonb       not null default '{}'::jsonb,
  processed    boolean     not null default false,
  batch_id     uuid
);
create unique index if not exists ux_raw_events_uuid       on raw.posthog_events (event_uuid);
create index        if not exists ix_raw_events_unprocessed on raw.posthog_events (id) where not processed;
create index        if not exists ix_raw_events_occurred    on raw.posthog_events (occurred_at);

create table if not exists raw.ingestion_logs (
  batch_id          uuid primary key default gen_random_uuid(),
  source            text        not null,
  status            text        not null default 'running',  -- running | success | error
  window_start      timestamptz,
  window_end        timestamptz,
  started_at        timestamptz not null default now(),
  finished_at       timestamptz,
  records_received  integer not null default 0,
  records_inserted  integer not null default 0,
  records_duplicate integer not null default 0,
  records_rejected  integer not null default 0,
  error_message     text
);

-- Incremental-sync bookmark (one row per source).
create table if not exists raw.sync_state (
  source     text primary key,
  watermark  timestamptz not null,
  updated_at timestamptz not null default now()
);

-- Aggregated heatmap pulled from PostHog's own Heatmaps API (kept as-is, JSON).
create table if not exists raw.posthog_heatmap_snapshots (
  snapshot_id  bigint generated always as identity primary key,
  captured_at  timestamptz not null default now(),
  heatmap_type text        not null,
  date_from    text,
  payload      jsonb       not null
);

-- =============================================================================
-- CORE  -  normalised relational model
-- =============================================================================

create table if not exists core.visitors (
  visitor_id       bigint generated always as identity primary key,
  distinct_id      text        not null unique,
  email            text,
  first_seen_at    timestamptz not null,
  last_seen_at     timestamptz not null,
  device_type      text,
  browser          text,
  operating_system text
);

-- posthog.identify(email) links the anonymous id seen before sign-up to the email id.
create table if not exists core.visitor_aliases (
  alias_distinct_id text primary key,
  distinct_id       text        not null,
  linked_at         timestamptz not null default now()
);
create index if not exists ix_aliases_distinct on core.visitor_aliases (distinct_id);

create table if not exists core.pages (
  page_id    bigint generated always as identity primary key,
  page_url   text not null unique,
  page_host  text,
  page_path  text not null,
  page_title text
);

create table if not exists core.sessions (
  session_id      text primary key,
  visitor_id      bigint references core.visitors (visitor_id),
  started_at      timestamptz not null,
  ended_at        timestamptz not null,
  landing_page_id bigint references core.pages (page_id),
  device_type     text
);

create table if not exists core.events (
  event_id    bigint generated always as identity primary key,
  event_uuid  uuid        not null unique,
  visitor_id  bigint      references core.visitors (visitor_id),
  session_id  text        references core.sessions (session_id),
  page_id     bigint      references core.pages (page_id),
  event_name  text        not null,
  occurred_at timestamptz not null,
  properties  jsonb       not null default '{}'::jsonb
);
create index if not exists idx_events_timestamp on core.events (occurred_at);
create index if not exists idx_events_visitor   on core.events (visitor_id);
create index if not exists idx_events_page      on core.events (page_id);
create index if not exists idx_events_name      on core.events (event_name, occurred_at);

-- =============================================================================
-- ANALYTICS  -  per-interaction facts + daily aggregates
-- =============================================================================

-- One row per interaction that carries a position (lab_click) or a depth (lab_scroll_milestone).
-- x_ratio / y_ratio are position / full document size, so desktop and mobile are comparable.
-- For interaction_type = 'scroll', y_ratio holds the depth (0.25 / 0.5 / 0.75 / 1.0) and x is NULL.
create table if not exists analytics.page_interactions (
  interaction_id   bigint generated always as identity primary key,
  event_uuid       uuid not null unique,
  page_id          bigint references core.pages (page_id),
  visitor_id       bigint references core.visitors (visitor_id),
  session_id       text,
  device_type      text,
  interaction_type text not null,                 -- click | scroll
  x                numeric,
  y                numeric,
  viewport_width   integer,
  viewport_height  integer,
  doc_width        integer,
  doc_height       integer,
  x_ratio          numeric check (x_ratio is null or (x_ratio >= 0 and x_ratio <= 1)),
  y_ratio          numeric check (y_ratio is null or (y_ratio >= 0 and y_ratio <= 1)),
  element_selector text,
  occurred_at      timestamptz not null
);
create index if not exists idx_interactions_page_date on analytics.page_interactions (page_id, occurred_at);

create table if not exists analytics.daily_page_metrics (
  metric_date     date   not null,
  page_id         bigint not null references core.pages (page_id),
  pageviews       bigint not null default 0,
  unique_visitors bigint not null default 0,
  sessions        bigint not null default 0,
  clicks          bigint not null default 0,
  conversions     bigint not null default 0,
  primary key (metric_date, page_id)
);

-- Doc's PK + device_type, so Desktop vs Mobile can be compared.
create table if not exists analytics.daily_heatmap_metrics (
  metric_date       date    not null,
  page_id           bigint  not null references core.pages (page_id),
  device_type       text    not null default 'unknown',
  interaction_type  text    not null,
  grid_x            integer not null check (grid_x between 0 and 99),
  grid_y            integer not null check (grid_y between 0 and 99),
  interaction_count bigint  not null,
  primary key (metric_date, page_id, device_type, interaction_type, grid_x, grid_y)
);

create table if not exists analytics.daily_scroll_depth (
  metric_date date    not null,
  page_id     bigint  not null references core.pages (page_id),
  device_type text    not null default 'unknown',
  depth_pct   integer not null,
  sessions    bigint  not null,
  primary key (metric_date, page_id, device_type, depth_pct)
);

-- =============================================================================
-- LAB  -  results of the Faker + Playwright demo run (replaces users_*.csv)
-- =============================================================================

create table if not exists lab.runs (
  run_id           uuid primary key default gen_random_uuid(),
  started_at       timestamptz not null default now(),
  finished_at      timestamptz,
  requested_users  integer,
  registered       integer,
  failed           integer,
  tracking_ok      integer,
  wp_users_found   integer,
  ph_persons_found integer,
  duration_sec     numeric,
  meta             jsonb
);

create table if not exists lab.user_results (
  run_id               uuid not null references lab.runs (run_id) on delete cascade,
  email                text not null,
  username             text,
  first_name           text,
  last_name            text,
  phone                text,
  city                 text,
  job                  text,
  birthdate            date,
  persona              text,
  device               text,
  plan                 text,
  utm_source           text,
  utm_campaign         text,
  register_status      text,
  register_error       text,
  pages_visited        integer,
  interactions_sent    integer,
  posthog_loaded       boolean,
  tracking_ok          boolean,
  wp_user_id           bigint,
  wp_registered        timestamptz,
  wp_role              text,
  posthog_person_id    text,
  posthog_created_at   timestamptz,
  posthog_distinct_ids text,
  collected_at         timestamptz not null default now(),
  primary key (run_id, email)
);
create index if not exists ix_lab_results_email on lab.user_results (email);

-- =============================================================================
-- FUNCTIONS  -  called by n8n (one round-trip per step, one transaction each)
-- =============================================================================

-- Watermark for incremental pulls (default: look back 24h on the first run).
create or replace function raw.get_watermark(p_source text, p_default_hours integer default 24)
returns timestamptz language sql stable as $$
  select coalesce(
    (select watermark from raw.sync_state where source = p_source),
    now() - make_interval(hours => p_default_hours)
  )
$$;

-- Insert a JSON array of PostHog events. Dedupe on event_uuid. Logs the batch and
-- advances the watermark. Expected element shape:
--   {"uuid": "...", "event": "...", "distinct_id": "...", "timestamp": "ISO-8601", "properties": {...}}
create or replace function raw.ingest_posthog_events(
  p_events       jsonb,
  p_window_start timestamptz default null,
  p_window_end   timestamptz default null,
  p_source       text        default 'posthog_hogql'
) returns jsonb
language plpgsql as $$
declare
  v_batch    uuid := gen_random_uuid();
  v_received integer := coalesce(jsonb_array_length(p_events), 0);
  v_valid    integer;
  v_inserted integer;
begin
  insert into raw.ingestion_logs (batch_id, source, status, window_start, window_end, records_received)
  values (v_batch, p_source, 'running', p_window_start, p_window_end, v_received);

  create temporary table if not exists _ingest_src (
    event_uuid uuid, event_name text, distinct_id text, occurred_at timestamptz, properties jsonb
  ) on commit drop;
  truncate _ingest_src;

  insert into _ingest_src
  select case when e.uuid ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
              then e.uuid::uuid end,
         e.event, e.distinct_id, e."timestamp", coalesce(e.properties, '{}'::jsonb)
  from jsonb_to_recordset(coalesce(p_events, '[]'::jsonb))
       as e(uuid text, event text, distinct_id text, "timestamp" timestamptz, properties jsonb)
  where e.uuid ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    and e.event is not null
    and e.distinct_id is not null
    and e."timestamp" is not null;

  select count(*) into v_valid from _ingest_src;

  with ins as (
    insert into raw.posthog_events (event_uuid, event_name, distinct_id, occurred_at, properties, batch_id)
    select event_uuid, event_name, distinct_id, occurred_at, properties, v_batch from _ingest_src
    on conflict (event_uuid) do nothing
    returning 1
  )
  select count(*) into v_inserted from ins;

  update raw.ingestion_logs
     set status = 'success',
         finished_at = now(),
         records_inserted  = v_inserted,
         records_duplicate = v_valid - v_inserted,
         records_rejected  = v_received - v_valid
   where batch_id = v_batch;

  if p_window_end is not null then
    insert into raw.sync_state (source, watermark) values (p_source, p_window_end)
    on conflict (source) do update
      set watermark = greatest(raw.sync_state.watermark, excluded.watermark), updated_at = now();
  end if;

  return jsonb_build_object(
    'batch_id', v_batch, 'received', v_received, 'inserted', v_inserted,
    'duplicates', v_valid - v_inserted, 'rejected', v_received - v_valid
  );
end
$$;

-- raw -> core (+ analytics.page_interactions). Processes up to p_limit unprocessed rows.
create or replace function core.transform_raw_events(p_limit integer default 50000)
returns jsonb
language plpgsql as $$
declare
  v_ids bigint[];
  v_min timestamptz;
  v_max timestamptz;
  v_vis integer; v_pages integer; v_sess integer; v_ev integer; v_int integer;
begin
  select array_agg(id), min(occurred_at), max(occurred_at)
    into v_ids, v_min, v_max
  from (
    select id, occurred_at from raw.posthog_events
    where not processed order by id limit p_limit for update skip locked
  ) s;

  if v_ids is null then
    return jsonb_build_object('processed', 0, 'min_date', null, 'max_date', null);
  end if;

  -- visitors
  insert into core.visitors (distinct_id, email, first_seen_at, last_seen_at, device_type, browser, operating_system)
  select r.distinct_id,
         (array_agg(r.properties -> '$set' ->> 'email' order by r.occurred_at desc)
            filter (where r.properties -> '$set' ->> 'email' is not null))[1],
         min(r.occurred_at), max(r.occurred_at),
         (array_agg(r.properties ->> '$device_type' order by r.occurred_at desc)
            filter (where r.properties ->> '$device_type' is not null))[1],
         (array_agg(r.properties ->> '$browser' order by r.occurred_at desc)
            filter (where r.properties ->> '$browser' is not null))[1],
         (array_agg(r.properties ->> '$os' order by r.occurred_at desc)
            filter (where r.properties ->> '$os' is not null))[1]
  from raw.posthog_events r
  where r.id = any (v_ids)
  group by r.distinct_id
  on conflict (distinct_id) do update set
    first_seen_at    = least(core.visitors.first_seen_at, excluded.first_seen_at),
    last_seen_at     = greatest(core.visitors.last_seen_at, excluded.last_seen_at),
    email            = coalesce(excluded.email, core.visitors.email),
    device_type      = coalesce(excluded.device_type, core.visitors.device_type),
    browser          = coalesce(excluded.browser, core.visitors.browser),
    operating_system = coalesce(excluded.operating_system, core.visitors.operating_system);
  get diagnostics v_vis = row_count;

  -- anonymous id -> identified id
  insert into core.visitor_aliases (alias_distinct_id, distinct_id)
  select distinct on (r.properties ->> '$anon_distinct_id')
         r.properties ->> '$anon_distinct_id', r.distinct_id
  from raw.posthog_events r
  where r.id = any (v_ids)
    and r.event_name = '$identify'
    and r.properties ->> '$anon_distinct_id' is not null
  order by r.properties ->> '$anon_distinct_id', r.occurred_at desc
  on conflict (alias_distinct_id) do update set distinct_id = excluded.distinct_id;

  -- pages
  insert into core.pages (page_url, page_host, page_path)
  select u,
         substring(u from '^[^:]+://([^/?#]+)'),
         coalesce(nullif(substring(u from '^[^:]+://[^/?#]+(.*)$'), ''), '/')
  from (
    select distinct core.normalize_url(r.properties ->> '$current_url') as u
    from raw.posthog_events r where r.id = any (v_ids)
  ) s
  where u is not null
  on conflict (page_url) do nothing;
  get diagnostics v_pages = row_count;

  -- sessions
  insert into core.sessions (session_id, visitor_id, started_at, ended_at, landing_page_id, device_type)
  select s.sid, v.visitor_id, s.first_at, s.last_at, p.page_id, s.device
  from (
    select r.properties ->> '$session_id' as sid,
           min(r.occurred_at) as first_at,
           max(r.occurred_at) as last_at,
           (array_agg(r.distinct_id order by r.occurred_at))[1] as first_distinct,
           (array_agg(core.normalize_url(r.properties ->> '$current_url') order by r.occurred_at)
              filter (where r.properties ->> '$current_url' is not null))[1] as first_url,
           (array_agg(r.properties ->> '$device_type' order by r.occurred_at)
              filter (where r.properties ->> '$device_type' is not null))[1] as device
    from raw.posthog_events r
    where r.id = any (v_ids) and coalesce(r.properties ->> '$session_id', '') <> ''
    group by r.properties ->> '$session_id'
  ) s
  join core.visitors v on v.distinct_id = s.first_distinct
  left join core.pages p on p.page_url = s.first_url
  on conflict (session_id) do update set
    started_at      = least(core.sessions.started_at, excluded.started_at),
    ended_at        = greatest(core.sessions.ended_at, excluded.ended_at),
    landing_page_id = case when excluded.started_at < core.sessions.started_at
                           then excluded.landing_page_id else core.sessions.landing_page_id end,
    device_type     = coalesce(core.sessions.device_type, excluded.device_type);
  get diagnostics v_sess = row_count;

  -- events
  insert into core.events (event_uuid, visitor_id, session_id, page_id, event_name, occurred_at, properties)
  select r.event_uuid, v.visitor_id, nullif(r.properties ->> '$session_id', ''), p.page_id,
         r.event_name, r.occurred_at, r.properties
  from raw.posthog_events r
  left join core.visitors v on v.distinct_id = r.distinct_id
  left join core.pages    p on p.page_url = core.normalize_url(r.properties ->> '$current_url')
  where r.id = any (v_ids)
  on conflict (event_uuid) do nothing;
  get diagnostics v_ev = row_count;

  -- interactions (only events that carry a position / depth)
  insert into analytics.page_interactions (
    event_uuid, page_id, visitor_id, session_id, device_type, interaction_type,
    x, y, viewport_width, viewport_height, doc_width, doc_height,
    x_ratio, y_ratio, element_selector, occurred_at)
  select e.event_uuid, e.page_id, e.visitor_id, e.session_id,
         e.properties ->> '$device_type',
         case e.event_name when 'lab_click' then 'click' else 'scroll' end,
         case when e.event_name = 'lab_click' then core.try_numeric(e.properties ->> 'lab_x') end,
         case when e.event_name = 'lab_click' then core.try_numeric(e.properties ->> 'lab_y') end,
         core.try_numeric(e.properties ->> 'lab_vw')::integer,
         core.try_numeric(e.properties ->> 'lab_vh')::integer,
         core.try_numeric(e.properties ->> 'lab_doc_w')::integer,
         core.try_numeric(e.properties ->> 'lab_doc_h')::integer,
         case when e.event_name = 'lab_click'
                   and core.try_numeric(e.properties ->> 'lab_x') is not null
                   and coalesce(core.try_numeric(e.properties ->> 'lab_doc_w'), 0) > 0
              then least(greatest(core.try_numeric(e.properties ->> 'lab_x')
                     / core.try_numeric(e.properties ->> 'lab_doc_w'), 0), 0.9999) end,
         case when e.event_name = 'lab_click'
                   and core.try_numeric(e.properties ->> 'lab_y') is not null
                   and coalesce(core.try_numeric(e.properties ->> 'lab_doc_h'), 0) > 0
              then least(greatest(core.try_numeric(e.properties ->> 'lab_y')
                     / core.try_numeric(e.properties ->> 'lab_doc_h'), 0), 0.9999)
              when e.event_name = 'lab_scroll_milestone'
                   and core.try_numeric(e.properties ->> 'lab_depth_pct') is not null
              then least(greatest(core.try_numeric(e.properties ->> 'lab_depth_pct') / 100, 0), 1) end,
         left(e.properties ->> 'lab_selector', 300),
         e.occurred_at
  from core.events e
  where e.event_uuid in (select event_uuid from raw.posthog_events where id = any (v_ids))
    and e.event_name in ('lab_click', 'lab_scroll_milestone')
    and e.page_id is not null
  on conflict (event_uuid) do nothing;
  get diagnostics v_int = row_count;

  update raw.posthog_events set processed = true where id = any (v_ids);

  return jsonb_build_object(
    'processed', array_length(v_ids, 1),
    'visitors_touched', v_vis, 'pages_new', v_pages, 'sessions_touched', v_sess,
    'events_inserted', v_ev, 'interactions_inserted', v_int,
    'min_date', analytics.local_date(v_min), 'max_date', analytics.local_date(v_max)
  );
end
$$;

-- core / page_interactions -> daily aggregates. Replaces the whole date range, so
-- re-running never double-counts. NULL arguments = yesterday .. today (local date).
create or replace function analytics.refresh_daily_metrics(p_from date default null, p_to date default null)
returns jsonb
language plpgsql as $$
declare
  v_from date := coalesce(p_from, analytics.local_date(now()) - 1);
  v_to   date := coalesce(p_to,   analytics.local_date(now()));
  v_t0 timestamptz := analytics.day_start(v_from);
  v_t1 timestamptz := analytics.day_start(v_to + 1);
  v_pm integer; v_hm integer; v_sd integer;
begin
  delete from analytics.daily_page_metrics    where metric_date between v_from and v_to;
  delete from analytics.daily_heatmap_metrics where metric_date between v_from and v_to;
  delete from analytics.daily_scroll_depth    where metric_date between v_from and v_to;

  insert into analytics.daily_page_metrics
    (metric_date, page_id, pageviews, unique_visitors, sessions, clicks, conversions)
  select analytics.local_date(e.occurred_at), e.page_id,
         count(*) filter (where e.event_name = '$pageview'),
         count(distinct e.visitor_id),
         count(distinct e.session_id),
         count(*) filter (where e.event_name = 'lab_click'),
         count(*) filter (where e.event_name = 'lab_user_registered')
  from core.events e
  where e.page_id is not null and e.occurred_at >= v_t0 and e.occurred_at < v_t1
  group by 1, 2;
  get diagnostics v_pm = row_count;

  insert into analytics.daily_heatmap_metrics
    (metric_date, page_id, device_type, interaction_type, grid_x, grid_y, interaction_count)
  select analytics.local_date(i.occurred_at), i.page_id, coalesce(i.device_type, 'unknown'),
         i.interaction_type,
         least(floor(i.x_ratio * 100), 99)::integer,
         least(floor(i.y_ratio * 100), 99)::integer,
         count(*)
  from analytics.page_interactions i
  where i.interaction_type = 'click' and i.x_ratio is not null and i.y_ratio is not null
    and i.occurred_at >= v_t0 and i.occurred_at < v_t1
  group by 1, 2, 3, 4, 5, 6;
  get diagnostics v_hm = row_count;

  insert into analytics.daily_scroll_depth (metric_date, page_id, device_type, depth_pct, sessions)
  select analytics.local_date(i.occurred_at), i.page_id, coalesce(i.device_type, 'unknown'),
         round(i.y_ratio * 100)::integer,
         count(distinct coalesce(i.session_id, i.event_uuid::text))
  from analytics.page_interactions i
  where i.interaction_type = 'scroll' and i.y_ratio is not null
    and i.occurred_at >= v_t0 and i.occurred_at < v_t1
  group by 1, 2, 3, 4;
  get diagnostics v_sd = row_count;

  return jsonb_build_object('from', v_from, 'to', v_to,
    'page_metric_rows', v_pm, 'heatmap_rows', v_hm, 'scroll_rows', v_sd);
end
$$;

-- Store PostHog's own aggregated heatmap response untouched (reconciliation / audit).
create or replace function raw.ingest_heatmap_snapshot(p_type text, p_date_from text, p_payload jsonb)
returns bigint language sql as $$
  insert into raw.posthog_heatmap_snapshots (heatmap_type, date_from, payload)
  values (p_type, p_date_from, p_payload)
  returning snapshot_id
$$;

-- Store one Faker/Playwright/WordPress/PostHog run. Idempotent per run_id.
-- Payload: {"run": {...counters...}, "rows": [ {email, username, ...}, ... ]}
create or replace function lab.ingest_user_run(p jsonb) returns jsonb
language plpgsql as $$
declare
  v_run  uuid := coalesce((p -> 'run' ->> 'run_id')::uuid, gen_random_uuid());
  v_rows integer;
begin
  insert into lab.runs (run_id, started_at, finished_at, requested_users, registered, failed,
                        tracking_ok, wp_users_found, ph_persons_found, duration_sec, meta)
  values (v_run,
          coalesce((p -> 'run' ->> 'started_at')::timestamptz, now()), now(),
          (p -> 'run' ->> 'requested_users')::integer,
          (p -> 'run' ->> 'registered')::integer,
          (p -> 'run' ->> 'failed')::integer,
          (p -> 'run' ->> 'tracking_ok')::integer,
          (p -> 'run' ->> 'wp_users_found')::integer,
          (p -> 'run' ->> 'ph_persons_found')::integer,
          (p -> 'run' ->> 'duration_sec')::numeric,
          p -> 'run')
  on conflict (run_id) do update set
    finished_at = now(), registered = excluded.registered, failed = excluded.failed,
    tracking_ok = excluded.tracking_ok, wp_users_found = excluded.wp_users_found,
    ph_persons_found = excluded.ph_persons_found, duration_sec = excluded.duration_sec,
    meta = excluded.meta;

  delete from lab.user_results where run_id = v_run;

  insert into lab.user_results (
    run_id, email, username, first_name, last_name, phone, city, job, birthdate, persona, device,
    plan, utm_source, utm_campaign, register_status, register_error, pages_visited,
    interactions_sent, posthog_loaded, tracking_ok, wp_user_id, wp_registered, wp_role,
    posthog_person_id, posthog_created_at, posthog_distinct_ids)
  select v_run, lower(r.email), r.username, r.first_name, r.last_name, r.phone, r.city, r.job,
         r.birthdate, r.persona, r.device, r.plan, r.utm_source, r.utm_campaign,
         r.register_status, r.register_error, r.pages_visited, r.interactions_sent,
         r.posthog_loaded, r.tracking_ok, r.wp_user_id, r.wp_registered, r.wp_role,
         r.posthog_person_id, r.posthog_created_at, r.posthog_distinct_ids
  from jsonb_to_recordset(coalesce(p -> 'rows', '[]'::jsonb)) as r(
    email text, username text, first_name text, last_name text, phone text, city text, job text,
    birthdate date, persona text, device text, plan text, utm_source text, utm_campaign text,
    register_status text, register_error text, pages_visited integer, interactions_sent integer,
    posthog_loaded boolean, tracking_ok boolean, wp_user_id bigint, wp_registered timestamptz,
    wp_role text, posthog_person_id text, posthog_created_at timestamptz, posthog_distinct_ids text)
  where r.email is not null
  on conflict (run_id, email) do nothing;
  get diagnostics v_rows = row_count;

  return jsonb_build_object('run_id', v_run, 'rows', v_rows);
end
$$;

-- =============================================================================
-- VIEWS  -  convenient for Metabase / ad-hoc SQL
-- =============================================================================

create or replace view analytics.v_daily_page_metrics as
select m.metric_date, p.page_host, p.page_path, m.pageviews, m.unique_visitors,
       m.sessions, m.clicks, m.conversions
from analytics.daily_page_metrics m join core.pages p using (page_id);

create or replace view analytics.v_heatmap_grid as
select h.metric_date, p.page_host, p.page_path, h.device_type, h.interaction_type,
       h.grid_x, h.grid_y, h.interaction_count
from analytics.daily_heatmap_metrics h join core.pages p using (page_id);

-- Activity per demo user, resolving anonymous ids via core.visitor_aliases.
create or replace view lab.v_user_activity as
with ids as (
  select u.run_id, u.email, u.device, u.register_status, d.distinct_id
  from lab.user_results u
  cross join lateral (
    select u.email as distinct_id
    union
    select a.alias_distinct_id from core.visitor_aliases a where a.distinct_id = u.email
  ) d
)
select i.run_id, i.email, i.device, i.register_status,
       count(e.event_id) filter (where e.event_name = '$pageview')            as pageviews,
       count(e.event_id) filter (where e.event_name = 'lab_click')            as clicks,
       count(e.event_id) filter (where e.event_name = 'lab_scroll_milestone') as scroll_events,
       count(e.event_id) filter (where e.event_name = 'lab_user_registered')  as registered_events
from ids i
left join core.visitors v on v.distinct_id = i.distinct_id
left join core.events   e on e.visitor_id = v.visitor_id
group by i.run_id, i.email, i.device, i.register_status;

-- =============================================================================
-- ACCESS  -  these schemas are NOT meant for the Supabase Data API
-- (keep them out of Settings -> API -> Exposed schemas).
-- =============================================================================
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    revoke all on schema raw, core, analytics, lab from anon;
    revoke all on all tables    in schema raw, core, analytics, lab from anon;
    revoke all on all functions in schema raw, core, analytics, lab from anon;
  end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    revoke all on schema raw, core, analytics, lab from authenticated;
    revoke all on all tables    in schema raw, core, analytics, lab from authenticated;
    revoke all on all functions in schema raw, core, analytics, lab from authenticated;
  end if;
end
$$;
