-- Resumo das datas de cada tour de um artista (só as datas que a pessoa pode ver)
create or replace function public.band_tour_summary(p_band uuid)
returns table(tour_id uuid, n int, first_date date, last_date date, next_date date)
language plpgsql stable security definer set search_path = public as $$
declare b public.bands; fids uuid[]; ed boolean;
begin
  select * into b from public.bands where id = p_band;
  if not found or not public.can_see_band(b.agency_id, b.id) then return; end if;
  ed := public.can_edit(b.agency_id);
  fids := public.my_formation_ids(b.id);
  return query
    select s.tour_id, count(*)::int, min(s.date), max(s.date), min(s.date) filter (where s.date >= current_date)
    from public.shows s
    where s.band_id = p_band and (ed or s.formation_id = any(fids))
    group by s.tour_id;
end $$;
revoke all on function public.band_tour_summary(uuid) from public, anon;
grant execute on function public.band_tour_summary(uuid) to authenticated;

-- Datas num intervalo (calendário e exportação), só as que a pessoa pode ver
create or replace function public.shows_between(p_from date, p_to date)
returns table(id uuid, tour_id uuid, band_id uuid, agency_id uuid, date date, data jsonb,
              band_name text, band_color text, tour_name text, agency_name text, band_kind text)
language sql stable security definer set search_path = public as $$
  select s.id, s.tour_id, s.band_id, s.agency_id, s.date,
         public.show_view(s, public.allowed_sections(s.agency_id, s.band_id)),
         b.name, b.color, t.name, a.name, b.kind
  from public.shows s
  join public.bands b on b.id = s.band_id
  join public.tours t on t.id = s.tour_id
  join public.agencies a on a.id = s.agency_id
  where s.date >= p_from and s.date <= least(p_to, p_from + 400) and public.can_see_show_row(s.agency_id, s.band_id, s.formation_id)
  order by s.date, s.data->>'showTime'
  limit 600
$$;
revoke all on function public.shows_between(date,date) from public, anon;
grant execute on function public.shows_between(date,date) to authenticated;
