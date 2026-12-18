#!/bin/bash
# Weekly encrypted backup of the production Supabase project, on this Mac
# (since 2026-12-18; before, the GitHub workflow "Supabase Maintenance").
# Also pings production (keep-alive).
#
#   scripts/backup-prod.sh            run it now
#   scripts/install-backup-schedule.sh   runs it every Monday (launchd)
#
# Same folder as before (supabase/RESTORE.md): backup/roles.sql, schema.sql,
# data.sql, storage-setup.sql and backup/storage/<bucket>/… with every file.
# Uses the logged-in Supabase CLI and the linked project (supabase/.temp),
# so no database password is stored anywhere; the Storage files come with
# the service key the CLI hands out. Needs Docker (Colima; started if off),
# age, the age key ~/.config/blindensport/supabase-backup-age.key.
# Result: $BACKUP_DIR/supabase-prod-<date>.tar.gz.age (newest 8 kept), and a
# copy on the nuc (~/bsg-backup, newest 8), which cannot read it.
# Log: ~/Library/Logs/bsg-backup.log; a failure shows a notification.
set -euo pipefail
export PATH=/opt/homebrew/bin:/usr/local/bin:$PATH
cd "$(dirname "$0")/.."

REF=dehtuoejbnunehevchtg
URL=https://$REF.supabase.co
ANON=sb_publishable_94kVc4kr24j-M2f1vI9bCA_r9C1k8ky
KEY=$HOME/.config/blindensport/supabase-backup-age.key
BACKUP_DIR=${BACKUP_DIR:-$HOME/Library/Application Support/BlindensportGraz/backups}
NUC=${NUC_HOST:-nuc.a11y.it}
STAMP=$(date +%Y-%m-%d)

notify_failure() {
    osascript -e "display notification \"Backup der Produktionsdatenbank fehlgeschlagen, siehe ~/Library/Logs/bsg-backup.log\" with title \"Blindensport Graz\"" 2>/dev/null || true
}
trap 'notify_failure' ERR

log() { echo "$(date '+%F %T') $*"; }

[ "$(cat supabase/.temp/project-ref 2>/dev/null)" = "$REF" ] || { log "supabase/ is not linked to prod ($REF)"; exit 1; }
[ -f "$KEY" ] || { log "age key $KEY missing"; exit 1; }

log "keep-alive"
curl -fsS -X POST "$URL/rest/v1/rpc/ping" -H "apikey: $ANON" -H "Content-Type: application/json" -d '{}' >/dev/null

docker info >/dev/null 2>&1 || { log "starting Colima"; colima start >/dev/null 2>&1; }

WORK=$(mktemp -d)
chmod 700 "$WORK"
cleanup() { find "$WORK" -type f -exec rm -P {} + 2>/dev/null; rm -rf "$WORK"; }
trap cleanup EXIT
B=$WORK/backup
mkdir -p "$B/storage"

log "database"
supabase db dump --linked -f "$B/schema.sql" 2>/dev/null
supabase db dump --linked --role-only -f "$B/roles.sql" 2>/dev/null
supabase db dump --linked --data-only --schema auth,public -f "$B/data.sql" 2>/dev/null

log "storage setup"
supabase db query --remote --read-only --output-format json "select line from (
  select 0 o, '' k, '-- Buckets and storage.objects policies, from the backup (supabase/RESTORE.md step 3).' line
  union all
  select 1, id, format('insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values (%L, %L, %L, %s, %L) on conflict (id) do update set public = excluded.public, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;',
         id, name, public, coalesce(file_size_limit::text, 'null'), allowed_mime_types) from storage.buckets
  union all
  select 2, policyname, format('drop policy if exists %I on storage.objects; create policy %I on storage.objects as %s for %s to %s%s%s;',
         policyname, policyname, permissive, cmd, array_to_string(roles, ', '),
         case when qual is not null then ' using (' || qual || ')' else '' end,
         case when with_check is not null then ' with check (' || with_check || ')' else '' end)
  from pg_policies where schemaname = 'storage' and tablename = 'objects') s order by o, k" 2>/dev/null \
  | python3 -c 'import json,sys; d=json.load(sys.stdin); [print(r["line"]) for r in (d if isinstance(d,list) else d["rows"])]' > "$B/storage-setup.sql"
[ "$(grep -c '^insert into storage.buckets' "$B/storage-setup.sql")" -gt 0 ] || { log "storage setup empty"; exit 1; }

log "storage files"
SERVICE_KEY=$(supabase projects api-keys --project-ref "$REF" --reveal --output json 2>/dev/null \
  | python3 -c 'import json,sys; d=json.load(sys.stdin); d=d if isinstance(d,list) else d.get("keys",d); print([k["api_key"] for k in d if k.get("name")=="service_role"][0])')
SERVICE_KEY=$SERVICE_KEY python3 scripts/storage_dump.py "$URL" "$B/storage"

log "encrypt"
mkdir -p "$BACKUP_DIR"
OUT="$BACKUP_DIR/supabase-prod-$STAMP.tar.gz.age"
tar -C "$WORK" -czf - backup | age -r "$(age-keygen -y "$KEY")" > "$OUT.part"
mv "$OUT.part" "$OUT"
ls -1t "$BACKUP_DIR"/supabase-prod-*.tar.gz.age | tail -n +9 | while read -r f; do rm -f "$f"; done

log "copy to the nuc"
ssh -o BatchMode=yes "$NUC" 'mkdir -p ~/bsg-backup && chmod 700 ~/bsg-backup'
scp -q "$OUT" "$NUC:bsg-backup/"
ssh -o BatchMode=yes "$NUC" 'ls -1t ~/bsg-backup/supabase-prod-*.tar.gz.age | tail -n +9 | xargs -r rm -f'

log "ok $(basename "$OUT") $(du -h "$OUT" | cut -f1), $(grep -c '^insert into storage.buckets' "$B/storage-setup.sql") buckets, $(find "$B/storage" -type f | wc -l | tr -d ' ') files"
