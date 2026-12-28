-- Run in a fresh disposable PostgreSQL database, never Production.
\set ON_ERROR_STOP on
do $$ begin
  if not exists(select 1 from pg_roles where rolname='anon') then create role anon; end if;
  if not exists(select 1 from pg_roles where rolname='authenticated') then create role authenticated; end if;
  if not exists(select 1 from pg_roles where rolname='service_role') then create role service_role; end if;
end $$;
create schema private;
create table public.couple_spaces(id uuid primary key, slug text not null, archived_at timestamptz);
create table public.app_configs(couple_space_id uuid primary key, anniversary_date date);
create table public.life_notification_preferences(couple_space_id uuid, actor text, enabled boolean, anniversary_reminder_enabled boolean, timezone text, anniversary_offsets int[], anniversary_reminder_time time, updated_at timestamptz default now());
create table public.life_reminder_instances(id uuid default gen_random_uuid(), couple_space_id uuid, recipient text, source_kind text, source_ref text, title text, content text, due_at timestamptz, dedupe_key text, metadata jsonb, status text default 'pending', unique(couple_space_id,recipient,dedupe_key));
create function private.life_cute_partner_term(text) returns text language sql immutable as $$ select '主人的老婆'::text $$;
CREATE OR REPLACE FUNCTION private.life_anniversary_for_year(p_anniversary date, p_year integer)
 RETURNS date
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'pg_catalog'
AS $function$
begin
  begin
    return make_date(
      p_year,
      extract(month from p_anniversary)::integer,
      extract(day from p_anniversary)::integer
    );
  exception when datetime_field_overflow then
    return make_date(p_year, 2, 28);
  end;
end;
$function$
;
insert into public.couple_spaces values ('00000000-0000-4000-8000-000000000001','test',null);
insert into public.app_configs values ('00000000-0000-4000-8000-000000000001','2025-01-01');
insert into public.life_notification_preferences(couple_space_id,actor,enabled,anniversary_reminder_enabled,timezone,anniversary_offsets,anniversary_reminder_time) values
('00000000-0000-4000-8000-000000000001','cat',true,true,'Asia/Shanghai',array[7,3,0],'09:15'),
('00000000-0000-4000-8000-000000000001','fish',true,true,'Asia/Shanghai',array[7,3,0],'09:15');
\ir ../../supabase/migrations/20260908003408_expand_anniversary_reminders.sql

select private.materialize_anniversary_reminders('test','2025-12-28 01:00+00');
create table original_instances as select recipient,dedupe_key,due_at,title,content,metadata from public.life_reminder_instances;

\ir ../../supabase/migrations/20261228124611_special_anniversary_and_partner_birthday_reminders.sql
insert into private.life_birthday_settings values
('00000000-0000-4000-8000-000000000001','cat','2000-01-02'),
('00000000-0000-4000-8000-000000000001','fish','2000-02-29');
select private.materialize_anniversary_reminders('test','2025-12-28 01:00+00');
do $$
begin
  if exists(select * from original_instances except select recipient,dedupe_key,due_at,title,content,metadata from public.life_reminder_instances) then raise exception 'legacy reminders changed'; end if;
  if (select count(*) from public.life_reminder_instances where metadata->>'kind'='special_day') <> 12 then raise exception 'expected 12 special milestone instances'; end if;
  if exists(select 1 from public.life_reminder_instances where metadata->>'kind'='special_day' and (due_at at time zone 'Asia/Shanghai')::date <> date '2025-01-01' + (metadata->>'dayNumber')::int - 1 - (metadata->>'daysUntil')::int) then raise exception 'off-by-one'; end if;
  if exists(select 1 from public.life_reminder_instances where metadata->>'kind' in ('special_day','partner_birthday') and (due_at at time zone 'Asia/Shanghai')::time <> time '09:15') then raise exception 'wrong local time'; end if;
  if (select count(*) from public.life_reminder_instances where metadata->>'kind'='partner_birthday' and recipient='cat' and source_ref='birthday:fish' and metadata->>'targetDate'='2026-02-28')<>3 then raise exception 'leap birthday not generated'; end if;
  if (select count(*) from public.life_reminder_instances where metadata->>'kind'='partner_birthday' and recipient='fish' and source_ref='birthday:cat' and metadata->>'targetDate'='2026-01-02')<>2 then raise exception 'cross-year due date or historical filtering wrong'; end if;
  if exists(select 1 from public.life_reminder_instances where metadata->>'kind'='partner_birthday' and source_ref='birthday:' || recipient) then raise exception 'self birthday notified'; end if;
  if private.materialize_anniversary_reminders('test','2025-12-28 01:00+00') <> 0 then raise exception 'non-idempotent materialization'; end if;
  if exists(select 1 from public.life_reminder_instances i where metadata->>'kind'='special_day' and private.life_pushplus_center_message(recipient,to_jsonb(i))->>'content' not like '%' || (metadata->>'dayNumber') || '%') then raise exception 'milestone not in message'; end if;
  if exists(select 1 from public.life_reminder_instances i where metadata->>'kind'='partner_birthday' and private.life_pushplus_center_message(recipient,to_jsonb(i))->>'content' not like '%生日%') then raise exception 'birthday not in message'; end if;
  if has_table_privilege('anon','private.life_birthday_settings','SELECT') or has_table_privilege('authenticated','private.life_birthday_settings','SELECT') then raise exception 'birthday visible to browser roles'; end if;
  if has_function_privilege('anon','private.materialize_anniversary_reminders(text,timestamptz)','execute') or has_function_privilege('authenticated','private.materialize_anniversary_reminders(text,timestamptz)','execute') then raise exception 'materializer public'; end if;
end $$;
-- Verify birthday generated for enabled recipient even when shared anniversary is unset.
update public.app_configs set anniversary_date=null;
update public.life_notification_preferences set enabled=false where actor='cat';
truncate public.life_reminder_instances;
select private.materialize_anniversary_reminders('test','2026-12-20 01:00+00');
do $$ begin
  if (select count(*) from public.life_reminder_instances where recipient='fish' and metadata->>'kind'='partner_birthday' and metadata->>'targetDate'='2027-01-02') <> 3 then raise exception 'birthday recurrence or cross-year offset'; end if;
  if exists(select 1 from public.life_reminder_instances where recipient='cat') then raise exception 'ignored notification preferences'; end if;
end $$;
