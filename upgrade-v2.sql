-- Chris Class 2.0 – Schulzugang, globale Administration und gemeinsamer Klassen-/Schulkalender
-- In Supabase SQL Editor ausführen, nachdem die bestehende Chris-Class-Datenbank eingerichtet ist.
-- WICHTIG: Vorher ein Datenbank-Backup erstellen. Dieses Upgrade löscht keine bestehenden Tabellen.

create extension if not exists pgcrypto;

-- 1) Profile: jeder neue Auth-Account startet als pending.
create table if not exists public.cc_account_profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default 'Schüler',
  school_name text not null default '',
  grade text not null default '',
  class_name text not null default '',
  approval_status text not null default 'pending'
    check (approval_status in ('pending','approved','rejected','suspended')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Global admins werden ausschließlich serverseitig in dieser Tabelle eingetragen.
create table if not exists public.cc_global_admins (
  user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

create or replace function public.cc_is_global_admin()
returns boolean
language sql stable security definer
set search_path = public
as $$
  select exists (
    select 1 from public.cc_global_admins a
    where a.user_id = auth.uid()
  );
$$;

revoke all on function public.cc_is_global_admin() from public, anon;
grant execute on function public.cc_is_global_admin() to authenticated;

-- Profil aus den Metadaten der Registrierung anlegen.
create or replace function public.cc_create_account_profile()
returns trigger
language plpgsql security definer
set search_path = public
as $$
begin
  insert into public.cc_account_profiles
    (user_id, display_name, school_name, grade, class_name, approval_status)
  values (
    new.id,
    coalesce(nullif(trim(new.raw_user_meta_data->>'display_name'), ''), split_part(coalesce(new.email,''),'@',1)),
    coalesce(trim(new.raw_user_meta_data->>'school_name'), ''),
    coalesce(trim(new.raw_user_meta_data->>'grade'), ''),
    upper(coalesce(trim(new.raw_user_meta_data->>'class_name'), '')),
    'pending'
  )
  on conflict (user_id) do nothing;
  return new;
end;
$$;

drop trigger if exists cc_auth_user_profile on auth.users;
create trigger cc_auth_user_profile
after insert on auth.users
for each row execute function public.cc_create_account_profile();

alter table public.cc_account_profiles enable row level security;
alter table public.cc_global_admins enable row level security;

drop policy if exists "profile self read" on public.cc_account_profiles;
create policy "profile self read" on public.cc_account_profiles
for select to authenticated
using (user_id = auth.uid() or public.cc_is_global_admin());

drop policy if exists "profile self update limited" on public.cc_account_profiles;
create policy "profile self update limited" on public.cc_account_profiles
for update to authenticated
using (user_id = auth.uid() and approval_status = 'pending')
with check (user_id = auth.uid() and approval_status = 'pending');

drop policy if exists "admin reads admins" on public.cc_global_admins;
create policy "admin reads admins" on public.cc_global_admins
for select to authenticated
using (user_id = auth.uid() or public.cc_is_global_admin());

revoke all on public.cc_account_profiles from anon, authenticated;
grant select, update on public.cc_account_profiles to authenticated;
revoke all on public.cc_global_admins from anon, authenticated;
grant select on public.cc_global_admins to authenticated;

-- Eigene Profil-/Zugangsinfo abfragen.
create or replace function public.cc_my_access()
returns jsonb
language plpgsql stable security definer
set search_path = public
as $$
declare p public.cc_account_profiles;
begin
  if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
  select * into p from public.cc_account_profiles where user_id = auth.uid();
  if not found then raise exception 'Profil fehlt'; end if;
  return jsonb_build_object(
    'user_id', p.user_id,
    'display_name', p.display_name,
    'school_name', p.school_name,
    'grade', p.grade,
    'class_name', p.class_name,
    'approval_status', p.approval_status,
    'is_admin', public.cc_is_global_admin()
  );
end;
$$;

-- Admin: Nutzerübersicht inkl. Auth-E-Mail.
create or replace function public.cc_admin_users()
returns table(
  user_id uuid,
  email text,
  display_name text,
  school_name text,
  grade text,
  class_name text,
  approval_status text,
  created_at timestamptz
)
language plpgsql stable security definer
set search_path = public, auth
as $$
begin
  if not public.cc_is_global_admin() then raise exception 'Keine Adminberechtigung'; end if;
  return query
    select p.user_id, u.email, p.display_name, p.school_name, p.grade,
           p.class_name, p.approval_status, p.created_at
    from public.cc_account_profiles p
    join auth.users u on u.id = p.user_id
    order by p.created_at desc;
end;
$$;

create or replace function public.cc_admin_set_user_status(
  p_user_id uuid,
  p_status text
)
returns boolean
language plpgsql security definer
set search_path = public
as $$
begin
  if not public.cc_is_global_admin() then raise exception 'Keine Adminberechtigung'; end if;
  if p_status not in ('approved','rejected','suspended','pending') then
    raise exception 'Ungültiger Status';
  end if;
  update public.cc_account_profiles
     set approval_status = p_status, updated_at = now()
   where user_id = p_user_id;
  if not found then raise exception 'Nutzer nicht gefunden'; end if;
  return true;
end;
$$;

revoke all on function public.cc_my_access() from public, anon;
revoke all on function public.cc_admin_users() from public, anon;
revoke all on function public.cc_admin_set_user_status(uuid,text) from public, anon;
grant execute on function public.cc_my_access() to authenticated;
grant execute on function public.cc_admin_users() to authenticated;
grant execute on function public.cc_admin_set_user_status(uuid,text) to authenticated;

-- 2) Gemeinsamer Kalender.
create table if not exists public.cc_calendar_events (
  id uuid primary key default gen_random_uuid(),
  created_by uuid not null references auth.users(id) on delete cascade,
  title text not null check (char_length(trim(title)) between 2 and 120),
  description text not null default '',
  event_type text not null default 'Wichtiger Termin',
  starts_at timestamptz not null,
  ends_at timestamptz,
  visibility text not null check (visibility in ('private','class','school')),
  school_name text not null,
  grade text not null default '',
  class_name text not null default '',
  approval_status text not null default 'pending'
    check (approval_status in ('pending','approved','rejected')),
  created_at timestamptz not null default now(),
  check (ends_at is null or ends_at >= starts_at)
);

create index if not exists cc_calendar_events_scope_idx
on public.cc_calendar_events (school_name, grade, class_name, starts_at);

alter table public.cc_calendar_events enable row level security;
revoke all on public.cc_calendar_events from anon, authenticated;
grant select, insert, update, delete on public.cc_calendar_events to authenticated;

drop policy if exists "calendar read visible" on public.cc_calendar_events;
create policy "calendar read visible" on public.cc_calendar_events
for select to authenticated
using (
  created_by = auth.uid()
  or public.cc_is_global_admin()
  or (
    approval_status = 'approved'
    and exists (
      select 1 from public.cc_account_profiles p
      where p.user_id = auth.uid()
        and p.approval_status = 'approved'
        and p.school_name = cc_calendar_events.school_name
        and (
          (cc_calendar_events.visibility = 'school')
          or (cc_calendar_events.visibility = 'class'
              and p.grade = cc_calendar_events.grade
              and p.class_name = cc_calendar_events.class_name)
        )
    )
  )
);

drop policy if exists "calendar submit own" on public.cc_calendar_events;
create policy "calendar submit own" on public.cc_calendar_events
for insert to authenticated
with check (
  created_by = auth.uid()
  and approval_status = 'pending'
  and exists (
    select 1 from public.cc_account_profiles p
    where p.user_id = auth.uid() and p.approval_status = 'approved'
      and p.school_name = cc_calendar_events.school_name
  )
);

drop policy if exists "calendar owner delete own pending" on public.cc_calendar_events;
create policy "calendar owner delete own pending" on public.cc_calendar_events
for delete to authenticated
using (created_by = auth.uid() and approval_status = 'pending');

drop policy if exists "calendar admin manage" on public.cc_calendar_events;
create policy "calendar admin manage" on public.cc_calendar_events
for all to authenticated
using (public.cc_is_global_admin())
with check (public.cc_is_global_admin());

-- Admin moderation for submitted calendar events.
create or replace function public.cc_admin_calendar_events()
returns setof public.cc_calendar_events
language plpgsql stable security definer
set search_path = public
as $$
begin
  if not public.cc_is_global_admin() then raise exception 'Keine Adminberechtigung'; end if;
  return query select * from public.cc_calendar_events
  where approval_status = 'pending' order by created_at asc;
end;
$$;

create or replace function public.cc_admin_set_event_status(p_event_id uuid, p_status text)
returns boolean
language plpgsql security definer
set search_path = public
as $$
begin
  if not public.cc_is_global_admin() then raise exception 'Keine Adminberechtigung'; end if;
  if p_status not in ('approved','rejected') then raise exception 'Ungültiger Status'; end if;
  update public.cc_calendar_events
     set approval_status = p_status
   where id = p_event_id;
  if not found then raise exception 'Termin nicht gefunden'; end if;
  return true;
end;
$$;

revoke all on function public.cc_admin_calendar_events() from public, anon;
revoke all on function public.cc_admin_set_event_status(uuid,text) from public, anon;
grant execute on function public.cc_admin_calendar_events() to authenticated;
grant execute on function public.cc_admin_set_event_status(uuid,text) to authenticated;

-- 3) Abonnement-Metadaten. Zahlungsstatus darf später nur von einem verifizierten
-- Server-Webhook aktualisiert werden – niemals direkt aus dem Browser.
create table if not exists public.cc_subscriptions (
  user_id uuid primary key references auth.users(id) on delete cascade,
  provider text not null default 'stripe',
  provider_customer_id text,
  provider_subscription_id text unique,
  status text not null default 'inactive'
    check (status in ('inactive','trialing','active','past_due','cancelled','expired')),
  current_period_end timestamptz,
  updated_at timestamptz not null default now()
);

alter table public.cc_subscriptions enable row level security;
revoke all on public.cc_subscriptions from anon, authenticated;
grant select on public.cc_subscriptions to authenticated;

drop policy if exists "subscription self read" on public.cc_subscriptions;
create policy "subscription self read" on public.cc_subscriptions
for select to authenticated
using (user_id = auth.uid() or public.cc_is_global_admin());

-- 4) Online-Präsenz als flüchtige Sessiondaten. Keine genaue Standorterfassung.
create table if not exists public.cc_presence (
  user_id uuid primary key references auth.users(id) on delete cascade,
  last_seen timestamptz not null default now(),
  activity text not null default 'online'
    check (activity in ('online','studying','break'))
);

alter table public.cc_presence enable row level security;
revoke all on public.cc_presence from anon, authenticated;
grant select, insert, update, delete on public.cc_presence to authenticated;

drop policy if exists "presence school peers" on public.cc_presence;
create policy "presence school peers" on public.cc_presence
for select to authenticated
using (
  exists (
    select 1 from public.cc_account_profiles me
    join public.cc_account_profiles peer on peer.user_id = cc_presence.user_id
    where me.user_id = auth.uid()
      and me.approval_status = 'approved'
      and peer.approval_status = 'approved'
      and me.school_name = peer.school_name
  )
);

drop policy if exists "presence own write" on public.cc_presence;
create policy "presence own write" on public.cc_presence
for all to authenticated
using (user_id = auth.uid())
with check (user_id = auth.uid());

-- 5) Beispiel: Admin einmalig manuell eintragen.
-- Zuerst deinen Account in Supabase Authentication anlegen.
-- Dann dessen UUID hier einsetzen und die Kommentarzeichen entfernen:
-- insert into public.cc_global_admins(user_id) values ('DEINE-AUTH-USER-UUID');

-- 6) Nach dem SQL-Setup: im Table Editor prüfen, dass cc_account_profiles,
-- cc_global_admins, cc_calendar_events, cc_subscriptions und cc_presence existieren.
