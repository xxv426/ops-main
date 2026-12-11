# shellcheck shell=bash
# Runs with the app stopped. Starts only Postgres, drops the unused storage
# schema (whose FK references auth.users) alongside auth/public/readest_meta,
# recreates public with Supabase default privileges, and restores atomically.

gunzip -t "$RESTORE_DIR/readest.sql.gz"
compose up -d db
for _ in $(seq 1 30); do
  if compose exec -T db pg_isready -U supabase_admin -d postgres </dev/null >/dev/null; then
    break
  fi
  sleep 2
done

{
  cat <<'SQL'
DROP SCHEMA IF EXISTS storage, readest_meta, public, auth CASCADE;
CREATE SCHEMA public;
GRANT USAGE ON SCHEMA public TO postgres, anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO postgres, anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON FUNCTIONS TO postgres, anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON SEQUENCES TO postgres, anon, authenticated, service_role;
SQL
  gunzip -c "$RESTORE_DIR/readest.sql.gz"
} | compose exec -T db psql -U supabase_admin -d postgres -q -v ON_ERROR_STOP=1 --single-transaction >/dev/null
