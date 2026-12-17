-- Northern heatmap: cột, bảng, schema mới. Chạy lại được (if not exists).
create schema if not exists ops;
create schema if not exists dash;

alter table raw.sync_state add column if not exists locked_until timestamptz, add column if not exists locked_by text;

alter table core.events
  add column if not exists traffic_source text not null default 'public',
  add column if not exists site_host text,
  add column if not exists site_env text,
  add column if not exists product_id text,
  add column if not exists product_category text,
  add column if not exists list_name text,
  add column if not exists position integer;
alter table core.sessions add column if not exists traffic_source text not null default 'public';
alter table analytics.page_interactions add column if not exists traffic_source text not null default 'public';

create index if not exists events_occurred_at_idx on core.events (occurred_at);
create index if not exists events_product_idx on core.events (product_id, occurred_at) where product_id is not null;

create table if not exists core.products (
  product_id text primary key, slug text unique not null, name text not null,
  category text not null, price bigint not null
);
insert into core.products values
 ('mbp-14-m4','macbook-pro-14-m4','MacBook Pro 14"','MacBook',41990000),
 ('mba-13-m3','macbook-air-13-m3','MacBook Air 13"','MacBook',27990000),
 ('mini-m4','mac-mini-m4','Mac mini','Mac mini',15990000),
 ('studio-m2','mac-studio-m2-ultra','Mac Studio','Mac Studio',52990000),
 ('keyboard','magic-keyboard-touch-id','Magic Keyboard','Phụ kiện',4490000),
 ('ssd','sandisk-extreme-ssd','SanDisk Extreme SSD','Phụ kiện',3290000)
on conflict (product_id) do nothing;

create table if not exists analytics.daily_product_metrics (
  metric_date date not null, product_id text not null, traffic_source text not null,
  views bigint not null default 0, clicks bigint not null default 0,
  add_to_carts bigint not null default 0, visitors bigint not null default 0,
  primary key (metric_date, product_id, traffic_source)
);
create table if not exists analytics.daily_category_metrics (
  metric_date date not null, category text not null, traffic_source text not null,
  views bigint not null default 0, clicks bigint not null default 0,
  add_to_carts bigint not null default 0, visitors bigint not null default 0,
  primary key (metric_date, category, traffic_source)
);
create table if not exists analytics.daily_heatmap_ph (
  snapshot_id bigint not null, metric_date date not null, page_path text not null,
  device_type text not null, interaction_type text not null,
  grid_x integer not null, grid_y integer not null, interaction_count bigint not null,
  primary key (snapshot_id, page_path, device_type, interaction_type, grid_x, grid_y)
);
create table if not exists raw.rejected_events (
  id bigserial primary key, batch_id uuid, reason text, payload jsonb, rejected_at timestamptz not null default now()
);
create table if not exists ops.pipeline_runs (
  run_id bigserial primary key, workflow text not null, status text not null,
  started_at timestamptz not null default now(), finished_at timestamptz,
  records integer, detail jsonb
);
create table if not exists ops.alert_log (
  id bigserial primary key, created_at timestamptz not null default now(),
  severity text not null, workflow text, message text not null
);

alter table core.products enable row level security;
alter table analytics.daily_product_metrics enable row level security;
alter table analytics.daily_category_metrics enable row level security;
alter table analytics.daily_heatmap_ph enable row level security;
alter table raw.rejected_events enable row level security;
alter table ops.pipeline_runs enable row level security;
alter table ops.alert_log enable row level security;
