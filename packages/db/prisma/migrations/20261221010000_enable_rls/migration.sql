-- Row Level Security on every table.
--
-- Supabase serves the public schema through its Data API (PostgREST) to the
-- `anon` and `authenticated` roles, and `anon`'s key is public by design. With
-- RLS off, every table could be read and written with that key - the dashboard
-- flags them "UNRESTRICTED". Enabling RLS with no policies closes the Data API
-- entirely.
--
-- The web app and the worker are unaffected: they connect through Prisma as the
-- role that owns these tables (`postgres` on Supabase, which also has
-- BYPASSRLS), and an owner is not subject to RLS unless it is FORCEd, which is
-- deliberately not done here. No rows are changed.

DO $$
DECLARE
  t record;
BEGIN
  FOR t IN
    SELECT c.relname
    FROM pg_class c
    WHERE c.relnamespace = current_schema()::regnamespace
      AND c.relkind IN ('r', 'p')
      AND NOT c.relrowsecurity
  LOOP
    EXECUTE format('ALTER TABLE %I.%I ENABLE ROW LEVEL SECURITY', current_schema(), t.relname);
  END LOOP;
END $$;

-- Tables added by later migrations get RLS the moment they are created, so a
-- new model can never ship unrestricted. Limited to the `public` schema: other
-- schemas (auth, storage, realtime) belong to Supabase's own services, whose
-- tables are owned by other roles.
CREATE OR REPLACE FUNCTION enable_rls_on_new_tables()
RETURNS event_trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  obj record;
BEGIN
  FOR obj IN
    SELECT *
    FROM pg_event_trigger_ddl_commands()
    WHERE object_type = 'table'
      AND schema_name = 'public'
      AND command_tag IN ('CREATE TABLE', 'CREATE TABLE AS', 'SELECT INTO')
  LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', obj.object_identity);
  END LOOP;
END $$;

DROP EVENT TRIGGER IF EXISTS enable_rls_on_new_tables;
CREATE EVENT TRIGGER enable_rls_on_new_tables
  ON ddl_command_end
  WHEN TAG IN ('CREATE TABLE', 'CREATE TABLE AS', 'SELECT INTO')
  EXECUTE FUNCTION enable_rls_on_new_tables();

-- Not callable through the Data API's RPC endpoint either. The Supabase roles
-- only exist on Supabase, so they are revoked only where they exist.
REVOKE ALL ON FUNCTION enable_rls_on_new_tables() FROM PUBLIC;
DO $$
DECLARE
  r text;
BEGIN
  FOREACH r IN ARRAY ARRAY['anon', 'authenticated'] LOOP
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
      EXECUTE format('REVOKE ALL ON FUNCTION enable_rls_on_new_tables() FROM %I', r);
    END IF;
  END LOOP;
END $$;
