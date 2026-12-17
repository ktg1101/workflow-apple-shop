-- RLS bật trên mọi bảng; chỉ n8n_ingest có chính sách đọc/ghi.
do $$ declare t record; begin
  for t in select schemaname, tablename from pg_tables where schemaname in ('raw','core','analytics','ops') loop
    execute format('drop policy if exists n8n_ingest_all on %I.%I', t.schemaname, t.tablename);
    execute format('create policy n8n_ingest_all on %I.%I for all to n8n_ingest using (true) with check (true)', t.schemaname, t.tablename);
  end loop;
end $$;
