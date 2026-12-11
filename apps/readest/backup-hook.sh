# shellcheck shell=bash
# Logical backup of Readest's Supabase schemas (auth, public, readest_meta)
# while Postgres is running. Book files live in Cloudflare R2.

compose exec -T db pg_dump -U supabase_admin -d postgres \
  --schema=auth --schema=public --schema=readest_meta </dev/null |
  gzip >"$STAGE/readest.sql.gz"
gunzip -t "$STAGE/readest.sql.gz"
