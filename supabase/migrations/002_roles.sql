-- =============================================================================
-- 002_roles.sql  -  least-privilege database users (run AFTER 001_init.sql)
--
-- !! Replace BOTH CHANGE_ME_* passwords before running. Never commit real ones. !!
--
-- n8n_etl   : used by n8n (read/write all four schemas, execute functions)
-- bi_reader : used by Metabase / analysts (read-only)
--
-- Supabase pooler login names are "<role>.<project-ref>", e.g. n8n_etl.abcdefghijkl
-- =============================================================================

do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'n8n_etl') then
    create role n8n_etl login password 'CHANGE_ME_ETL_PASSWORD';
  end if;
  if not exists (select 1 from pg_roles where rolname = 'bi_reader') then
    create role bi_reader login password 'CHANGE_ME_BI_PASSWORD';
  end if;
end
$$;

-- On Supabase the `postgres` role must be a member to hand out ownership-derived default privileges.
grant n8n_etl, bi_reader to postgres;

-- ---- n8n_etl ---------------------------------------------------------------
grant usage on schema raw, core, analytics, lab to n8n_etl;
grant select, insert, update, delete on all tables    in schema raw, core, analytics, lab to n8n_etl;
grant usage, select                  on all sequences in schema raw, core, analytics, lab to n8n_etl;
grant execute                        on all functions in schema raw, core, analytics, lab to n8n_etl;

alter default privileges in schema raw, core, analytics, lab
  grant select, insert, update, delete on tables    to n8n_etl;
alter default privileges in schema raw, core, analytics, lab
  grant usage, select                  on sequences to n8n_etl;
alter default privileges in schema raw, core, analytics, lab
  grant execute                        on functions to n8n_etl;

-- ---- bi_reader (no access to raw payloads) ---------------------------------
grant usage on schema core, analytics, lab to bi_reader;
grant select on all tables in schema core, analytics, lab to bi_reader;
alter default privileges in schema core, analytics, lab
  grant select on tables to bi_reader;
