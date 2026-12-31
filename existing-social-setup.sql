-- Chris Class: Freunde, Freundschaftsanfragen und Wochen-Lernrangliste
-- In Supabase -> SQL Editor ausführen. Kein Service-Role-Key im Browser nötig.

create extension if not exists pgcrypto;

create table if not exists public.cc_profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default 'Lernender' check (char_length(display_name) between 2 and 24),
  friend_code text not null unique,
  created_at timestamptz not null default now()
);

create table if not exists public.cc_friendships (
  id uuid primary key default gen_random_uuid(),
  requester_id uuid not null references auth.users(id) on delete cascade,
  addressee_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending','accepted','declined')),
  created_at timestamptz not null default now(),
  unique(requester_id, addressee_id),
  check (requester_id <> addressee_id)
);

create table if not exists public.cc_study_daily (
  user_id uuid not null references auth.users(id) on delete cascade,
  study_date date not null,
  minutes integer not null default 0 check (minutes between 0 and 1440),
  updated_at timestamptz not null default now(),
  primary key(user_id, study_date)
);

alter table public.cc_profiles enable row level security;
alter table public.cc_friendships enable row level security;
alter table public.cc_study_daily enable row level security;

-- Tables are accessed only through the functions below.
revoke all on public.cc_profiles from anon, authenticated;
revoke all on public.cc_friendships from anon, authenticated;
revoke all on public.cc_study_daily from anon, authenticated;
grant usage on schema public to authenticated;

create or replace function public.cc_ensure_profile()
returns jsonb language plpgsql security definer set search_path=public as $$
declare p cc_profiles;
begin
 if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
 insert into cc_profiles(user_id, display_name, friend_code)
 values(auth.uid(),'Lernender-'||upper(substr(replace(gen_random_uuid()::text, '-', ''),1,4)),upper(substr(replace(gen_random_uuid()::text, '-', ''),1,8)))
 on conflict(user_id) do nothing;
 select * into p from cc_profiles where user_id=auth.uid();
 return jsonb_build_object('user_id',p.user_id,'display_name',p.display_name,'friend_code',p.friend_code);
end $$;

create or replace function public.cc_update_profile(p_display_name text)
returns boolean language plpgsql security definer set search_path=public as $$
begin
 if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
 if length(trim(p_display_name)) < 2 or length(trim(p_display_name)) > 24 then raise exception 'Anzeigename muss 2 bis 24 Zeichen lang sein'; end if;
 perform cc_ensure_profile();
 update cc_profiles set display_name=trim(p_display_name) where user_id=auth.uid();
 return true;
end $$;

create or replace function public.cc_send_friend_request(p_code text)
returns boolean language plpgsql security definer set search_path=public as $$
declare target uuid; existing cc_friendships;
begin
 if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
 perform cc_ensure_profile();
 select user_id into target from cc_profiles where friend_code=upper(trim(p_code));
 if target is null then raise exception 'Dieser Freunde-Code wurde nicht gefunden'; end if;
 if target=auth.uid() then raise exception 'Du kannst dich nicht selbst hinzufügen'; end if;
 select * into existing from cc_friendships
 where (requester_id=auth.uid() and addressee_id=target) or (requester_id=target and addressee_id=auth.uid())
 limit 1;
 if found then
   if existing.status='accepted' then raise exception 'Ihr seid bereits verbunden'; end if;
   if existing.status='pending' then raise exception 'Eine Anfrage besteht bereits'; end if;
   delete from cc_friendships where id=existing.id;
 end if;
 insert into cc_friendships(requester_id,addressee_id,status) values(auth.uid(),target,'pending');
 return true;
end $$;

create or replace function public.cc_respond_friend(p_request_id uuid,p_accept boolean)
returns boolean language plpgsql security definer set search_path=public as $$
begin
 if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
 if p_accept then
   update cc_friendships set status='accepted' where id=p_request_id and addressee_id=auth.uid() and status='pending';
 else
   delete from cc_friendships where id=p_request_id and
     ((addressee_id=auth.uid() and status='pending') or (requester_id=auth.uid() and status='accepted'));
 end if;
 return true;
end $$;

create or replace function public.cc_social_data()
returns jsonb language plpgsql security definer set search_path=public as $$
declare me jsonb; fs jsonb; ins jsonb; outs jsonb;
begin
 if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
 perform cc_ensure_profile();
 select jsonb_build_object('display_name',display_name,'friend_code',friend_code) into me from cc_profiles where user_id=auth.uid();
 select coalesce(jsonb_agg(jsonb_build_object('friendship_id',f.id,'display_name',p.display_name)), '[]'::jsonb) into fs
 from cc_friendships f join cc_profiles p on p.user_id=case when f.requester_id=auth.uid() then f.addressee_id else f.requester_id end
 where f.status='accepted' and (f.requester_id=auth.uid() or f.addressee_id=auth.uid());
 select coalesce(jsonb_agg(jsonb_build_object('friendship_id',f.id,'display_name',p.display_name)), '[]'::jsonb) into ins
 from cc_friendships f join cc_profiles p on p.user_id=f.requester_id
 where f.addressee_id=auth.uid() and f.status='pending';
 select coalesce(jsonb_agg(jsonb_build_object('display_name',p.display_name)), '[]'::jsonb) into outs
 from cc_friendships f join cc_profiles p on p.user_id=f.addressee_id
 where f.requester_id=auth.uid() and f.status='pending';
 return jsonb_build_object('profile',me,'friends',fs,'incoming',ins,'outgoing',outs);
end $$;

drop function if exists public.cc_sync_study(integer);
create or replace function public.cc_sync_study(p_minutes integer,p_study_date date default current_date)
returns boolean language plpgsql security definer set search_path=public as $$
begin
 if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
 perform cc_ensure_profile();
 insert into cc_study_daily(user_id,study_date,minutes,updated_at)
 values(auth.uid(),coalesce(p_study_date,current_date),greatest(0,least(1440,coalesce(p_minutes,0))),now())
 on conflict(user_id,study_date) do update set minutes=excluded.minutes,updated_at=now();
 return true;
end $$;

create or replace function public.cc_leaderboard(p_week_start date)
returns table(display_name text,minutes integer,is_me boolean)
language plpgsql security definer set search_path=public as $$
begin
 if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
 perform cc_ensure_profile();
 return query
 with friend_ids as (
   select case when f.requester_id=auth.uid() then f.addressee_id else f.requester_id end as uid
   from cc_friendships f where f.status='accepted' and (f.requester_id=auth.uid() or f.addressee_id=auth.uid())
   union select auth.uid()
 )
 select p.display_name,coalesce(sum(s.minutes),0)::integer,(p.user_id=auth.uid())
 from friend_ids fi join cc_profiles p on p.user_id=fi.uid
 left join cc_study_daily s on s.user_id=fi.uid and s.study_date>=p_week_start and s.study_date<p_week_start+7
 group by p.display_name,p.user_id
 order by coalesce(sum(s.minutes),0) desc,p.display_name;
end $$;

revoke all on function public.cc_ensure_profile() from public, anon;
revoke all on function public.cc_update_profile(text) from public, anon;
revoke all on function public.cc_send_friend_request(text) from public, anon;
revoke all on function public.cc_respond_friend(uuid,boolean) from public, anon;
revoke all on function public.cc_social_data() from public, anon;
revoke all on function public.cc_sync_study(integer,date) from public, anon;
revoke all on function public.cc_leaderboard(date) from public, anon;

grant execute on function public.cc_ensure_profile() to authenticated;
grant execute on function public.cc_update_profile(text) to authenticated;
grant execute on function public.cc_send_friend_request(text) to authenticated;
grant execute on function public.cc_respond_friend(uuid,boolean) to authenticated;
grant execute on function public.cc_social_data() to authenticated;
grant execute on function public.cc_sync_study(integer,date) to authenticated;
grant execute on function public.cc_leaderboard(date) to authenticated;
