-- Add fixed relationship milestones and partner-only annual birthday reminders.
-- Real birthdays are configured separately in Production; no personal dates in Git.
create table if not exists private.life_birthday_settings (
  couple_space_id uuid not null references public.couple_spaces(id) on delete cascade,
  actor text not null check (actor in ('cat','fish')),
  birthday_mmdd date not null check (extract(year from birthday_mmdd) = 2000),
  primary key (couple_space_id, actor)
);
alter table private.life_birthday_settings enable row level security;
revoke all on private.life_birthday_settings from public, anon, authenticated;
grant select, insert, update, delete on private.life_birthday_settings to service_role;

create or replace function private.materialize_anniversary_reminders(
  p_space_slug text default 'couple-better-game',
  p_now timestamptz default now()
) returns integer
language plpgsql
security definer
set search_path = public, private
as $$
declare
  v_space_id uuid;
  v_anniversary date;
  v_pref public.life_notification_preferences%rowtype;
  v_today date;
  v_horizon date;
  v_target_date date;
  v_due_date date;
  v_offset integer;
  v_count integer := 0;
  v_key text;
  v_title text;
  v_content text;
  v_current_day integer;
  v_hundred integer;
  v_hundred_date date;
  v_special integer;
  v_birth_mmdd date;
  v_birth_actor text;
  v_year integer;
begin
  select id into v_space_id
  from public.couple_spaces
  where slug = p_space_slug and archived_at is null;
  if v_space_id is null then return 0; end if;

  select anniversary_date into v_anniversary
  from public.app_configs
  where couple_space_id = v_space_id;

  for v_pref in
    select *
    from public.life_notification_preferences
    where couple_space_id = v_space_id
      and enabled
      and anniversary_reminder_enabled
  loop
    v_today := (p_now at time zone v_pref.timezone)::date;
    v_horizon := v_today + 370;

    if v_anniversary is not null then
    -- Yearly anniversary reminders.
    v_target_date := private.life_anniversary_for_year(
      v_anniversary,
      extract(year from v_today)::integer
    );
    if v_target_date < v_today then
      v_target_date := private.life_anniversary_for_year(
        v_anniversary,
        extract(year from v_today)::integer + 1
      );
    end if;

    foreach v_offset in array v_pref.anniversary_offsets loop
      if v_offset < 0 or v_offset > 365 then continue; end if;
      v_due_date := v_target_date - v_offset;
      if v_due_date < v_today or v_due_date > v_horizon then continue; end if;

      if v_offset = 0 then
        v_title := '💛 今天是你们的纪念日啦！';
        v_content := '今天是你们的纪念日 💛 给彼此留一点开心的时间吧。';
      elsif v_offset = 3 then
        v_title := '💛 纪念日还有 3 天';
        v_content := '再过 3 天就是你们的纪念日啦 💛';
      elsif v_offset = 7 then
        v_title := '💛 纪念日还有 1 周';
        v_content := '再过一周就是你们的纪念日啦 💛';
      else
        v_title := '💛 纪念日还有 ' || v_offset || ' 天';
        v_content := '还有 ' || v_offset || ' 天就是你们的纪念日啦 💛';
      end if;

      v_key := 'anniversary:' || v_pref.actor || ':' || v_target_date::text || ':' || v_offset::text;
      insert into public.life_reminder_instances(
        couple_space_id,
        recipient,
        source_kind,
        source_ref,
        title,
        content,
        due_at,
        dedupe_key,
        metadata
      ) values (
        v_space_id,
        v_pref.actor,
        'anniversary',
        v_target_date::text,
        v_title,
        v_content,
        (v_due_date::timestamp + v_pref.anniversary_reminder_time) at time zone v_pref.timezone,
        v_key,
        jsonb_build_object(
          'kind', 'yearly_anniversary',
          'targetDate', v_target_date,
          'daysUntil', v_offset
        )
      )
      on conflict (couple_space_id, recipient, dedupe_key) do nothing;
      if found then v_count := v_count + 1; end if;
    end loop;

    -- Every 100th day together. The anniversary date is day 1,
    -- matching the app's daysTogether() calculation.
    if v_today >= v_anniversary then
      v_current_day := (v_today - v_anniversary) + 1;
      v_hundred := greatest(100, ((v_current_day + 99) / 100) * 100);

      loop
        v_hundred_date := v_anniversary + (v_hundred - 1);
        exit when v_hundred_date > v_horizon;

        if v_hundred_date >= v_today then
          v_title := '💛 在一起第 ' || v_hundred || ' 天啦！';
          v_content := '今天是你们在一起的第 ' || v_hundred || ' 天 💛 又攒下了一个整百日的小里程碑。';
          v_key := 'anniversary-hundred:' || v_pref.actor || ':' || v_hundred::text;

          insert into public.life_reminder_instances(
            couple_space_id,
            recipient,
            source_kind,
            source_ref,
            title,
            content,
            due_at,
            dedupe_key,
            metadata
          ) values (
            v_space_id,
            v_pref.actor,
            'anniversary',
            v_hundred::text,
            v_title,
            v_content,
            (v_hundred_date::timestamp + v_pref.anniversary_reminder_time) at time zone v_pref.timezone,
            v_key,
            jsonb_build_object(
              'kind', 'hundred_day',
              'dayNumber', v_hundred,
              'targetDate', v_hundred_date
            )
          )
          on conflict (couple_space_id, recipient, dedupe_key) do nothing;
          if found then v_count := v_count + 1; end if;
        end if;

        v_hundred := v_hundred + 100;
      end loop;
    end if;

    -- Fixed day-number milestones, including dates beyond the usual yearly horizon.
    foreach v_special in array array[520,999,1314] loop
      v_target_date := v_anniversary + (v_special - 1);
      foreach v_offset in array array[3,0] loop
        v_due_date := v_target_date - v_offset;
        if v_due_date < v_today then continue; end if;
        v_title := case when v_offset = 0
          then '💛 在一起第 ' || v_special || ' 天啦！'
          else '💛 距离在一起 ' || v_special || ' 天还有 3 天' end;
        v_content := case when v_offset = 0
          then '今天是你们在一起的第 ' || v_special || ' 天！好好庆祝这个特别的日子吧～'
          else '再过 3 天就是你们在一起的第 ' || v_special || ' 天啦，可以提前准备一点惊喜呀～' end;
        v_key := 'anniversary-special:' || v_pref.actor || ':' || v_special::text || ':' || v_target_date::text || ':' || v_offset::text;
        insert into public.life_reminder_instances(couple_space_id,recipient,source_kind,source_ref,title,content,due_at,dedupe_key,metadata)
        values (v_space_id,v_pref.actor,'anniversary',v_special::text,v_title,v_content,
           (v_due_date::timestamp + v_pref.anniversary_reminder_time) at time zone v_pref.timezone,
           v_key,jsonb_build_object('kind','special_day','dayNumber',v_special,'targetDate',v_target_date,'daysUntil',v_offset))
        on conflict (couple_space_id,recipient,dedupe_key) do nothing;
        if found then v_count := v_count + 1; end if;
      end loop;
    end loop;

    end if;

    -- Birthday dates are private deployment data; only the *other* actor is notified.
    v_birth_actor := case v_pref.actor when 'cat' then 'fish' when 'fish' then 'cat' end;
    select birthday_mmdd into v_birth_mmdd
      from private.life_birthday_settings
      where couple_space_id = v_space_id and actor = v_birth_actor;
    if v_birth_mmdd is not null then
      for v_year in extract(year from v_today)::integer .. extract(year from v_horizon)::integer + 1 loop
        v_target_date := private.life_anniversary_for_year(v_birth_mmdd,v_year);
        foreach v_offset in array array[7,3,0] loop
          v_due_date := v_target_date - v_offset;
          if v_due_date < v_today or v_due_date > v_horizon then continue; end if;
          v_title := case when v_offset = 0 then '🎂 今天是老婆的生日！'
            else '🎂 老婆生日还有 ' || v_offset || ' 天' end;
          v_content := case when v_offset = 0 then '今天是老婆的生日，团子祝她生日快乐！记得给她一个大大的拥抱呀～'
            else '再过 ' || v_offset || ' 天就是老婆的生日啦，可以偷偷准备礼物和惊喜了～' end;
          v_key := 'anniversary-birthday:' || v_pref.actor || ':' || v_birth_actor || ':' || v_target_date::text || ':' || v_offset::text;
          insert into public.life_reminder_instances(couple_space_id,recipient,source_kind,source_ref,title,content,due_at,dedupe_key,metadata)
          values (v_space_id,v_pref.actor,'anniversary','birthday:' || v_birth_actor,v_title,v_content,
            (v_due_date::timestamp + v_pref.anniversary_reminder_time) at time zone v_pref.timezone,
            v_key,jsonb_build_object('kind','partner_birthday','targetDate',v_target_date,'daysUntil',v_offset))
          on conflict (couple_space_id,recipient,dedupe_key) do nothing;
          if found then v_count := v_count + 1; end if;
        end loop;
      end loop;
    end if;
  end loop;

  return v_count;
end;
$$;

revoke all on function private.materialize_anniversary_reminders(text, timestamptz)
  from public, anon, authenticated;
grant execute on function private.materialize_anniversary_reminders(text, timestamptz)
  to service_role;


CREATE OR REPLACE FUNCTION private.life_pushplus_center_message(p_actor text, p_instance jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'pg_catalog', 'private'
AS $function$
declare
  v_kind text := coalesce(p_instance->>'source_kind', '');
  v_title text := btrim(coalesce(p_instance->>'title', ''));
  v_content text := btrim(coalesce(p_instance->>'content', ''));
  v_seed text := coalesce(nullif(p_instance->>'source_ref',''), nullif(p_instance->>'id',''), '团子');
  v_partner text := private.life_cute_partner_term(v_seed);
  v_format text := coalesce(p_instance->'metadata'->>'format', '');
  v_days integer := nullif(p_instance->'metadata'->>'daysUntil','')::integer;
begin
  if p_actor not in ('cat','fish') then
    raise exception 'Invalid reminder actor';
  end if;

  if v_kind = 'mailbox' then
    if v_format = 'postcard' then
      return jsonb_build_object(
        'title', '💌 主人～收到明信片啦！',
        'content', '主人～' || v_partner || '给主人寄来了一张明信片啦！团子已经帮主人放进小信箱，快去看看呀～ 💗 ——团子'
      );
    end if;
    return jsonb_build_object(
      'title', '💌 主人～有一封手札来啦！',
      'content', '主人～' || v_partner || '给主人写了一封手札！团子已经悄悄放进小信箱啦，快去拆开看看吧～ 💕 ——团子'
    );
  end if;

  if v_kind = 'anniversary' and p_instance->'metadata'->>'kind' in ('special_day','partner_birthday') then
    return jsonb_build_object('title', '主人～' || v_title, 'content', '主人～' || v_content || ' 💗 ——团子');
  end if;

  if v_kind = 'anniversary' then
    if coalesce(v_days, 0) = 0 then
      return jsonb_build_object(
        'title', '💕 主人～今天是特别的日子呀！',
        'content', '主人～今天是主人和' || v_partner || '的纪念日呀！团子祝你们一直黏黏糊糊、开开心心，把今天过成软乎乎的一天～ 💗 ——团子'
      );
    elsif v_days = 1 then
      return jsonb_build_object(
        'title', '💕 主人～明天就是纪念日啦！',
        'content', '主人～明天就是主人和' || v_partner || '的纪念日啦！可以偷偷留一点时间给彼此，团子已经开始替你们期待啦～ ✨ ——团子'
      );
    end if;
    return jsonb_build_object(
      'title', '💕 主人～纪念日还有 ' || v_days || ' 天',
      'content', '主人～再过 ' || v_days || ' 天就是主人和' || v_partner || '的纪念日啦！有想一起做的小事，可以慢慢偷偷准备起来呀～ 💗 ——团子'
    );
  end if;

  if v_kind = 'medicine' then
    return jsonb_build_object(
      'title', '💊 主人～药箱里有个小提醒',
      'content', '主人～团子来轻轻敲一下：' || coalesce(nullif(v_content,''), '药箱里有东西需要主人留意啦') || '。有空记得看看药箱哦，不急不慌～ 💗 ——团子'
    );
  end if;

  return jsonb_build_object(
    'title', case when v_title = '' then '⏰ 主人～团子来提醒你啦' else '⏰ 主人～' || v_title end,
    'content', '主人～团子来提醒你啦：' || coalesce(nullif(v_content,''), nullif(v_title,''), '有一件小事到时间啦') || '。忙完手头这点再去做也可以，团子会乖乖陪着主人～ 💕 ——团子'
  );
end;
$function$;

revoke all on function private.life_pushplus_center_message(text,jsonb) from public, anon, authenticated;
grant execute on function private.life_pushplus_center_message(text,jsonb) to service_role;
