-- ===== Roadcase · Notificações push =====
-- Seguro de correr mais do que uma vez.

create table if not exists public.push_subscriptions (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references auth.users(id) on delete cascade,
  endpoint   text not null unique,
  p256dh     text not null,
  auth       text not null,
  ua         text,
  created_at timestamptz not null default now()
);
create index if not exists push_subs_user_idx on public.push_subscriptions(user_id);
alter table public.push_subscriptions enable row level security;
-- ninguém lê nem escreve diretamente; só pelas funções abaixo
revoke all on public.push_subscriptions from anon, authenticated;

-- Guardar / remover a subscrição deste dispositivo (a do utilizador com sessão iniciada)
create or replace function public.save_push_subscription(p_endpoint text, p_p256dh text, p_auth text, p_ua text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Sem sessão' using errcode = '42501'; end if;
  if coalesce(length(p_endpoint),0) < 10 or p_endpoint !~ '^https://' then raise exception 'Endereço inválido' using errcode = '22023'; end if;
  insert into public.push_subscriptions(user_id, endpoint, p256dh, auth, ua)
  values (auth.uid(), p_endpoint, p_p256dh, p_auth, left(p_ua, 200))
  on conflict (endpoint) do update set user_id = auth.uid(), p256dh = excluded.p256dh, auth = excluded.auth, ua = excluded.ua;
end $$;
create or replace function public.remove_push_subscription(p_endpoint text)
returns void language sql security definer set search_path = public as $$
  delete from public.push_subscriptions where endpoint = p_endpoint and user_id = auth.uid()
$$;
revoke all on function public.save_push_subscription(text,text,text,text) from public, anon;
revoke all on function public.remove_push_subscription(text) from public, anon;
grant execute on function public.save_push_subscription(text,text,text,text) to authenticated;
grant execute on function public.remove_push_subscription(text) to authenticated;

-- Destinatários: pessoas da formação, com conta na agência e dispositivo registado (só a função de envio usa isto)
create or replace function public.push_targets(p_formation uuid, p_exclude uuid)
returns table(user_id uuid, endpoint text, p256dh text, auth text)
language sql stable security definer set search_path = public as $$
  select s.user_id, s.endpoint, s.p256dh, s.auth
  from public.push_subscriptions s
  join auth.users u on u.id = s.user_id and u.email_confirmed_at is not null
  join public.formations f on f.id = p_formation
  where s.user_id is distinct from p_exclude
    and exists (select 1 from public.members m
                where m.agency_id = f.agency_id and m.user_id = s.user_id
                  and (m.band_ids is null or f.band_id = any(m.band_ids)))
    and exists (select 1 from public.formation_members fm join public.people p on p.id = fm.person_id
                where fm.formation_id = f.id and lower(trim(p.email)) = lower(u.email))
$$;
revoke all on function public.push_targets(uuid, uuid) from public, anon, authenticated;
grant execute on function public.push_targets(uuid, uuid) to service_role;
