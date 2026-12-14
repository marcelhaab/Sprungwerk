begin;

create table if not exists public.sprungwerk_live_duels (
  match_id uuid not null,
  winner_id uuid not null references auth.users(id) on delete cascade,
  opponent_id uuid not null references auth.users(id) on delete cascade,
  mode text not null check (mode in ('ranked','quick','private')),
  primary key (match_id, opponent_id)
);
create index if not exists sprungwerk_live_duels_players on public.sprungwerk_live_duels(winner_id, opponent_id);
alter table public.sprungwerk_live_duels enable row level security;
revoke all on public.sprungwerk_live_duels from public, anon, authenticated;
grant select,insert on public.sprungwerk_live_duels to service_role;

create or replace function public.sprungwerk_head_to_head(p_account uuid, p_friend uuid)
returns jsonb language sql stable set search_path = '' as $$
  with correspondence as (
    select * from public.sprungwerk_correspondence
    where (host,guest) in ((p_account,p_friend),(p_friend,p_account))
  ), results as (
    select mode, winner_id = p_account as won
    from public.sprungwerk_live_duels
    where (winner_id,opponent_id) in ((p_account,p_friend),(p_friend,p_account))
    union all
    select 'earlier-rated', m.winner_id = p_account
    from public.sprungwerk_size_matches m
    where (m.winner_id,m.loser_id) in ((p_account,p_friend),(p_friend,p_account))
      and not exists (select 1 from public.sprungwerk_live_duels d where d.match_id = m.match_id)
      and not exists (
        select 1 from correspondence c cross join lateral generate_subscripts(c.host_times,1) i
        where md5('correspondence:' || c.id::text || ':' || i)::uuid = m.match_id
      )
    union all
    select 'correspondence', (c.host_times[i] < c.guest_times[i]) = (c.host = p_account)
    from correspondence c cross join lateral generate_series(1,least(cardinality(c.host_times),cardinality(c.guest_times))) i
    where c.host_times[i] <> c.guest_times[i]
  ), totals as (
    select mode, count(*) filter (where won) as wins, count(*) filter (where not won) as losses
    from results group by mode
  )
  select coalesce(jsonb_object_agg(mode,jsonb_build_array(wins,losses)),'{}'::jsonb) from totals;
$$;
revoke all on function public.sprungwerk_head_to_head(uuid,uuid) from public,anon,authenticated;
grant execute on function public.sprungwerk_head_to_head(uuid,uuid) to service_role;
notify pgrst, 'reload schema';
commit;
