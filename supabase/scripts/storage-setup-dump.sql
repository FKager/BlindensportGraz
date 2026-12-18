-- Run by hand with psql (the weekly scripts/backup-prod.sh sends the same selects): prints SQL
-- that re-creates the Storage buckets and the storage.objects policies
-- (backup/storage-setup.sql). `supabase db dump` leaves the storage schema out,
-- and a restore doesn't run the migrations that create them (code review
-- 2026-12-02). Tested: drop all storage.objects policies locally, apply the
-- output → the same 16 policies, no differences.
\pset tuples_only on
\pset format unaligned
select '-- Buckets and storage.objects policies, from the backup (supabase/RESTORE.md step 3).';
select format('insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values (%L, %L, %L, %s, %L) on conflict (id) do update set public = excluded.public, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;',
              id, name, public, coalesce(file_size_limit::text, 'null'), allowed_mime_types)
from storage.buckets order by id;
select format('drop policy if exists %I on storage.objects; create policy %I on storage.objects as %s for %s to %s%s%s;',
              policyname, policyname, permissive, cmd, array_to_string(roles, ', '),
              case when qual is not null then ' using (' || qual || ')' else '' end,
              case when with_check is not null then ' with check (' || with_check || ')' else '' end)
from pg_policies where schemaname = 'storage' and tablename = 'objects' order by policyname;
