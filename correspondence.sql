begin;

create table if not exists public.sprungwerk_correspondence (
  id uuid primary key default gen_random_uuid(),
  host uuid not null references auth.users(id) on delete cascade,
  guest uuid references auth.users(id) on delete cascade,
  host_name text not null,
  guest_name text,
  accepted boolean not null default false,
  size text not null check (size in ('small','medium','large','extra')),
  seeds bigint[] not null check (cardinality(seeds) between 1 and 50),
  created_at timestamptz not null default now(),
  host_times integer[] not null default '{}',
  guest_times integer[] not null default '{}',
  host_start bigint,
  guest_start bigint,
  check (host is distinct from guest)
);
alter table public.sprungwerk_correspondence
  add column if not exists rated boolean,
  add column if not exists elo_results jsonb,
  add column if not exists completed_at timestamptz,
  add column if not exists completed_by uuid,
  add column if not exists map_sizes text[],
  add column if not exists rematch_of uuid,
  add column if not exists host_replays jsonb not null default '{}',
  add column if not exists guest_replays jsonb not null default '{}';
-- Preserve the unranked status of challenges completed before this migration.
update public.sprungwerk_correspondence
set rated = least(cardinality(host_times), cardinality(guest_times)) < cardinality(seeds)
where rated is null;
alter table public.sprungwerk_correspondence alter column rated set default true;
alter table public.sprungwerk_correspondence alter column rated set not null;

alter table public.sprungwerk_correspondence enable row level security;
revoke all on public.sprungwerk_correspondence from public, anon, authenticated;
grant select, insert, update on public.sprungwerk_correspondence to service_role;
create unique index if not exists correspondence_rematch on public.sprungwerk_correspondence(host, rematch_of);
create index if not exists correspondence_host on public.sprungwerk_correspondence(host, created_at desc);
create index if not exists correspondence_guest on public.sprungwerk_correspondence(guest, created_at desc);

create or replace function public.sprungwerk_rate_correspondence(p_challenge public.sprungwerk_correspondence)
returns jsonb language plpgsql set search_path = '' as $$
declare
  c alias for p_challenge;
  v_index integer;
  v_host_won boolean;
  v_match jsonb;
  v_points integer;
  v_results jsonb := coalesce(c.elo_results, '[]'::jsonb);
begin
  for v_index in (jsonb_array_length(v_results) + 1)..least(cardinality(c.host_times), cardinality(c.guest_times)) loop
    if c.host_times[v_index] = c.guest_times[v_index] then
      v_results := v_results || jsonb_build_array(jsonb_build_object('hostDelta',0,'guestDelta',0));
      continue;
    end if;
    v_host_won := c.host_times[v_index] < c.guest_times[v_index];
    v_match := public.sprungwerk_record_size_match(
      md5('correspondence:' || c.id::text || ':' || v_index)::uuid,
      case when v_host_won then c.host else c.guest end,
      case when v_host_won then c.guest else c.host end,
      case when v_host_won then c.host_name else c.guest_name end,
      case when v_host_won then c.guest_name else c.host_name end,
      coalesce(c.map_sizes[v_index],c.size), null, null
    );
    v_points := (v_match->>'points')::integer * case when v_host_won then 1 else -1 end;
    v_results := v_results || jsonb_build_array(jsonb_build_object(
      'hostDelta',v_points,'guestDelta',-v_points,
      'hostRating',v_match->(case when v_host_won then 'winnerRating' else 'loserRating' end),
      'guestRating',v_match->(case when v_host_won then 'loserRating' else 'winnerRating' end)
    ));
  end loop;
  return v_results;
end;
$$;
revoke all on function public.sprungwerk_rate_correspondence(public.sprungwerk_correspondence) from public, anon, authenticated;
grant execute on function public.sprungwerk_rate_correspondence(public.sprungwerk_correspondence) to service_role;

create or replace function public.sprungwerk_correspondence_action(
  p_account uuid, p_action text, p_data jsonb
) returns jsonb language plpgsql set search_path = '' as $$
declare
  c public.sprungwerk_correspondence;
  v_host boolean;
  v_times integer[];
  v_index integer;
  v_start bigint;
  v_now bigint := floor(extract(epoch from clock_timestamp()) * 1000);
  v_received bigint;
  v_accuracy_id uuid;
  v_id uuid := (p_data->>'id')::uuid;
  v_guest uuid := (p_data->>'guest')::uuid;
begin
  if p_action = 'inbox' then
    return coalesce((select jsonb_agg(item order by at desc) from (
      select created_at as at, jsonb_build_object('id',id,'name',host_name) as item
      from public.sprungwerk_correspondence where guest = p_account and not accepted
      union all
      select finished.completed_at, jsonb_build_object('id',finished.id,'kind','completed',
        'name',case when finished.host = p_account then finished.guest_name else finished.host_name end,
        'host',finished.host = p_account,'size',finished.size,'mapSizes',finished.map_sizes,'elo',finished.elo_results)
      from (
        select * from public.sprungwerk_correspondence
        where p_account in (host,guest) and completed_by <> p_account
        order by completed_at desc limit 30
      ) finished
    ) notices), '[]'::jsonb);
  end if;
  if p_action = 'list' then
    return coalesce((select jsonb_agg(to_jsonb(challenge) order by created_at desc) from (
      select id, case when map_sizes is null then size else 'random' end as size, cardinality(seeds) as count, accepted, host_name, guest_name,
        cardinality(host_times) as host_done, cardinality(guest_times) as guest_done,
        score.host_wins, score.guest_wins, created_at, completed_at,
        case when host = p_account then guest else host end as opponent_id
      from public.sprungwerk_correspondence
      cross join lateral (
        select count(*) filter (where host_times[i] < guest_times[i]) as host_wins,
          count(*) filter (where guest_times[i] < host_times[i]) as guest_wins
        from generate_series(1,least(cardinality(host_times),cardinality(guest_times))) i
      ) score
      where host = p_account or guest = p_account
      order by created_at desc
    ) challenge), '[]'::jsonb);
  end if;
  if p_action = 'rematch' then
    select * into c from public.sprungwerk_correspondence where id = v_id
      and p_account in (host,guest) and accepted
      and least(cardinality(host_times),cardinality(guest_times)) = cardinality(seeds);
    if not found then
      return jsonb_build_object('error','Finish the challenge before starting a rematch.');
    end if;
    perform pg_advisory_xact_lock(hashtextextended(p_account::text, 41));
    select id into v_id from public.sprungwerk_correspondence where host = p_account and rematch_of = c.id;
    if not found then
      if (select count(*) from public.sprungwerk_correspondence where host = p_account and created_at > now() - interval '24 hours') >= 25 then
        return jsonb_build_object('error','Daily challenge creation limit reached.');
      end if;
      insert into public.sprungwerk_correspondence(host,guest,host_name,guest_name,size,seeds,rematch_of,map_sizes)
      values (p_account,case when p_account = c.host then c.guest else c.host end,p_data->>'name',case when p_account = c.host then c.guest_name else c.host_name end,c.size,
        array(select value::bigint from jsonb_array_elements_text(p_data->'seeds') with ordinality as entries(value, position)
          where not value::bigint = any(c.seeds) order by position limit cardinality(c.seeds)),c.id,
        case when c.map_sizes is not null then array(
          select value from jsonb_array_elements_text(p_data->'mapSizes') with ordinality as entries(value, position)
          order by position limit cardinality(c.seeds)) end)
      returning id into v_id;
    end if;
    return public.sprungwerk_correspondence_action(p_account,'view',jsonb_build_object('id',v_id));
  end if;
  if p_action = 'create' then
    perform pg_advisory_xact_lock(hashtextextended(p_account::text, 41));
    if (select count(*) from public.sprungwerk_correspondence where host = p_account and created_at > now() - interval '24 hours') >= 25 then
      return jsonb_build_object('error','Daily challenge creation limit reached.');
    end if;
    insert into public.sprungwerk_correspondence(host, guest, host_name, guest_name, size, seeds, map_sizes)
    values (p_account, v_guest, p_data->>'name', p_data->>'guestName', coalesce(p_data->'mapSizes'->>0,p_data->>'size'),
      array(select value::bigint from jsonb_array_elements_text(p_data->'seeds') with ordinality as entries(value, position) order by position),
      case when p_data ? 'mapSizes' then array(
        select value from jsonb_array_elements_text(p_data->'mapSizes') with ordinality as entries(value, position) order by position) end)
    returning * into c;
  else
    select * into c from public.sprungwerk_correspondence where id = v_id for update;
    if not found or (p_account <> c.host and c.guest is not null and p_account <> c.guest)
      or (p_account <> c.host and not c.accepted and p_action not in ('view','join')) then
      return jsonb_build_object('error','Challenge unavailable.');
    end if;
  end if;
  v_host := c.host = p_account;
  if p_action = 'replay' then
    v_index := (p_data->>'index')::integer;
    if not c.accepted or (not v_host and p_account is distinct from c.guest)
      or v_index < 1 or v_index > least(cardinality(c.host_times), cardinality(c.guest_times))
      or not (c.host_replays ? v_index::text and c.guest_replays ? v_index::text) then
      return jsonb_build_object('error','Replay unavailable.');
    end if;
    return jsonb_build_object('seed',c.seeds[v_index],'size',coalesce(c.map_sizes[v_index],c.size),'players',jsonb_build_array(
      jsonb_build_object('name',c.host_name,'timeMs',c.host_times[v_index],'moves',c.host_replays->(v_index::text)),
      jsonb_build_object('name',c.guest_name,'timeMs',c.guest_times[v_index],'moves',c.guest_replays->(v_index::text))
    ));
  end if;
  if p_action = 'join' and not v_host and not c.accepted then
    update public.sprungwerk_correspondence set guest = p_account, guest_name = p_data->>'name', accepted = true
    where id = c.id returning * into c;
  end if;
  v_times := case when v_host then c.host_times else c.guest_times end;
  v_index := cardinality(v_times) + 1;
  v_start := case when v_host then c.host_start else c.guest_start end;
  if p_action = 'start' and v_index <= cardinality(c.seeds) then
    if v_start is null or v_start < v_now - 1800000 then
      v_start := v_now + 3000;
      update public.sprungwerk_correspondence
      set host_start = case when v_host then v_start else host_start end,
        guest_start = case when v_host then guest_start else v_start end where id = c.id;
    end if;
    if to_regprocedure('public.sprungwerk_accuracy_start(uuid,uuid,text,text,text)') is not null then
      v_accuracy_id := md5('correspondence-accuracy:' || c.id || ':' || p_account || ':' || v_index || ':' || v_start)::uuid;
      perform public.sprungwerk_accuracy_start(
        v_accuracy_id,p_account,'versus',coalesce(c.map_sizes[v_index],c.size),
        'v1-' || coalesce(c.map_sizes[v_index],c.size) || '-' || c.seeds[v_index]
      );
    end if;
    return jsonb_build_object('index',v_index,'seed',c.seeds[v_index],'size',coalesce(c.map_sizes[v_index],c.size),'start',v_start,'now',v_now,'count',cardinality(c.seeds));
  end if;
  if p_action = 'attempt' then
    if (p_data->>'index')::integer < v_index then
      return jsonb_build_object('timeMs',v_times[(p_data->>'index')::integer]);
    end if;
    if v_index <= cardinality(c.seeds) and v_start is not null then
      return jsonb_build_object('index',v_index,'seed',c.seeds[v_index],'size',coalesce(c.map_sizes[v_index],c.size),'start',v_start);
    end if;
  end if;
  if p_action = 'finish' then
    if (p_data->>'index')::integer < v_index then
      return jsonb_build_object('timeMs',v_times[(p_data->>'index')::integer]);
    end if;
    v_received := (p_data->>'received')::bigint;
    if v_index > cardinality(c.seeds) or v_index <> (p_data->>'index')::integer
      or v_start is null or v_start <> (p_data->>'start')::bigint
      or v_received < v_start or v_received > v_start + 1800000 then
      return jsonb_build_object('error','This attempt has expired.');
    end if;
    update public.sprungwerk_correspondence
    set host_times = case when v_host then array_append(host_times,(v_received-v_start)::integer) else host_times end,
      guest_times = case when v_host then guest_times else array_append(guest_times,(v_received-v_start)::integer) end,
      completed_at = case
        when v_index = cardinality(seeds)
          and cardinality(case when v_host then guest_times else host_times end) = cardinality(seeds)
        then to_timestamp(v_received / 1000.0) else completed_at end,
      completed_by = case when v_index = cardinality(seeds)
        and cardinality(case when v_host then guest_times else host_times end) = cardinality(seeds)
        then p_account else completed_by end,
      host_replays = case when v_host and p_data ? 'moves' then host_replays || jsonb_build_object(v_index::text,p_data->'moves') else host_replays end,
      guest_replays = case when not v_host and p_data ? 'moves' then guest_replays || jsonb_build_object(v_index::text,p_data->'moves') else guest_replays end,
      host_start = case when v_host then null else host_start end,
      guest_start = case when v_host then guest_start else null end
    where id = c.id returning * into c;
    if p_data->>'extraJumps' is not null
      and to_regprocedure('public.sprungwerk_accuracy_finish(uuid,integer)') is not null then
      v_accuracy_id := md5('correspondence-accuracy:' || c.id || ':' || p_account || ':' || v_index || ':' || v_start)::uuid;
      perform public.sprungwerk_accuracy_finish(v_accuracy_id,(p_data->>'extraJumps')::integer);
    end if;
  end if;
  if c.rated and p_action in ('finish','view')
    and coalesce(jsonb_array_length(c.elo_results),0) < least(cardinality(c.host_times),cardinality(c.guest_times)) then
    update public.sprungwerk_correspondence set elo_results = public.sprungwerk_rate_correspondence(c)
    where id = c.id returning * into c;
  end if;
  if p_action = 'finish' then
    return jsonb_build_object('timeMs',v_received-v_start);
  end if;
  return jsonb_build_object('id',c.id,'host',v_host,'accepted',c.accepted,
    'hostName',c.host_name,'guestName',c.guest_name,'size',case when c.map_sizes is null then c.size else 'random' end,
    'mapSizes',c.map_sizes[1:least(cardinality(c.host_times),cardinality(c.guest_times))],'count',cardinality(c.seeds),
    'hostDone',cardinality(c.host_times),'guestDone',cardinality(c.guest_times),
    'rated',c.rated,'elo',c.elo_results,
    'replays',coalesce((select jsonb_agg(i order by i)
      from generate_series(1,least(cardinality(c.host_times),cardinality(c.guest_times))) i
      where c.host_replays ? i::text and c.guest_replays ? i::text),'[]'::jsonb),
    'results',coalesce((select jsonb_agg(jsonb_build_array(c.host_times[i],c.guest_times[i]) order by i)
      from generate_series(1,least(cardinality(c.host_times),cardinality(c.guest_times))) i),'[]'::jsonb));
end;
$$;
revoke all on function public.sprungwerk_correspondence_action(uuid,text,jsonb) from public, anon, authenticated;
grant execute on function public.sprungwerk_correspondence_action(uuid,text,jsonb) to service_role;
notify pgrst, 'reload schema';
commit;
