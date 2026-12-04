-- ============================================================================
-- Contas de teste: 5 dias, dados limpos a cada 24 h, limites, email bloqueado depois
-- ============================================================================
alter table public.agencies add column if not exists is_test boolean not null default false;

create table if not exists public.test_accounts (
  email text primary key,                 -- em minúsculas; fica para sempre (bloqueia novo teste)
  user_id uuid,                           -- sem FK de propósito: o bloqueio sobrevive se a conta for apagada
  agency_id uuid references public.agencies(id) on delete set null,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  last_reset_at timestamptz not null default now(),
  status text not null default 'active' check (status in ('active','expired'))
);
create unique index if not exists test_accounts_user on public.test_accounts(user_id) where user_id is not null;
alter table public.test_accounts enable row level security;
revoke all on public.test_accounts from anon, authenticated;
grant select on public.test_accounts to authenticated;
drop policy if exists tacc_own on public.test_accounts;
create policy tacc_own on public.test_accounts for select to authenticated using (user_id = auth.uid());

-- Criar a conta de teste (email confirmado, sem agência, uma vez por email)
create or replace function public.start_test_account() returns uuid
language plpgsql security definer set search_path = public as $$
declare em text; nid uuid;
begin
  if auth.uid() is null then raise exception 'Sem sessão'; end if;
  select lower(email) into em from auth.users where id = auth.uid() and email_confirmed_at is not null;
  if em is null then raise exception 'Confirma primeiro o email' using errcode = '42501'; end if;
  if public.is_platform_admin() then raise exception 'A conta dona não precisa de teste' using errcode = '42501'; end if;
  if exists(select 1 from public.members where user_id = auth.uid()) then
    raise exception 'Esta conta já tem uma agência' using errcode = '42501'; end if;
  if exists(select 1 from public.test_accounts where email = em or user_id = auth.uid()) then
    raise exception 'Este email já usou a conta de teste' using errcode = '23505'; end if;
  if (select count(*) from public.test_accounts where status = 'active') >= 100 then
    raise exception 'Limite de contas de teste atingido. Tenta mais tarde.' using errcode = '42501'; end if;
  insert into public.agencies(name, created_by, is_test) values (left('Teste · ' || split_part(em,'@',1), 60), auth.uid(), true) returning id into nid;
  insert into public.test_accounts(email, user_id, agency_id, expires_at) values (em, auth.uid(), nid, now() + interval '5 days');
  return nid;
end $$;

-- Limites das agências de teste
create or replace function public._test_limit() returns trigger
language plpgsql security definer set search_path = public as $$
declare n int; mx int := tg_argv[0]::int;
begin
  if exists(select 1 from public.agencies where id = new.agency_id and is_test) then
    execute format('select count(*) from public.%I where agency_id = $1', tg_table_name) into n using new.agency_id;
    if n >= mx then raise exception 'Limite da conta de teste: máximo de % %', mx, tg_argv[1] using errcode = '54000'; end if;
  end if;
  return new;
end $$;
drop trigger if exists zz_test_limit on public.bands;
create trigger zz_test_limit before insert on public.bands for each row execute function public._test_limit(3, 'artistas');
drop trigger if exists zz_test_limit on public.tours;
create trigger zz_test_limit before insert on public.tours for each row execute function public._test_limit(5, 'tours');
drop trigger if exists zz_test_limit on public.shows;
create trigger zz_test_limit before insert on public.shows for each row execute function public._test_limit(30, 'datas');
drop trigger if exists zz_test_limit on public.people;
create trigger zz_test_limit before insert on public.people for each row execute function public._test_limit(30, 'pessoas');

-- Contas de teste não convidam equipa (convites ignorados) nem acrescentam membros
create or replace function public._test_no_invites() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists(select 1 from public.agencies where id = new.agency_id and is_test) then return null; end if;
  return new;
end $$;
drop trigger if exists zz_test_no_invites on public.invites;
create trigger zz_test_no_invites before insert on public.invites for each row execute function public._test_no_invites();

create or replace function public._test_no_members() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists(select 1 from public.agencies a where a.id = new.agency_id and a.is_test and a.created_by is distinct from new.user_id) then
    raise exception 'Contas de teste não têm equipa' using errcode = '54000';
  end if;
  return new;
end $$;
drop trigger if exists zz_test_no_members on public.members;
create trigger zz_test_no_members before insert on public.members for each row execute function public._test_no_members();

-- Sem ficheiros nas agências de teste
create or replace function public.can_write_file(p text) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare x record;
begin
  select * into x from public._file_parts(p);
  if x.a is null then return false; end if;
  if exists(select 1 from public.agencies where id = x.a and is_test) then return false; end if;
  return public.can_edit(x.a) and exists(select 1 from public.bands where id = x.b and agency_id = x.a);
end $$;

-- Limpar os dados de uma agência de teste (mantém a agência e quem a criou)
create or replace function public._wipe_agency_data(a uuid) returns void
language plpgsql security definer set search_path = public as $$
declare t text;
begin
  delete from public.bands where agency_id = a;
  for t in select c.table_name from information_schema.columns c join information_schema.tables tb
             on tb.table_schema = c.table_schema and tb.table_name = c.table_name and tb.table_type = 'BASE TABLE'
           where c.table_schema = 'public' and c.column_name = 'agency_id'
             and c.table_name not in ('agencies','members','test_accounts','agency_requests') loop
    execute format('delete from public.%I where agency_id = $1', t) using a;
  end loop;
end $$;

-- Manutenção (corre de hora a hora): acaba contas com mais de 5 dias e limpa as de mais de 24 h
create or replace function public.maintain_test_accounts() returns void
language plpgsql security definer set search_path = public as $$
declare r public.test_accounts;
begin
  for r in select * from public.test_accounts where status = 'active' and expires_at <= now() loop
    if r.agency_id is not null then delete from public.agencies where id = r.agency_id and is_test; end if;
    update public.test_accounts set status = 'expired', agency_id = null where email = r.email;
  end loop;
  for r in select * from public.test_accounts where status = 'active' and agency_id is not null
           and last_reset_at <= now() - interval '24 hours' loop
    perform public._wipe_agency_data(r.agency_id);
    update public.test_accounts set last_reset_at = now() where email = r.email;
  end loop;
end $$;

-- Dono: terminar já uma conta de teste (o email fica bloqueado para novos testes)
create or replace function public.platform_end_test(p_email text) returns void
language plpgsql security definer set search_path = public as $$
declare r public.test_accounts;
begin
  if not public.is_platform_admin() then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select * into r from public.test_accounts where email = lower(trim(p_email)) and status = 'active' for update;
  if not found then raise exception 'Conta de teste não encontrada'; end if;
  if r.agency_id is not null then delete from public.agencies where id = r.agency_id and is_test; end if;
  update public.test_accounts set status = 'expired', agency_id = null where email = r.email;
end $$;

-- Visão geral do dono: sem agências de teste na lista normal; contas de teste à parte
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
                              from public.invites i where i.agency_id=a.id),'[]'::jsonb)) order by a.created_at)
                from public.agencies a where not a.is_test),'[]'::jsonb),
    'tests', coalesce((select jsonb_agg(jsonb_build_object('email',t.email,'status',t.status,'created_at',t.created_at,'expires_at',t.expires_at,'last_reset_at',t.last_reset_at) order by t.status, t.created_at desc)
                from public.test_accounts t),'[]'::jsonb),
    'loose', coalesce((select jsonb_agg(jsonb_build_object('email',u.email,'created_at',u.created_at,'confirmed',u.email_confirmed_at is not null) order by u.created_at)
                from auth.users u
                where not exists(select 1 from public.members m where m.user_id=u.id)
                  and not exists(select 1 from public.agency_requests r where r.user_id=u.id and r.status='pending')),'[]'::jsonb)
  ) into out;
  return out;
end $$;

revoke all on function public._test_limit(), public._test_no_invites(), public._test_no_members(), public._wipe_agency_data(uuid),
  public.maintain_test_accounts() from public, anon, authenticated;
revoke all on function public.start_test_account(), public.platform_end_test(text) from public, anon;
grant execute on function public.start_test_account(), public.platform_end_test(text) to authenticated;

-- Agendar a manutenção de hora a hora (só onde o pg_cron existe)
do $$ begin
  if exists(select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'roadcase-test-accounts';
    perform cron.schedule('roadcase-test-accounts', '5 * * * *', 'select public.maintain_test_accounts()');
  end if;
end $$;
