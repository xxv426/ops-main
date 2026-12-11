# shellcheck shell=bash
dump=$RESTORE_DIR/readest.sql.gz
gunzip -t "$dump"
gunzip -c "$dump" | grep -q "PostgreSQL database dump complete"
echo "readest tables: $(gunzip -c "$dump" | grep -c '^CREATE TABLE')"
