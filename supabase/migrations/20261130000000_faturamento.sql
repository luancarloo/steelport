-- ════════════════════════════════════════════════════════════════════════════
-- 4Sides Faturamento — tabelas do sistema de faturamento (app.4sides.com.br/faturamento)
--
-- Tabelas próprias, com prefixo fat_. Não mexe em nenhuma tabela do Steel Port.
-- Diferente das tabelas do Steel Port, aqui NADA é liberado para a chave pública
-- (anon): só usuários logados pelo Supabase Auth e cadastrados em fat_membros
-- leem ou gravam. Papéis:
--   admin    → tudo (serviços, caixa, pagamentos, navios/faturas, cadastros, usuários)
--   operador → lança e edita serviços; lê preços, navios e prestadores
--
-- Como aplicar: Supabase → SQL Editor → New query → cole este arquivo → Run.
-- Depois rode o bloco "PRIMEIRO ADMINISTRADOR" no fim, com o seu e-mail.
-- ════════════════════════════════════════════════════════════════════════════

-- Documentos no mesmo formato do sistema anterior:
--   servicos/AAAA-MM, caixa/AAAA, pagamentos/<id>, config/{geral,navios,prestadores,fiscal}
create table if not exists public.fat_docs (
  colecao        text not null check (colecao in ('servicos','caixa','pagamentos','config')),
  id             text not null,
  dados          jsonb not null default '{}'::jsonb,
  atualizado_em  timestamptz not null default now(),
  atualizado_por uuid default auth.uid(),
  primary key (colecao, id)
);

create table if not exists public.fat_membros (
  user_id   uuid primary key references auth.users(id) on delete cascade,
  email     text,
  nome      text,
  papel     text not null default 'operador' check (papel in ('admin','operador')),
  criado_em timestamptz not null default now()
);

-- Papel de quem está logado (security definer para não depender da RLS de fat_membros)
create or replace function public.fat_papel() returns text
language sql stable security definer set search_path = public as $$
  select papel from public.fat_membros where user_id = auth.uid()
$$;

-- O operador só enxerga/grava estes documentos
create or replace function public.fat_pode_ler(p_colecao text, p_id text) returns boolean
language sql stable as $$
  select case public.fat_papel()
    when 'admin' then true
    when 'operador' then p_colecao = 'servicos' or (p_colecao = 'config' and p_id in ('geral','navios','prestadores'))
    else false end
$$;
create or replace function public.fat_pode_gravar(p_colecao text, p_id text) returns boolean
language sql stable as $$
  select case public.fat_papel()
    when 'admin' then true
    when 'operador' then p_colecao = 'servicos' or (p_colecao = 'config' and p_id in ('navios','prestadores'))
    else false end
$$;

alter table public.fat_docs    enable row level security;
alter table public.fat_membros enable row level security;
revoke all on public.fat_docs, public.fat_membros from anon;

drop policy if exists fat_docs_select on public.fat_docs;
drop policy if exists fat_docs_insert on public.fat_docs;
drop policy if exists fat_docs_update on public.fat_docs;
drop policy if exists fat_docs_delete on public.fat_docs;
create policy fat_docs_select on public.fat_docs for select to authenticated using (public.fat_pode_ler(colecao, id));
create policy fat_docs_insert on public.fat_docs for insert to authenticated with check (public.fat_pode_gravar(colecao, id));
create policy fat_docs_update on public.fat_docs for update to authenticated using (public.fat_pode_gravar(colecao, id)) with check (public.fat_pode_gravar(colecao, id));
create policy fat_docs_delete on public.fat_docs for delete to authenticated using (public.fat_papel() = 'admin');

drop policy if exists fat_membros_select on public.fat_membros;
drop policy if exists fat_membros_admin on public.fat_membros;
create policy fat_membros_select on public.fat_membros for select to authenticated using (user_id = auth.uid() or public.fat_papel() = 'admin');
create policy fat_membros_admin  on public.fat_membros for all    to authenticated using (public.fat_papel() = 'admin') with check (public.fat_papel() = 'admin');

grant select, insert, update, delete on public.fat_docs, public.fat_membros to authenticated;

-- Mescla recursiva: objetos se combinam; null apaga a chave (mesma regra do sistema anterior)
create or replace function public.fat_jsonb_merge(a jsonb, b jsonb) returns jsonb
language plpgsql immutable as $$
declare k text; v jsonb; r jsonb := coalesce(a, '{}'::jsonb);
begin
  if b is null or jsonb_typeof(b) <> 'object' then return b; end if;
  if jsonb_typeof(r) <> 'object' then r := '{}'::jsonb; end if;
  for k, v in select * from jsonb_each(b) loop
    if v = 'null'::jsonb then
      r := r - k;
    elsif jsonb_typeof(v) = 'object' and jsonb_typeof(r -> k) = 'object' then
      r := jsonb_set(r, array[k], public.fat_jsonb_merge(r -> k, v));
    else
      r := jsonb_set(r, array[k], v);
    end if;
  end loop;
  return r;
end $$;

-- Grava um pedaço do documento de forma atômica (cria o documento com "inicial" se não existir).
-- security invoker: a RLS de fat_docs continua valendo.
create or replace function public.fat_merge(p_colecao text, p_id text, p_patch jsonb, p_inicial jsonb default '{}'::jsonb)
returns void language plpgsql security invoker set search_path = public as $$
begin
  insert into public.fat_docs as d (colecao, id, dados)
  values (p_colecao, p_id, public.fat_jsonb_merge(coalesce(p_inicial, '{}'::jsonb), p_patch))
  on conflict (colecao, id) do update
    set dados = public.fat_jsonb_merge(d.dados, p_patch),
        atualizado_em = now(), atualizado_por = auth.uid();
end $$;
grant execute on function public.fat_merge(text, text, jsonb, jsonb) to authenticated;

-- Contas criadas no login que ainda não foram liberadas (só o admin vê)
create or replace function public.fat_pendentes() returns table (user_id uuid, email text, criado_em timestamptz)
language sql stable security definer set search_path = public as $$
  select u.id, u.email::text, u.created_at from auth.users u
  where public.fat_papel() = 'admin'
    and not exists (select 1 from public.fat_membros m where m.user_id = u.id)
    and coalesce(u.raw_user_meta_data ->> 'app', '') = 'faturamento'
  order by u.created_at desc
$$;
grant execute on function public.fat_pendentes() to authenticated;

-- Tempo real (atualiza a tela de quem estiver com o sistema aberto)
do $$ begin
  alter publication supabase_realtime add table public.fat_docs;
exception when duplicate_object then null; end $$;

-- ════════════════════════════════════════════════════════════════════════════
-- PRIMEIRO ADMINISTRADOR
-- 1) Abra app.4sides.com.br/faturamento e clique em "Criar acesso" com o seu e-mail
--    (ou crie o usuário em Authentication → Users → Add user).
-- 2) Troque o e-mail abaixo e rode só este bloco:
--
-- insert into public.fat_membros (user_id, email, nome, papel)
-- select id, email, 'Luan', 'admin' from auth.users where email = 'SEU-EMAIL-AQUI'
-- on conflict (user_id) do update set papel = 'admin';
-- ════════════════════════════════════════════════════════════════════════════
