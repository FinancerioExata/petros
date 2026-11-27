set client_min_messages = warning;
-- =====================================================================================
-- Petros Financeiro · banco online (Supabase / Postgres)
-- Rode este script inteiro no SQL Editor do Supabase (uma vez). Pode rodar de novo sem perder dados.
-- =====================================================================================

create schema if not exists app;

-- ------------------------------------------------------------------ perfis de acesso (ligados ao login do Supabase)
create table if not exists public.perfis (
  id uuid primary key references auth.users(id) on delete cascade,
  email text not null,
  nome text not null default '',
  perfil text not null default 'financeiro' check (perfil in ('admin','diretoria','gerente','financeiro')),
  status text not null default 'pendente' check (status in ('pendente','ativo','bloqueado')),
  editar boolean not null default false,
  empresas bigint[] not null default '{}',
  modulos text[] not null default '{}',
  criado_em timestamptz not null default now(),
  liberado_em timestamptz,
  liberado_por text,
  ultimo_acesso timestamptz
);

-- quem está logado
create or replace function app.eu() returns public.perfis language sql stable security definer set search_path = public as $$
  select * from public.perfis where id = auth.uid()
$$;
create or replace function app.ativo() returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select status = 'ativo' from public.perfis where id = auth.uid()), false)
$$;
create or replace function app.admin() returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select status = 'ativo' and perfil = 'admin' from public.perfis where id = auth.uid()), false)
$$;
create or replace function app.pode_ver(eid bigint) returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select status = 'ativo' and (perfil = 'admin' or eid = any(empresas)) from public.perfis where id = auth.uid()), false)
$$;
create or replace function app.pode_editar(eid bigint) returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select status = 'ativo' and (perfil = 'admin' or (editar and eid = any(empresas))) from public.perfis where id = auth.uid()), false)
$$;
-- chaves do tipo "mem:12", "ext:12", "fatplan:12": o número final é a empresa
create or replace function app.empresa_da_chave(chave text) returns bigint language sql immutable as $$
  select nullif(substring(chave from ':(\d+)$'), '')::bigint
$$;
create or replace function app.pode_ver_chave(chave text) returns boolean language sql stable as $$
  select app.ativo() and (app.empresa_da_chave(chave) is null or chave ~ '^(fatplan|resplan):' or app.pode_ver(app.empresa_da_chave(chave)))
$$;
create or replace function app.pode_editar_chave(chave text) returns boolean language sql stable as $$
  select app.ativo() and (app.admin() or (case when app.empresa_da_chave(chave) is null then coalesce((select editar from public.perfis where id = auth.uid()), false)
                                              else app.pode_editar(app.empresa_da_chave(chave)) end))
$$;

-- novo cadastro: o primeiro vira administrador; os demais ficam aguardando liberação
create or replace function app.novo_usuario() returns trigger language plpgsql security definer set search_path = public as $$
declare primeiro boolean;
begin
  select not exists (select 1 from public.perfis where perfil = 'admin') into primeiro;
  insert into public.perfis(id, email, nome, perfil, status, editar)
  values (new.id, lower(new.email), coalesce(new.raw_user_meta_data->>'nome', split_part(new.email, '@', 1)),
          case when primeiro then 'admin' else 'financeiro' end, case when primeiro then 'ativo' else 'pendente' end, primeiro)
  on conflict (id) do nothing;
  return new;
end $$;
drop trigger if exists ao_criar_usuario on auth.users;
create trigger ao_criar_usuario after insert on auth.users for each row execute function app.novo_usuario();

-- ------------------------------------------------------------------ tabelas de dados (mesmas do sistema; ids gerados pelo app)
create table if not exists public.config (chave text primary key, valor text not null);
create table if not exists public.empresas (id bigint primary key, cnpj text unique not null, razao text not null, apelido text, tipo text not null default 'Empresa',
  cidade text, ativo bigint not null default 1, criado_em text);
create table if not exists public.consorcio_membros (consorcio_id bigint not null, empresa_id bigint not null, participacao double precision, primary key (consorcio_id, empresa_id));
create table if not exists public.contas (id bigint primary key, empresa_id bigint not null, banco text not null, agencia text, numero text, descricao text,
  saldo_inicial double precision, saldo_inicial_data text, ativa bigint not null default 1, criado_em text);
create table if not exists public.centros (id bigint primary key, empresa_id bigint not null, codigo text, nome text not null, tipo text not null default 'Obra',
  pai_id bigint, orcamento double precision, apelidos text, ativo bigint not null default 1, criado_em text,
  contratante text, contrato_inicial double precision, aditivos double precision, inicio text, fim text, objeto text);
create table if not exists public.participantes (id bigint primary key, empresa_id bigint not null, nome text not null, documento text, tipo text not null default 'Sócio',
  participacao double precision, ativo bigint not null default 1, criado_em text);
create table if not exists public.lancamentos (id bigint primary key, empresa_id bigint not null, natureza text not null default 'pagar', pessoa text not null,
  documento text, numero text, parcela text, emissao text, vencimento text not null, valor_bruto double precision, valor_liquido double precision not null, centro_id bigint, descricao text,
  situacao text not null default 'aberto', data_pgto text, valor_pago double precision, origem text not null default 'manual', ref text, arquivo text, obra_txt text,
  criado_em text, criado_por text, unique (empresa_id, ref));
create index if not exists ix_lanc_emp on public.lancamentos(empresa_id);
create table if not exists public.movimentos (id bigint primary key, empresa_id bigint not null, conta_id bigint, data text not null, historico text, contraparte text,
  contraparte_doc text, info text, documento text, valor double precision not null, classe text not null default 'operacional', centro_id bigint, origem text not null default 'extrato',
  ref text, arquivo text, criado_em text, criado_por text, unique (empresa_id, ref));
create index if not exists ix_mov_emp on public.movimentos(empresa_id);
create table if not exists public.saldos (conta_id bigint not null, data text not null, saldo double precision not null, origem text, primary key (conta_id, data));
create table if not exists public.vinculos (mov_id bigint primary key, empresa_id bigint not null, lanc_ids text not null, status text not null);
create table if not exists public.encargos (id bigint primary key, empresa_id bigint not null, lanc_id bigint, mov_id bigint, data text not null, vencimento text,
  pessoa text, documento text, centro_id bigint, valor_base double precision, valor_pago double precision, multa double precision not null default 0, juros double precision not null default 0, dias bigint,
  origem text not null default 'manual', ignorado bigint not null default 0, obs text, criado_em text, criado_por text);
create index if not exists ix_enc_emp on public.encargos(empresa_id);
create table if not exists public.aportes (id bigint primary key, empresa_id bigint not null, participante_id bigint, tipo text not null, data text not null,
  valor double precision not null, conta_id bigint, centro_id bigint, descricao text, mov_id bigint unique, origem text not null default 'manual', criado_em text, criado_por text);
create table if not exists public.receitas_obra (id bigint primary key, empresa_id bigint not null, centro_id bigint not null, data text not null, tipo text not null default 'Medição',
  descricao text, periodo text, nf text, valor_bruto double precision not null, impostos double precision not null default 0, recebido bigint not null default 0, data_recebimento text, valor_recebido double precision, mov_id bigint,
  criado_em text, criado_por text, origem text default 'manual', arquivo text);
create table if not exists public.obra_despesas (id bigint primary key, empresa_id bigint not null, centro_id bigint not null, data text not null, pessoa text, documento text, descricao text,
  valor double precision not null, imposto bigint not null default 0, pago bigint not null default 0, data_pgto text, valor_pago double precision, origem text not null default 'manual', arquivo text,
  criado_em text, criado_por text, pendente bigint not null default 0);
create table if not exists public.comentarios (id bigint primary key, modulo text not null, chave text not null, texto text not null, por text not null, em text not null);
create index if not exists ix_coment on public.comentarios(modulo, chave);
create table if not exists public.status_manual (modulo text not null, chave text not null, status text not null, motivo text, por text not null, em text not null, primary key (modulo, chave));
create table if not exists public.dda_arquivos (empresa_id bigint not null, nome text not null, dados text not null, enviado_em text, primary key (empresa_id, nome));
create table if not exists public.fechamentos (id bigint primary key, empresa_id bigint not null, modulo text not null, competencia text not null, criado_em text not null,
  criado_por text not null, obs text, kpis text, resumo text, relatorio text);

-- ------------------------------------------------------------------ histórico oculto (só o administrador lê)
create table if not exists public.auditoria (
  id bigserial primary key,
  em timestamptz not null default now(),
  usuario uuid,
  email text,
  nome text,
  perfil text,
  tabela text,
  acao text not null,
  registro text,
  empresa_id bigint,
  antes jsonb,
  depois jsonb,
  detalhe text
);
create index if not exists ix_aud_em on public.auditoria(em desc);
create index if not exists ix_aud_usuario on public.auditoria(usuario, em desc);

-- valores muito grandes (planilhas inteiras, arquivos) entram resumidos no histórico
create or replace function app.enxuto(j jsonb) returns jsonb language sql immutable as $$
  select coalesce(jsonb_object_agg(k, case when jsonb_typeof(v) = 'string' and length(v #>> '{}') > 600 then to_jsonb(left(v #>> '{}', 200) || '… (' || length(v #>> '{}') || ' caracteres)') else v end), '{}'::jsonb)
  from jsonb_each(j) as t(k, v)
$$;
create or replace function app.registrar() returns trigger language plpgsql security definer set search_path = public as $$
declare p public.perfis; o jsonb; n jsonb; a jsonb; d jsonb; reg text; eid bigint; k text;
begin
  select * into p from public.perfis where id = auth.uid();
  if tg_op in ('UPDATE','DELETE') then o := to_jsonb(old); end if;
  if tg_op in ('INSERT','UPDATE') then n := to_jsonb(new); end if;
  if tg_op = 'UPDATE' then
    a := '{}'; d := '{}';
    for k in select jsonb_object_keys(n) loop
      if (o -> k) is distinct from (n -> k) then a := a || jsonb_build_object(k, o -> k); d := d || jsonb_build_object(k, n -> k); end if;
    end loop;
    if d = '{}'::jsonb then return null; end if;
    if tg_table_name = 'perfis' and (d - 'ultimo_acesso') = '{}'::jsonb then return null; end if;
  else a := o; d := n; end if;
  reg := coalesce(coalesce(n, o) ->> 'id', coalesce(n, o) ->> 'chave', coalesce(n, o) ->> 'mov_id',
                  concat_ws('|', coalesce(n, o) ->> 'consorcio_id', coalesce(n, o) ->> 'conta_id', coalesce(n, o) ->> 'empresa_id', coalesce(n, o) ->> 'data', coalesce(n, o) ->> 'nome'));
  eid := coalesce((coalesce(n, o) ->> 'empresa_id')::bigint, case when tg_table_name = 'empresas' then (coalesce(n, o) ->> 'id')::bigint end,
                  app.empresa_da_chave(coalesce(n, o) ->> 'chave'), app.empresa_da_chave(coalesce(n, o) ->> 'modulo'), (coalesce(n, o) ->> 'consorcio_id')::bigint);
  insert into public.auditoria(usuario, email, nome, perfil, tabela, acao, registro, empresa_id, antes, depois)
  values (auth.uid(), coalesce(p.email, 'sistema'), p.nome, p.perfil, tg_table_name,
          case tg_op when 'INSERT' then 'incluiu' when 'UPDATE' then 'alterou' else 'excluiu' end, reg, eid,
          case when a is null then null else app.enxuto(a) end, case when d is null then null else app.enxuto(d) end);
  return null;
end $$;

-- ações que não mudam dados (entrar, sair, abrir tela, exportar) chegam por aqui
create or replace function public.registrar_acao(acao text, detalhe text default null, empresa bigint default null) returns void language plpgsql security definer set search_path = public as $$
declare p public.perfis;
begin
  select * into p from public.perfis where id = auth.uid();
  if p.id is null then return; end if;
  insert into public.auditoria(usuario, email, nome, perfil, tabela, acao, empresa_id, detalhe) values (p.id, p.email, p.nome, p.perfil, null, left(acao, 80), empresa, left(detalhe, 2000));
  if acao = 'entrou' then update public.perfis set ultimo_acesso = now() where id = p.id; end if;
end $$;

-- ------------------------------------------------------------------ segurança por linha (cada pessoa só recebe os CNPJs liberados)
do $$
declare t text;
begin
  -- tabelas com empresa_id
  foreach t in array array['contas','centros','participantes','lancamentos','movimentos','vinculos','encargos','aportes','receitas_obra','obra_despesas','dda_arquivos','fechamentos'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists ver on public.%I', t);
    execute format('drop policy if exists incluir on public.%I', t);
    execute format('drop policy if exists alterar on public.%I', t);
    execute format('drop policy if exists excluir on public.%I', t);
    execute format('create policy ver on public.%I for select to authenticated using (app.pode_ver(empresa_id))', t);
    execute format('create policy incluir on public.%I for insert to authenticated with check (app.pode_editar(empresa_id))', t);
    execute format('create policy alterar on public.%I for update to authenticated using (app.pode_editar(empresa_id)) with check (app.pode_editar(empresa_id))', t);
    execute format('create policy excluir on public.%I for delete to authenticated using (app.pode_editar(empresa_id))', t);
  end loop;
  -- tabelas sem empresa_id: regra própria
  foreach t in array array['empresas','consorcio_membros','saldos','comentarios','status_manual','config','perfis','auditoria'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists ver on public.%I', t);
    execute format('drop policy if exists incluir on public.%I', t);
    execute format('drop policy if exists alterar on public.%I', t);
    execute format('drop policy if exists excluir on public.%I', t);
  end loop;
  -- histórico em todas as tabelas de dados
  foreach t in array array['config','empresas','consorcio_membros','contas','centros','participantes','lancamentos','movimentos','saldos','vinculos','encargos','aportes',
                           'receitas_obra','obra_despesas','comentarios','status_manual','dda_arquivos','fechamentos','perfis'] loop
    execute format('drop trigger if exists historico on public.%I', t);
    execute format('create trigger historico after insert or update or delete on public.%I for each row execute function app.registrar()', t);
  end loop;
end $$;

create policy ver on public.empresas for select to authenticated using (app.pode_ver(id));
create policy incluir on public.empresas for insert to authenticated with check (app.admin());
create policy alterar on public.empresas for update to authenticated using (app.admin()) with check (app.admin());
create policy excluir on public.empresas for delete to authenticated using (app.admin());

create policy ver on public.consorcio_membros for select to authenticated using (app.pode_ver(consorcio_id) or app.pode_ver(empresa_id));
create policy incluir on public.consorcio_membros for insert to authenticated with check (app.admin());
create policy alterar on public.consorcio_membros for update to authenticated using (app.admin()) with check (app.admin());
create policy excluir on public.consorcio_membros for delete to authenticated using (app.admin());

create policy ver on public.saldos for select to authenticated using (exists (select 1 from public.contas c where c.id = conta_id and app.pode_ver(c.empresa_id)));
create policy incluir on public.saldos for insert to authenticated with check (exists (select 1 from public.contas c where c.id = conta_id and app.pode_editar(c.empresa_id)));
create policy alterar on public.saldos for update to authenticated using (exists (select 1 from public.contas c where c.id = conta_id and app.pode_editar(c.empresa_id)));
create policy excluir on public.saldos for delete to authenticated using (exists (select 1 from public.contas c where c.id = conta_id and app.pode_editar(c.empresa_id)));

create policy ver on public.comentarios for select to authenticated using (app.pode_ver_chave(modulo));
create policy incluir on public.comentarios for insert to authenticated with check (app.pode_ver_chave(modulo));
create policy alterar on public.comentarios for update to authenticated using (app.pode_ver_chave(modulo));
create policy excluir on public.comentarios for delete to authenticated using (app.pode_editar_chave(modulo) or por = (select email from public.perfis where id = auth.uid()));

create policy ver on public.status_manual for select to authenticated using (app.pode_ver_chave(modulo));
create policy incluir on public.status_manual for insert to authenticated with check (app.pode_editar_chave(modulo));
create policy alterar on public.status_manual for update to authenticated using (app.pode_editar_chave(modulo));
create policy excluir on public.status_manual for delete to authenticated using (app.pode_editar_chave(modulo));

create policy ver on public.config for select to authenticated using (app.pode_ver_chave(chave));
create policy incluir on public.config for insert to authenticated with check (app.pode_editar_chave(chave));
create policy alterar on public.config for update to authenticated using (app.pode_editar_chave(chave));
create policy excluir on public.config for delete to authenticated using (app.pode_editar_chave(chave));

create policy ver on public.perfis for select to authenticated using (id = auth.uid() or app.admin());
create policy alterar on public.perfis for update to authenticated using (app.admin()) with check (app.admin());
create policy excluir on public.perfis for delete to authenticated using (app.admin() and id <> auth.uid());

create policy ver on public.auditoria for select to authenticated using (app.admin());
-- (sem políticas de inclusão/alteração/exclusão: ninguém mexe no histórico pelo app)

-- o administrador não pode tirar o próprio acesso de administrador por engano
create or replace function app.protege_admin() returns trigger language plpgsql as $$
begin
  if old.id = auth.uid() and (new.perfil <> 'admin' or new.status <> 'ativo') then raise exception 'Você não pode tirar o seu próprio acesso de administrador.'; end if;
  return new;
end $$;
drop trigger if exists protege_admin on public.perfis;
create trigger protege_admin before update on public.perfis for each row execute function app.protege_admin();

-- usuário que ainda não entrou não acessa nada
revoke all on all tables in schema public from anon;
grant usage on schema app to authenticated;
grant execute on all functions in schema app to authenticated;
grant select, insert, update, delete on all tables in schema public to authenticated;
revoke insert, update, delete on public.auditoria from authenticated;
grant execute on function public.registrar_acao(text, text, bigint) to authenticated;

-- ------------------------------------------------------------------ tempo real
do $$
declare t text;
begin
  foreach t in array array['config','empresas','consorcio_membros','contas','centros','participantes','lancamentos','movimentos','saldos','vinculos','encargos','aportes',
                           'receitas_obra','obra_despesas','comentarios','status_manual','dda_arquivos','fechamentos','perfis'] loop
    begin
      execute format('alter publication supabase_realtime add table public.%I', t);
    exception when duplicate_object then null; end;
  end loop;
end $$;
