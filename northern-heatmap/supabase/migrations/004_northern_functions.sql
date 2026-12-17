-- Phân loại traffic, transform mới (điền cột mới), tổng hợp sản phẩm/danh mục, khóa chống chạy chồng.
create or replace function core.classify_traffic(p_props jsonb, p_distinct text)
returns text language sql immutable set search_path = pg_catalog as $$
  select case
    when p_props ->> 'traffic_source' in ('playwright','internal_mobile','public') then p_props ->> 'traffic_source'
    when coalesce(p_props ->> '$raw_user_agent','') ilike '%PlaywrightLab%' then 'playwright'
    when p_distinct like 'pw\_%' then 'playwright'
    else 'public' end
$$;

create or replace function core.transform_raw_events(p_limit integer default 50000)
returns jsonb language plpgsql set search_path = pg_catalog, public as $function$
declare
  v_ids bigint[]; v_min timestamptz; v_max timestamptz;
  v_vis integer; v_pages integer; v_sess integer; v_ev integer; v_int integer;
begin
  select array_agg(id), min(occurred_at), max(occurred_at) into v_ids, v_min, v_max
  from (select id, occurred_at from raw.posthog_events where not processed order by id limit p_limit for update skip locked) s;

  if v_ids is null then
    return jsonb_build_object('processed', 0, 'min_date', null, 'max_date', null);
  end if;

  insert into core.visitors (distinct_id, email, first_seen_at, last_seen_at, device_type, browser, operating_system)
  select r.distinct_id,
         (array_agg(r.properties -> '$set' ->> 'email' order by r.occurred_at desc) filter (where r.properties -> '$set' ->> 'email' is not null))[1],
         min(r.occurred_at), max(r.occurred_at),
         (array_agg(r.properties ->> '$device_type' order by r.occurred_at desc) filter (where r.properties ->> '$device_type' is not null))[1],
         (array_agg(r.properties ->> '$browser' order by r.occurred_at desc) filter (where r.properties ->> '$browser' is not null))[1],
         (array_agg(r.properties ->> '$os' order by r.occurred_at desc) filter (where r.properties ->> '$os' is not null))[1]
  from raw.posthog_events r where r.id = any (v_ids) group by r.distinct_id
  on conflict (distinct_id) do update set
    first_seen_at = least(core.visitors.first_seen_at, excluded.first_seen_at),
    last_seen_at = greatest(core.visitors.last_seen_at, excluded.last_seen_at),
    email = coalesce(excluded.email, core.visitors.email),
    device_type = coalesce(excluded.device_type, core.visitors.device_type),
    browser = coalesce(excluded.browser, core.visitors.browser),
    operating_system = coalesce(excluded.operating_system, core.visitors.operating_system);
  get diagnostics v_vis = row_count;

  insert into core.visitor_aliases (alias_distinct_id, distinct_id)
  select distinct on (r.properties ->> '$anon_distinct_id') r.properties ->> '$anon_distinct_id', r.distinct_id
  from raw.posthog_events r
  where r.id = any (v_ids) and r.event_name = '$identify' and r.properties ->> '$anon_distinct_id' is not null
  order by r.properties ->> '$anon_distinct_id', r.occurred_at desc
  on conflict (alias_distinct_id) do update set distinct_id = excluded.distinct_id;

  insert into core.pages (page_url, page_host, page_path)
  select u, substring(u from '^[^:]+://([^/?#]+)'),
         coalesce(nullif(substring(u from '^[^:]+://[^/?#]+(.*)$'), ''), '/')
  from (select distinct core.normalize_url(r.properties ->> '$current_url') as u
        from raw.posthog_events r where r.id = any (v_ids)) s
  where u is not null
  on conflict (page_url) do nothing;
  get diagnostics v_pages = row_count;

  insert into core.sessions (session_id, visitor_id, started_at, ended_at, landing_page_id, device_type, traffic_source)
  select s.sid, v.visitor_id, s.first_at, s.last_at, p.page_id, s.device, s.ts
  from (
    select r.properties ->> '$session_id' as sid,
           min(r.occurred_at) as first_at, max(r.occurred_at) as last_at,
           (array_agg(r.distinct_id order by r.occurred_at))[1] as first_distinct,
           (array_agg(core.normalize_url(r.properties ->> '$current_url') order by r.occurred_at) filter (where r.properties ->> '$current_url' is not null))[1] as first_url,
           (array_agg(r.properties ->> '$device_type' order by r.occurred_at) filter (where r.properties ->> '$device_type' is not null))[1] as device,
           (array_agg(core.classify_traffic(r.properties, r.distinct_id)
              order by case core.classify_traffic(r.properties, r.distinct_id) when 'playwright' then 1 when 'internal_mobile' then 2 else 3 end))[1] as ts
    from raw.posthog_events r
    where r.id = any (v_ids) and coalesce(r.properties ->> '$session_id', '') <> ''
    group by r.properties ->> '$session_id'
  ) s
  join core.visitors v on v.distinct_id = s.first_distinct
  left join core.pages p on p.page_url = s.first_url
  on conflict (session_id) do update set
    started_at = least(core.sessions.started_at, excluded.started_at),
    ended_at = greatest(core.sessions.ended_at, excluded.ended_at),
    landing_page_id = case when excluded.started_at < core.sessions.started_at then excluded.landing_page_id else core.sessions.landing_page_id end,
    device_type = coalesce(core.sessions.device_type, excluded.device_type),
    traffic_source = case when core.sessions.traffic_source = 'public' then excluded.traffic_source else core.sessions.traffic_source end;
  get diagnostics v_sess = row_count;

  insert into core.events (event_uuid, visitor_id, session_id, page_id, event_name, occurred_at, properties,
                           traffic_source, site_host, site_env, product_id, product_category, list_name, position)
  select r.event_uuid, v.visitor_id, nullif(r.properties ->> '$session_id', ''), p.page_id,
         r.event_name, r.occurred_at, r.properties,
         core.classify_traffic(r.properties, r.distinct_id),
         r.properties ->> '$host', r.properties ->> 'site_env',
         r.properties ->> 'product_id', r.properties ->> 'product_category',
         r.properties ->> 'list_name', core.try_numeric(r.properties ->> 'position')::integer
  from raw.posthog_events r
  left join core.visitors v on v.distinct_id = r.distinct_id
  left join core.pages p on p.page_url = core.normalize_url(r.properties ->> '$current_url')
  where r.id = any (v_ids)
  on conflict (event_uuid) do nothing;
  get diagnostics v_ev = row_count;

  insert into analytics.page_interactions (
    event_uuid, page_id, visitor_id, session_id, device_type, interaction_type,
    x, y, viewport_width, viewport_height, doc_width, doc_height, x_ratio, y_ratio, element_selector, occurred_at, traffic_source)
  select e.event_uuid, e.page_id, e.visitor_id, e.session_id, e.properties ->> '$device_type',
         case e.event_name when 'lab_click' then 'click' else 'scroll' end,
         case when e.event_name = 'lab_click' then core.try_numeric(e.properties ->> 'lab_x') end,
         case when e.event_name = 'lab_click' then core.try_numeric(e.properties ->> 'lab_y') end,
         core.try_numeric(e.properties ->> 'lab_vw')::integer, core.try_numeric(e.properties ->> 'lab_vh')::integer,
         core.try_numeric(e.properties ->> 'lab_doc_w')::integer, core.try_numeric(e.properties ->> 'lab_doc_h')::integer,
         case when e.event_name = 'lab_click' and core.try_numeric(e.properties ->> 'lab_x') is not null
                   and coalesce(core.try_numeric(e.properties ->> 'lab_doc_w'), 0) > 0
              then least(greatest(core.try_numeric(e.properties ->> 'lab_x') / core.try_numeric(e.properties ->> 'lab_doc_w'), 0), 0.9999) end,
         case when e.event_name = 'lab_click' and core.try_numeric(e.properties ->> 'lab_y') is not null
                   and coalesce(core.try_numeric(e.properties ->> 'lab_doc_h'), 0) > 0
              then least(greatest(core.try_numeric(e.properties ->> 'lab_y') / core.try_numeric(e.properties ->> 'lab_doc_h'), 0), 0.9999)
              when e.event_name = 'lab_scroll_milestone' and core.try_numeric(e.properties ->> 'lab_depth_pct') is not null
              then least(greatest(core.try_numeric(e.properties ->> 'lab_depth_pct') / 100, 0), 1) end,
         left(e.properties ->> 'lab_selector', 300), e.occurred_at, e.traffic_source
  from core.events e
  where e.event_uuid in (select event_uuid from raw.posthog_events where id = any (v_ids))
    and e.event_name in ('lab_click', 'lab_scroll_milestone') and e.page_id is not null
  on conflict (event_uuid) do nothing;
  get diagnostics v_int = row_count;

  update raw.posthog_events set processed = true where id = any (v_ids);

  return jsonb_build_object('processed', array_length(v_ids, 1), 'visitors_touched', v_vis, 'pages_new', v_pages,
    'sessions_touched', v_sess, 'events_inserted', v_ev, 'interactions_inserted', v_int,
    'min_date', analytics.local_date(v_min), 'max_date', analytics.local_date(v_max));
end
$function$;

-- Điền cột mới cho dữ liệu đã có
update core.events e set
  traffic_source = core.classify_traffic(e.properties, null),
  site_host = e.properties ->> '$host', site_env = e.properties ->> 'site_env',
  product_id = e.properties ->> 'product_id', product_category = e.properties ->> 'product_category',
  list_name = e.properties ->> 'list_name', position = core.try_numeric(e.properties ->> 'position')::integer;
update analytics.page_interactions i set traffic_source = e.traffic_source from core.events e where e.event_uuid = i.event_uuid;
update core.sessions s set traffic_source = x.ts from (
  select session_id, (array_agg(traffic_source order by case traffic_source when 'playwright' then 1 when 'internal_mobile' then 2 else 3 end))[1] ts
  from core.events where session_id is not null group by 1) x where x.session_id = s.session_id;

create or replace function analytics.refresh_product_metrics(p_from date, p_to date)
returns jsonb language plpgsql set search_path = pg_catalog, public as $$
declare v_p int; v_c int;
begin
  delete from analytics.daily_product_metrics where metric_date between p_from and p_to;
  insert into analytics.daily_product_metrics
  select analytics.local_date(e.occurred_at), e.product_id, e.traffic_source,
         count(*) filter (where e.event_name = 'product_viewed'),
         count(*) filter (where e.event_name = 'product_clicked'),
         count(*) filter (where e.event_name = 'add_to_cart'),
         count(distinct e.visitor_id)
  from core.events e
  where e.product_id is not null and e.event_name in ('product_viewed','product_clicked','add_to_cart')
    and analytics.local_date(e.occurred_at) between p_from and p_to
  group by 1,2,3;
  get diagnostics v_p = row_count;

  delete from analytics.daily_category_metrics where metric_date between p_from and p_to;
  insert into analytics.daily_category_metrics
  select analytics.local_date(e.occurred_at), e.product_category, e.traffic_source,
         count(*) filter (where e.event_name in ('product_viewed','category_viewed')),
         count(*) filter (where e.event_name = 'product_clicked'),
         count(*) filter (where e.event_name = 'add_to_cart'),
         count(distinct e.visitor_id)
  from core.events e
  where e.product_category is not null and e.event_name in ('product_viewed','product_clicked','add_to_cart')
    and analytics.local_date(e.occurred_at) between p_from and p_to
  group by 1,2,3;
  get diagnostics v_c = row_count;
  return jsonb_build_object('product_rows', v_p, 'category_rows', v_c);
end $$;

create or replace function raw.acquire_lock(p_source text, p_owner text, p_minutes int default 8)
returns boolean language plpgsql set search_path = pg_catalog, public as $$
declare n int;
begin
  update raw.sync_state set locked_until = now() + make_interval(mins => p_minutes), locked_by = p_owner
  where source = p_source and (locked_until is null or locked_until < now());
  get diagnostics n = row_count;
  return n = 1;
end $$;

create or replace function raw.release_lock(p_source text, p_owner text)
returns void language sql set search_path = pg_catalog, public as $$
  update raw.sync_state set locked_until = null, locked_by = null where source = p_source and locked_by = p_owner;
$$;
