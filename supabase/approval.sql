-- ============================================================================
-- Aprovação de novas agências + visão geral para o dono da plataforma
-- Só o dono (platform_admins) cria agências ou aprova pedidos. Tudo o resto pede.
-- ============================================================================

-- Donos da plataforma: só se escreve pelo SQL Editor / Supabase (ninguém pela app).
create table if not exists public.platform_admins (
  user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.platform_admins enable row level security;
revoke all on public.platform_admins from anon, authenticated;

create or replace function public.is_platform_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and exists(select 1 from public.platform_admins where user_id = auth.uid())
$$;

-- Pedidos de agência
create table if not exists public.agency_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  email text not null,
  name text not null check (length(trim(name)) between 1 and 80),
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  agency_id uuid references public.agencies(id) on delete set null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decided_by uuid
);
create unique index if not exists agency_requests_one_pending on public.agency_requests(user_id) where status = 'pending';
alter table public.agency_requests enable row level security;
revoke all on public.agency_requests from anon, authenticated;
grant select on public.agency_requests to authenticated;
drop policy if exists areq_own on public.agency_requests;
create policy areq_own on public.agency_requests for select to authenticated using (user_id = auth.uid());

-- Criar agência diretamente: só o dono da plataforma.
create or replace function public.can_create_agency() returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_platform_admin()
$$;

create or replace function public.create_agency(p_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare nid uuid;
begin
  if auth.uid() is null then raise exception 'Sem sessão'; end if;
  if not public.is_platform_admin() then
    raise exception 'A criação de agências precisa de aprovação' using errcode = '42501';
  end if;
  if length(trim(coalesce(p_name,''))) = 0 then raise exception 'Falta o nome'; end if;
  insert into public.agencies(name, created_by) values (trim(p_name), auth.uid()) returning id into nid;
  return nid;
end $$;

-- Pedir uma agência (conta com email confirmado; um pedido pendente de cada vez)
create or replace function public.request_agency(p_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare em text; nid uuid;
begin
  if auth.uid() is null then raise exception 'Sem sessão'; end if;
  select lower(email) into em from auth.users where id = auth.uid() and email_confirmed_at is not null;
  if em is null then raise exception 'Confirma primeiro o email' using errcode = '42501'; end if;
  if length(trim(coalesce(p_name,''))) = 0 or length(trim(p_name)) > 80 then raise exception 'Nome inválido'; end if;
  if exists(select 1 from public.agency_requests where user_id = auth.uid() and status = 'pending') then
    raise exception 'Já tens um pedido pendente' using errcode = '23505';
  end if;
  if (select count(*) from public.agency_requests where user_id = auth.uid()) >= 5 then
    raise exception 'Demasiados pedidos. Contacta a Roadcase.' using errcode = '42501';
  end if;
  insert into public.agency_requests(user_id, email, name) values (auth.uid(), em, trim(p_name)) returning id into nid;
  return nid;
end $$;

-- Aprovar ou recusar (só dono). Aprovar cria a agência e torna quem pediu admin dela.
create or replace function public.decide_agency_request(p_id uuid, p_approve boolean) returns uuid
language plpgsql security definer set search_path = public as $$
declare r public.agency_requests; nid uuid;
begin
  if not public.is_platform_admin() then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select * into r from public.agency_requests where id = p_id for update;
  if not found then raise exception 'Pedido não encontrado'; end if;
  if r.status <> 'pending' then raise exception 'Este pedido já foi decidido' using errcode = '23505'; end if;
  if p_approve then
    insert into public.agencies(name, created_by) values (r.name, r.user_id) returning id into nid;
    update public.agency_requests set status='approved', agency_id=nid, decided_at=now(), decided_by=auth.uid() where id = p_id;
  else
    update public.agency_requests set status='rejected', decided_at=now(), decided_by=auth.uid() where id = p_id;
  end if;
  return nid;
end $$;

-- Quem tem acesso à app (só dono): pedidos, agências com a sua equipa, contas sem agência
create or replace function public.platform_overview() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare out jsonb;
begin
  if not public.is_platform_admin() then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select jsonb_build_object(
    'requests', coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'name',r.name,'email',r.email,'created_at',r.created_at) order by r.created_at)
                from public.agency_requests r where r.status='pending'),'[]'::jsonb),
    'agencies', coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'name',a.name,'created_at',a.created_at,
                  'members', coalesce((select jsonb_agg(jsonb_build_object('email',m.email,'name',m.name,'role',m.role) order by m.role, m.email)
                              from public.members m where m.agency_id=a.id),'[]'::jsonb)) order by a.created_at) from public.agencies a),'[]'::jsonb),
    'loose', coalesce((select jsonb_agg(jsonb_build_object('email',u.email,'created_at',u.created_at,'confirmed',u.email_confirmed_at is not null) order by u.created_at)
                from auth.users u
                where not exists(select 1 from public.members m where m.user_id=u.id)
                  and not exists(select 1 from public.agency_requests r where r.user_id=u.id and r.status='pending')),'[]'::jsonb)
  ) into out;
  return out;
end $$;

revoke all on function public.is_platform_admin(), public.request_agency(text), public.decide_agency_request(uuid,boolean),
  public.platform_overview(), public.can_create_agency(), public.create_agency(text) from public, anon;
grant execute on function public.is_platform_admin(), public.request_agency(text), public.decide_agency_request(uuid,boolean),
  public.platform_overview(), public.can_create_agency(), public.create_agency(text) to authenticated;

-- Visão geral com ids (para retirar acesso) e convites pendentes de cada agência
create or replace function public.platform_overview() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare out jsonb;
begin
  if not public.is_platform_admin() then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select jsonb_build_object(
    'requests', coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'name',r.name,'email',r.email,'created_at',r.created_at) order by r.created_at)
                from public.agency_requests r where r.status='pending'),'[]'::jsonb),
    'agencies', coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'name',a.name,'created_at',a.created_at,
                  'members', coalesce((select jsonb_agg(jsonb_build_object('user_id',m.user_id,'email',m.email,'name',m.name,'role',m.role) order by m.role, m.email)
                              from public.members m where m.agency_id=a.id),'[]'::jsonb),
                  'invites', coalesce((select jsonb_agg(jsonb_build_object('id',i.id,'email',i.email,'role',i.role) order by i.email)
                              from public.invites i where i.agency_id=a.id),'[]'::jsonb)) order by a.created_at) from public.agencies a),'[]'::jsonb),
    'loose', coalesce((select jsonb_agg(jsonb_build_object('email',u.email,'created_at',u.created_at,'confirmed',u.email_confirmed_at is not null) order by u.created_at)
                from auth.users u
                where not exists(select 1 from public.members m where m.user_id=u.id)
                  and not exists(select 1 from public.agency_requests r where r.user_id=u.id and r.status='pending')),'[]'::jsonb)
  ) into out;
  return out;
end $$;

-- Retirar o acesso de uma pessoa a uma agência (só dono). Não apaga a conta nem a agência.
create or replace function public.platform_remove_member(p_agency uuid, p_user uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_platform_admin() then raise exception 'Sem permissão' using errcode = '42501'; end if;
  delete from public.members where agency_id = p_agency and user_id = p_user;
  if not found then raise exception 'Essa pessoa já não tem acesso'; end if;
end $$;

-- Cancelar um convite pendente (só dono)
create or replace function public.platform_remove_invite(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_platform_admin() then raise exception 'Sem permissão' using errcode = '42501'; end if;
  delete from public.invites where id = p_id;
end $$;

revoke all on function public.platform_remove_member(uuid,uuid), public.platform_remove_invite(uuid) from public, anon;
grant execute on function public.platform_remove_member(uuid,uuid), public.platform_remove_invite(uuid) to authenticated;
