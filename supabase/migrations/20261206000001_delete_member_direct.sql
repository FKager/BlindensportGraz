-- Root deletes a member entry directly from the app (button in the detail,
-- swipe in the list; user request 2026-12-06): no "delete" status needed
-- first. Refused while the entry is still in a team, naming the teams, so
-- attendance and PRAE amounts of past months are never removed with it.
create or replace function public.delete_member(target uuid, confirm_name text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  entry public.members%rowtype;
  normalized text;
  team_names text;
begin
  -- roles.assign is the root-only permission (role_permissions).
  if not public.has_permission('roles.assign') then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  select * into entry from public.members where id = target;
  if not found then
    raise exception 'unknown member' using errcode = 'P0002';
  end if;
  normalized := lower(regexp_replace(btrim(coalesce(confirm_name, '')), '\s+', ' ', 'g'));
  if normalized <> lower(regexp_replace(btrim(entry.first_name || ' ' || entry.last_name), '\s+', ' ', 'g')) then
    raise exception 'confirmation does not match the member name'
      using errcode = '42501', hint = 'member_confirm_mismatch';
  end if;
  select string_agg(distinct t.name, ', ' order by t.name) into team_names
    from public.team_memberships m join public.teams t on t.id = m.team_id
   where m.member_id = target;
  if team_names is not null then
    raise exception 'member is still in a team'
      using errcode = '42501', hint = 'member_in_team', detail = team_names;
  end if;
  -- member_private predates members and has no foreign key to it.
  delete from public.member_private where member_id = target;
  delete from public.members where id = target;
end;
$$;
