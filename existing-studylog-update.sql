-- Chris Class: Datumsgenaue Lernzeit-Synchronisierung
-- Einmalig ausführen, wenn das bisherige Freunde-SQL bereits eingerichtet wurde.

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

grant execute on function public.cc_sync_study(integer,date) to authenticated;
