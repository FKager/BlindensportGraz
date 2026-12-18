# Restoring a production backup

`scripts/backup-prod.sh` makes an encrypted backup every Monday at 05:17 on
Franz's Mac (launchd, `scripts/install-backup-schedule.sh`; a sleeping Mac runs
it on wake; log `~/Library/Logs/bsg-backup.log`, a failure shows a
notification). Until 2026-12-18 the GitHub workflow "Supabase Maintenance" did
this. It keeps the newest 8 in
`~/Library/Application Support/BlindensportGraz/backups/` and copies each to the
nuc (`~/bsg-backup/`, newest 8), which cannot read them:

- `backup/roles.sql`, `backup/schema.sql`, `backup/data.sql`: the database
  (roles, schema, data of `auth` and `public`), via the logged-in Supabase CLI
  and the linked project (no database password stored).
- `backup/storage-setup.sql`: the Storage buckets and their access policies.
- `backup/storage/<bucket>/…`: every file in Supabase Storage (tournament
  documents, event photos, receipts, profile photos), via the service key.

Encrypted with [age](https://age-encryption.org) for the key
`~/.config/blindensport/supabase-backup-age.key` on Franz's Mac — keep a copy
in the password manager: without it no backup can be read.

The database part was restored successfully into a scratch local Supabase on
2026-11-22 (backup of 2026-11-16: all tables, 86 policies, RLS on everywhere,
anonymous reads behave as in production).

## 1. Get and decrypt a backup

```sh
mkdir -p ~/restore && chmod 700 ~/restore && cd ~/restore
f="$HOME/Library/Application Support/BlindensportGraz/backups/supabase-prod-2026-12-21.tar.gz.age"
# (or from the nuc: scp nuc.a11y.it:bsg-backup/supabase-prod-2026-12-21.tar.gz.age .)
age -d -i ~/.config/blindensport/supabase-backup-age.key "$f" | tar xzf -
```

The plain files contain everything (SVNR, IBAN, …): delete them when done
(`rm -P backup/*.sql; rm -rf backup`).

## 2. Restore the database

Into a **new, empty** project (a fresh Supabase project, or a scratch local one
— never over a database that still has data). The order and the
`session_replication_role` line are Supabase's documented restore:

```sh
psql "$TARGET_DB_URL" --single-transaction -v ON_ERROR_STOP=1 \
  -f backup/roles.sql -f backup/schema.sql \
  -c 'SET session_replication_role = replica' -f backup/data.sql
```

For a hosted project, `TARGET_DB_URL` is the session pooler URL from the
dashboard (Connect). For a local scratch stack, run it in the database
container as `supabase_admin` (the `postgres` user may not change Supabase's
reserved roles in `roles.sql`):

```sh
docker cp backup/. supabase_db_<project_id>:/tmp/restore/
docker exec supabase_db_<project_id> psql -U supabase_admin -d postgres --single-transaction -v ON_ERROR_STOP=1 \
  -f /tmp/restore/roles.sql -f /tmp/restore/schema.sql \
  -c 'SET session_replication_role = replica' -f /tmp/restore/data.sql
```

A scratch local stack next to the normal one: `supabase init` in an empty
folder, a different `project_id` and ports (e.g. 554xx) in its `config.toml`,
copy the `*-version` files from this repo's `supabase/.temp/` so no new
images are downloaded, then `supabase start -x studio,imgproxy,logflare,vector,supavisor,realtime,edge-runtime,postgres-meta,mailpit`.
Remove it afterwards with `supabase stop --no-backup`.

## 3. Restore the files

The buckets and their access policies are not in the database dumps (the
storage schema is Supabase's own) and a restore doesn't run the migrations,
so create them first from the backup's `storage-setup.sql` (buckets with
their size limits and types, every policy on `storage.objects`):

```sh
psql "$TARGET_DB_URL" -v ON_ERROR_STOP=1 -f backup/storage-setup.sql
```

Then upload the files with the target project's Storage S3 access key
(dashboard: Project Settings → Storage → S3 Access Keys):

```sh
export AWS_ACCESS_KEY_ID=… AWS_SECRET_ACCESS_KEY=… AWS_DEFAULT_REGION=eu-central-1
endpoint=https://<target-ref>.storage.supabase.co/storage/v1/s3
for dir in backup/storage/*/; do
  aws s3 sync "$dir" "s3://$(basename "$dir")" --endpoint-url "$endpoint"
done
```

## 4. Check

- `select count(*)` on `members`, `events`, `attendances`, `auth.users`
  matches what you expect; `select count(*) from public.user_roles where role = 'root'` > 0.
- No table without RLS: `select tablename from pg_tables t join pg_class c on c.relname = t.tablename and c.relnamespace = 'public'::regnamespace where schemaname = 'public' and not c.relrowsecurity` returns nothing.
- Signed out, `GET /rest/v1/public_schedule` works and `GET /rest/v1/members` returns `[]`.
- Then point the web UI (`cutover.sh <env> webui`) and the app at the new project.
