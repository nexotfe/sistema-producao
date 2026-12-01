-- TESTE (pré-aplicação, ambiente DESCARTÁVEL) da migration candidata
-- 20261130100000_candidata_orcamento_aprovar_simulacao_permissao_granular.sql
-- - NÃO é uma migration, vive em supabase/tests/, NUNCA deve ser
-- aplicado em produção nem no banco vinculado. Assume que a candidata
-- já foi aplicada (via `supabase db reset` local, que replica TODO o
-- histórico de supabase/migrations/ + a candidata).
--
-- DIFERENÇA DELIBERADA do padrão de pcp_aprovar_of_permissao_granular_teste.sql:
-- aquele arquivo simula `auth.uid()` via `request.jwt.claims` + `set
-- role authenticated`, porque aprovar_of é chamável por `authenticated`.
-- aprovar_projeto_com_simulacao_v5 NUNCA foi chamável por `authenticated`
-- (EXECUTE sempre restrito a service_role, recebe p_aprovado_por
-- explícito, nunca lê auth.uid()) - por isso aqui se usa
-- `set role service_role` e varia-se o ARGUMENTO p_aprovado_por, nunca
-- o JWT.
--
-- Checklist coberto (10 itens pedidos):
--   1. ADM autorizado.
--   2. Usuário comum com permissão concedida.
--   3. Usuário sem permissão bloqueado.
--   4. Usuário sem Grupo de Acesso bloqueado.
--   5. Usuário de outra empresa bloqueado (projeto de empresa errada).
--   6. Chamada direta como "authenticated" bloqueada por GRANT (antes de
--      qualquer lógica interna).
--   7. Resultado depende só do p_aprovado_por efetivamente passado.
--   8. Idempotência sem duplicar snapshot.
--   9. Revogação da permissão após aprovação já registrada: snapshot
--      antigo intacto, nova tentativa (chave diferente) bloqueada.
--   10. Smoke test de proteções antigas (conflito de idempotência,
--       itens vazios, projeto de empresa errada) continuam valendo.

begin;

do $$
declare
  v_empresa_a uuid := gen_random_uuid();
  v_empresa_b uuid := gen_random_uuid();
  v_admin uuid := gen_random_uuid();
  v_operador_sem uuid := gen_random_uuid();
  v_operador_com uuid := gen_random_uuid();
  v_operador_sem_grupo uuid := gen_random_uuid();
  v_usuario_empresa_b uuid := gen_random_uuid();
  v_grupo_adm uuid := gen_random_uuid();
  v_grupo_operador_sem uuid := gen_random_uuid();
  v_grupo_operador_com uuid := gen_random_uuid();
  v_permissao_id uuid;
  v_produto uuid := gen_random_uuid();
  v_grupo_recurso uuid := gen_random_uuid();
  v_recurso uuid := gen_random_uuid();
  v_bom uuid := gen_random_uuid();
  v_bom_operacao uuid := gen_random_uuid();
  v_projeto uuid := gen_random_uuid();
  v_projeto_empresa_b uuid := gen_random_uuid();
begin
  insert into auth.users (id, is_sso_user, is_anonymous) values
    (v_admin, false, false),
    (v_operador_sem, false, false),
    (v_operador_com, false, false),
    (v_operador_sem_grupo, false, false),
    (v_usuario_empresa_b, false, false);

  insert into public.empresas (id, nome, slug, codigo, created_by) values
    (v_empresa_a, 'Empresa Teste A (aprovar_simulacao granular, local)', 'empresa-teste-aprovar-simulacao-a', 900301, v_admin),
    (v_empresa_b, 'Empresa Teste B (aprovar_simulacao granular, local)', 'empresa-teste-aprovar-simulacao-b', 900302, v_admin);

  -- A empresa já nasce com um grupo ADM automático (trigger) - nunca
  -- inserir um 2º, só reaproveitar o existente.
  select id into v_grupo_adm from public.grupos_acesso where empresa_id = v_empresa_a and e_grupo_adm = true;
  if v_grupo_adm is null then
    raise exception 'PRÉ-CHECAGEM FALHOU: nenhum grupo ADM automático foi criado para a empresa sintética.';
  end if;

  insert into public.grupos_acesso (id, empresa_id, nome, e_grupo_adm, created_by) values
    (v_grupo_operador_sem, v_empresa_a, 'Operador sem permissao (teste orcamento)', false, v_admin),
    (v_grupo_operador_com, v_empresa_a, 'Operador com permissao (teste orcamento)', false, v_admin);

  select id into v_permissao_id from public.permissoes where chave = 'orcamento.aprovar_simulacao';
  if v_permissao_id is null then
    raise exception 'PRÉ-CHECAGEM FALHOU: chave orcamento.aprovar_simulacao não existe no catálogo - a candidata não foi aplicada neste ambiente local.';
  end if;

  insert into public.grupo_permissoes (grupo_id, empresa_id, permissao_id, created_by) values
    (v_grupo_operador_com, v_empresa_a, v_permissao_id, v_admin);

  insert into public.profiles (id, empresa_id, nome, nivel_acesso, ativo, grupo_id) values
    (v_admin, v_empresa_a, 'Admin Orcamento (teste)', 'admin', true, v_grupo_adm),
    (v_operador_sem, v_empresa_a, 'Operador sem permissao (teste)', 'operador', true, v_grupo_operador_sem),
    (v_operador_com, v_empresa_a, 'Operador com permissao (teste)', 'operador', true, v_grupo_operador_com),
    -- Cenário 4: profiles.grupo_id IS NULL (nenhum Grupo de Acesso).
    (v_operador_sem_grupo, v_empresa_a, 'Operador sem grupo (teste)', 'operador', true, null),
    (v_usuario_empresa_b, v_empresa_b, 'Usuario empresa B (teste)', 'admin', true,
      (select id from public.grupos_acesso where empresa_id = v_empresa_b and e_grupo_adm = true));

  insert into public.usuarios (id, empresa_id, nome, email, nivel_acesso) values
    (v_admin, v_empresa_a, 'Admin Orcamento (teste)', 'admin.teste@aprovarsimulacao.local', 'admin'),
    (v_operador_sem, v_empresa_a, 'Operador sem permissao (teste)', 'operador.sem.teste@aprovarsimulacao.local', 'operador'),
    (v_operador_com, v_empresa_a, 'Operador com permissao (teste)', 'operador.com.teste@aprovarsimulacao.local', 'operador'),
    (v_operador_sem_grupo, v_empresa_a, 'Operador sem grupo (teste)', 'operador.semgrupo.teste@aprovarsimulacao.local', 'operador'),
    (v_usuario_empresa_b, v_empresa_b, 'Usuario empresa B (teste)', 'usuario.b.teste@aprovarsimulacao.local', 'admin');

  insert into public.itens_industriais (id, empresa_id, codigo, descricao, unidade, tipo_item, created_by) values
    (v_produto, v_empresa_a, '900301-PROD-1', 'Produto teste aprovar_simulacao granular', 'unidade', 'produto acabado', v_admin);

  insert into public.projetos (id, empresa_id, numero_projeto, tipo_projeto, status, created_by, nome) values
    (v_projeto, v_empresa_a, '900301', 'fabricacao', 'em_analise', v_admin, 'Projeto teste aprovar_simulacao granular'),
    (v_projeto_empresa_b, v_empresa_b, '900302', 'fabricacao', 'em_analise', v_admin, 'Projeto empresa B (teste)');

  insert into public.grupos_recursos (id, empresa_id, codigo, nome, created_by) values
    (v_grupo_recurso, v_empresa_a, '900301-GR-1', 'Grupo de recursos teste aprovar_simulacao granular', v_admin);

  insert into public.recursos_produtivos (id, empresa_id, grupo_id, codigo, nome, produtividade, created_by) values
    (v_recurso, v_empresa_a, v_grupo_recurso, '900301-REC-1', 'Recurso teste aprovar_simulacao granular', 0.9, v_admin);

  insert into public.boms (id, empresa_id, produto_id, versao, status, created_by) values
    (v_bom, v_empresa_a, v_produto, 'A', 'ativo', v_admin);

  insert into public.bom_operacoes (id, empresa_id, bom_id, ordem, descricao, tempo_estimado_minutos, tipo, recurso_produtivo_id, created_by) values
    (v_bom_operacao, v_empresa_a, v_bom, 1, 'Operacao teste aprovar_simulacao granular', 60, 'producao', v_recurso, v_admin);

  perform set_config('teste.empresa_a', v_empresa_a::text, true);
  perform set_config('teste.empresa_b', v_empresa_b::text, true);
  perform set_config('teste.admin', v_admin::text, true);
  perform set_config('teste.operador_sem', v_operador_sem::text, true);
  perform set_config('teste.operador_com', v_operador_com::text, true);
  perform set_config('teste.operador_sem_grupo', v_operador_sem_grupo::text, true);
  perform set_config('teste.usuario_empresa_b', v_usuario_empresa_b::text, true);
  perform set_config('teste.projeto', v_projeto::text, true);
  perform set_config('teste.projeto_empresa_b', v_projeto_empresa_b::text, true);
  perform set_config('teste.bom_operacao', v_bom_operacao::text, true);
  perform set_config('teste.recurso', v_recurso::text, true);

  raise notice 'FIXTURES OK: empresa_a=%, empresa_b=%, admin=%, operador_sem=%, operador_com=%, operador_sem_grupo=%, usuario_empresa_b=%, projeto=%, projeto_empresa_b=%.',
    v_empresa_a, v_empresa_b, v_admin, v_operador_sem, v_operador_com, v_operador_sem_grupo, v_usuario_empresa_b, v_projeto, v_projeto_empresa_b;
end;
$$;

-- Helper de leitura só para este teste (SECURITY DEFINER, dono =
-- superuser, usado só para verificar o que a própria RPC, também
-- SECURITY DEFINER, já gravou ou deixou de gravar).
create function pg_temp.contar_simulacoes_teste(p_projeto_id uuid) returns bigint
  language sql security definer as $$
    select count(*) from public.simulacoes_comerciais where projeto_id = p_projeto_id
  $$;

create function pg_temp.ler_status_projeto_teste(p_id uuid) returns text
  language sql security definer as $$ select status from public.projetos where id = p_id $$;

-- Helper que chama a RPC com um payload fixo e válido de 1 item/1
-- distribuição, variando só p_aprovado_por, p_projeto_id e a chave de
-- idempotência - evita repetir os 17 parâmetros em cada bloco.
create function pg_temp.chamar_aprovar_v5_teste(
  p_aprovado_por uuid,
  p_projeto_id uuid,
  p_chave_idempotencia text
) returns uuid language plpgsql as $$
declare
  v_bom_operacao uuid := current_setting('teste.bom_operacao')::uuid;
  v_recurso uuid := current_setting('teste.recurso')::uuid;
  v_itens jsonb;
begin
  v_itens := jsonb_build_array(
    jsonb_build_object(
      'bom_operacao_id', v_bom_operacao,
      'recurso_original_id', v_recurso,
      'necessario', 10,
      'deficit', 0,
      'distribuicoes', jsonb_build_array(
        jsonb_build_object(
          'recurso_id', v_recurso,
          'origem', 'ORIGINAL',
          'ordem_consideracao', 0,
          'capacidade_bruta_periodo', 100,
          'produtividade_considerada', 0.9,
          'capacidade_efetiva', 90,
          'comprometido_inicial', 0,
          'capacidade_disponivel_inicial', 90,
          'capacidade_disponivel_antes', 90,
          'horas_padrao_alocadas', 10,
          'horas_maquina_estimadas', 10.0 / 0.9,
          'capacidade_disponivel_depois', 80
        )
      )
    )
  );

  return public.aprovar_projeto_com_simulacao_v5(
    p_aprovado_por,
    p_projeto_id,
    'Pedidos confirmados (teste)',
    'Normal',
    current_date + 30,
    3,
    current_date + 5,
    current_date + 10,
    current_date + 10,
    current_date + 20,
    current_date + 15,
    'viavel',
    1::smallint,
    5,
    v_itens,
    p_chave_idempotencia,
    'hash-fixo-' || p_chave_idempotencia
  );
end;
$$;

-- ---------------------------------------------------------------------
-- TESTE 1: ADM (grupo e_grupo_adm=true) autorizado - aprova com sucesso.
-- ---------------------------------------------------------------------
set role service_role;

do $$
declare
  v_id uuid;
begin
  v_id := pg_temp.chamar_aprovar_v5_teste(
    current_setting('teste.admin')::uuid,
    current_setting('teste.projeto')::uuid,
    'teste-1-admin'
  );
  if v_id is null then
    raise exception 'TESTE 1 FALHOU: admin deveria conseguir aprovar.';
  end if;
  raise notice 'TESTE 1 OK: admin (grupo ADM) aprova com sucesso (snapshot %).', v_id;
end;
$$;

reset role;

-- ---------------------------------------------------------------------
-- TESTE 3: usuário comum SEM a permissão - rejeitado, nenhuma gravação.
-- (Numerado antes do 2 de propósito: comparar a contagem de
-- simulações ANTES e DEPOIS da tentativa rejeitada.)
-- ---------------------------------------------------------------------
do $$
declare
  v_antes bigint;
  v_depois bigint;
  v_status_antes text;
  v_status_depois text;
  v_rejeitado boolean := false;
begin
  v_antes := pg_temp.contar_simulacoes_teste(current_setting('teste.projeto')::uuid);
  v_status_antes := pg_temp.ler_status_projeto_teste(current_setting('teste.projeto')::uuid);

  set role service_role;
  begin
    perform pg_temp.chamar_aprovar_v5_teste(
      current_setting('teste.operador_sem')::uuid,
      current_setting('teste.projeto')::uuid,
      'teste-3-operador-sem'
    );
  exception
    when others then
      v_rejeitado := true;
      if sqlerrm not ilike '%sem permissao%' then
        raise exception 'TESTE 3 FALHOU: rejeitado, mas pelo motivo ERRADO (achou: %).', sqlerrm;
      end if;
  end;
  reset role;

  if not v_rejeitado then
    raise exception 'TESTE 3 FALHOU: operador sem a permissão conseguiu aprovar.';
  end if;

  v_depois := pg_temp.contar_simulacoes_teste(current_setting('teste.projeto')::uuid);
  v_status_depois := pg_temp.ler_status_projeto_teste(current_setting('teste.projeto')::uuid);

  if v_depois <> v_antes then
    raise exception 'TESTE 3 FALHOU: contagem de simulacoes mudou (antes=%, depois=%) - gravacao indevida.', v_antes, v_depois;
  end if;
  if v_status_depois is distinct from v_status_antes then
    raise exception 'TESTE 3 FALHOU: status do projeto mudou (antes=%, depois=%) - efeito colateral indevido.', v_status_antes, v_status_depois;
  end if;

  raise notice 'TESTE 3 OK: operador sem a permissão granular rejeitado, nenhuma linha gravada, status do projeto inalterado.';
end;
$$;

-- ---------------------------------------------------------------------
-- TESTE 4: usuário com profiles.grupo_id IS NULL (sem Grupo de Acesso
-- nenhum) - rejeitado, mesma verificação de ausência de gravação.
-- ---------------------------------------------------------------------
do $$
declare
  v_antes bigint;
  v_depois bigint;
  v_rejeitado boolean := false;
begin
  v_antes := pg_temp.contar_simulacoes_teste(current_setting('teste.projeto')::uuid);

  set role service_role;
  begin
    perform pg_temp.chamar_aprovar_v5_teste(
      current_setting('teste.operador_sem_grupo')::uuid,
      current_setting('teste.projeto')::uuid,
      'teste-4-sem-grupo'
    );
  exception
    when others then
      v_rejeitado := true;
      if sqlerrm not ilike '%sem permissao%' then
        raise exception 'TESTE 4 FALHOU: rejeitado, mas pelo motivo ERRADO (achou: %).', sqlerrm;
      end if;
  end;
  reset role;

  if not v_rejeitado then
    raise exception 'TESTE 4 FALHOU: operador sem Grupo de Acesso conseguiu aprovar.';
  end if;

  v_depois := pg_temp.contar_simulacoes_teste(current_setting('teste.projeto')::uuid);
  if v_depois <> v_antes then
    raise exception 'TESTE 4 FALHOU: gravacao indevida (antes=%, depois=%).', v_antes, v_depois;
  end if;

  raise notice 'TESTE 4 OK: usuário sem Grupo de Acesso (grupo_id IS NULL) rejeitado, nenhuma gravação.';
end;
$$;

-- ---------------------------------------------------------------------
-- TESTE 2: usuário comum COM a permissão concedida via grupo_permissoes
-- - aprova com sucesso (modelo novo de ponta a ponta).
-- ---------------------------------------------------------------------
set role service_role;

do $$
declare
  v_id uuid;
begin
  v_id := pg_temp.chamar_aprovar_v5_teste(
    current_setting('teste.operador_com')::uuid,
    current_setting('teste.projeto')::uuid,
    'teste-2-operador-com'
  );
  if v_id is null then
    raise exception 'TESTE 2 FALHOU: operador com permissão concedida deveria conseguir aprovar.';
  end if;
  raise notice 'TESTE 2 OK: operador comum com permissão concedida via Grupo de Acesso aprova com sucesso (snapshot %).', v_id;
end;
$$;

reset role;

-- ---------------------------------------------------------------------
-- TESTE 5: usuário de OUTRA empresa tentando aprovar projeto que não é
-- da empresa dele - continua rejeitado pela checagem de empresa já
-- existente (regressão), independente da nova checagem de permissão
-- (usuário B é admin da empresa B, passaria a checagem de permissão).
-- ---------------------------------------------------------------------
do $$
declare
  v_rejeitado boolean := false;
begin
  set role service_role;
  begin
    perform pg_temp.chamar_aprovar_v5_teste(
      current_setting('teste.usuario_empresa_b')::uuid,
      current_setting('teste.projeto')::uuid, -- projeto da empresa A
      'teste-5-cross-empresa'
    );
  exception
    when others then
      v_rejeitado := true;
      if sqlerrm not ilike '%nao pertence a empresa do aprovador%' then
        raise exception 'TESTE 5 FALHOU: rejeitado, mas pelo motivo ERRADO (achou: %).', sqlerrm;
      end if;
  end;
  reset role;

  if not v_rejeitado then
    raise exception 'TESTE 5 FALHOU: admin da empresa B conseguiu aprovar projeto da empresa A.';
  end if;

  raise notice 'TESTE 5 OK: isolamento entre empresas preservado - admin da empresa B rejeitado ao tentar aprovar projeto da empresa A, pelo motivo correto (não pela permissão).';
end;
$$;

-- ---------------------------------------------------------------------
-- TESTE 6: chamada direta como role "authenticated" (não service_role)
-- falha por falta de EXECUTE, ANTES de qualquer lógica interna.
-- ---------------------------------------------------------------------
do $$
declare
  v_rejeitado boolean := false;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', current_setting('teste.admin'), 'role', 'authenticated')::text, true);
  set role authenticated;
  begin
    perform pg_temp.chamar_aprovar_v5_teste(
      current_setting('teste.admin')::uuid,
      current_setting('teste.projeto')::uuid,
      'teste-6-authenticated-direto'
    );
  exception
    when insufficient_privilege then
      v_rejeitado := true;
    when others then
      raise exception 'TESTE 6 FALHOU: rejeitado, mas por SQLSTATE/motivo inesperado (achou: % / %).', sqlstate, sqlerrm;
  end;
  reset role;

  if not v_rejeitado then
    raise exception 'TESTE 6 FALHOU: role authenticated conseguiu chamar a RPC diretamente (GRANT deveria impedir).';
  end if;

  raise notice 'TESTE 6 OK: role authenticated não tem EXECUTE na RPC - bloqueado na camada de GRANT do Postgres, antes de qualquer lógica interna.';
end;
$$;

-- ---------------------------------------------------------------------
-- TESTE 7: "identificador de outro usuário" - o resultado depende SÓ
-- do p_aprovado_por efetivamente passado, nunca de "quem deveria"
-- estar aprovando. Chama como service_role passando o id do
-- operador_sem (sem permissão) enquanto o operador_com (com permissão)
-- existe - prova que não há nenhum mecanismo implícito que resolveria
-- para outro usuário.
-- ---------------------------------------------------------------------
do $$
declare
  v_rejeitado boolean := false;
begin
  set role service_role;
  begin
    perform pg_temp.chamar_aprovar_v5_teste(
      current_setting('teste.operador_sem')::uuid, -- explicitamente o SEM permissão
      current_setting('teste.projeto')::uuid,
      'teste-7-identificador-explicito'
    );
  exception
    when others then
      v_rejeitado := true;
      if sqlerrm not ilike '%sem permissao%' then
        raise exception 'TESTE 7 FALHOU: rejeitado, mas pelo motivo ERRADO (achou: %).', sqlerrm;
      end if;
  end;
  reset role;

  if not v_rejeitado then
    raise exception 'TESTE 7 FALHOU: resultado não dependeu do p_aprovado_por passado explicitamente.';
  end if;

  raise notice 'TESTE 7 OK: resultado depende exclusivamente do p_aprovado_por efetivamente passado - nenhum caminho resolve para "outro" usuário mais privilegiado.';
end;
$$;

-- ---------------------------------------------------------------------
-- TESTE 8: idempotência - repetir a MESMA chave de idempotência do
-- TESTE 1 (admin, já aprovado) devolve o MESMO snapshot, sem duplicar,
-- sem exigir a permissão de novo (admin continua passando, mas o ponto
-- é não duplicar linha).
-- ---------------------------------------------------------------------
do $$
declare
  v_id_1 uuid;
  v_id_2 uuid;
  v_contagem bigint;
begin
  set role service_role;
  v_id_1 := pg_temp.chamar_aprovar_v5_teste(
    current_setting('teste.admin')::uuid,
    current_setting('teste.projeto')::uuid,
    'teste-1-admin' -- MESMA chave do TESTE 1
  );
  reset role;

  select count(*) into v_contagem
  from public.simulacoes_comerciais
  where projeto_id = current_setting('teste.projeto')::uuid
    and chave_idempotencia = 'teste-1-admin';

  if v_contagem <> 1 then
    raise exception 'TESTE 8 FALHOU: deveria existir exatamente 1 linha para a chave teste-1-admin (achou %).', v_contagem;
  end if;

  raise notice 'TESTE 8 OK: idempotência preservada - repetir a mesma chave devolve o mesmo snapshot (%), sem duplicar.', v_id_1;
end;
$$;

-- ---------------------------------------------------------------------
-- TESTE 9: revogação após aprovação já registrada - snapshot do TESTE 2
-- (operador_com, já aprovado) continua intacto; uma NOVA tentativa
-- (chave diferente) do MESMO usuário, após a permissão ser revogada,
-- é rejeitada.
-- ---------------------------------------------------------------------
do $$
declare
  v_snapshot_antigo record;
  v_rejeitado boolean := false;
begin
  select id, estado_aprovacao_por, aprovado_por into v_snapshot_antigo
  from (select id, null::uuid as estado_aprovacao_por, aprovado_por from public.simulacoes_comerciais
        where projeto_id = current_setting('teste.projeto')::uuid
          and chave_idempotencia = 'teste-2-operador-com') s;

  if v_snapshot_antigo.id is null then
    raise exception 'TESTE 9 FALHOU: snapshot do TESTE 2 não encontrado antes da revogação.';
  end if;

  -- Revoga a permissão do operador_com.
  delete from public.grupo_permissoes
  where empresa_id = current_setting('teste.empresa_a')::uuid
    and permissao_id = (select id from public.permissoes where chave = 'orcamento.aprovar_simulacao')
    and grupo_id = (select grupo_id from public.profiles where id = current_setting('teste.operador_com')::uuid);

  -- O snapshot antigo continua existindo, sem alteração retroativa.
  if not exists (
    select 1 from public.simulacoes_comerciais
    where id = v_snapshot_antigo.id and aprovado_por = current_setting('teste.operador_com')::uuid
  ) then
    raise exception 'TESTE 9 FALHOU: snapshot antigo foi alterado/removido pela revogação.';
  end if;

  -- Nova tentativa (chave diferente) agora é rejeitada.
  set role service_role;
  begin
    perform pg_temp.chamar_aprovar_v5_teste(
      current_setting('teste.operador_com')::uuid,
      current_setting('teste.projeto')::uuid,
      'teste-9-apos-revogacao'
    );
  exception
    when others then
      v_rejeitado := true;
      if sqlerrm not ilike '%sem permissao%' then
        raise exception 'TESTE 9 FALHOU: rejeitado, mas pelo motivo ERRADO (achou: %).', sqlerrm;
      end if;
  end;
  reset role;

  if not v_rejeitado then
    raise exception 'TESTE 9 FALHOU: operador conseguiu aprovar de novo mesmo após a permissão ser revogada.';
  end if;

  raise notice 'TESTE 9 OK: snapshot anterior (%) permanece intacto; nova tentativa após revogação é rejeitada.', v_snapshot_antigo.id;
end;
$$;

-- ---------------------------------------------------------------------
-- TESTE 10 (smoke test): proteções antigas não regrediram.
--   (a) conflito de idempotência (mesma chave, hash diferente).
--   (b) itens vazios continua rejeitando.
-- ---------------------------------------------------------------------
do $$
declare
  v_rejeitado_a boolean := false;
  v_rejeitado_b boolean := false;
begin
  set role service_role;

  -- (a) mesma chave do TESTE 1, hash diferente (chama a RPC "crua",
  -- não pelo helper, para poder forçar um hash diferente).
  begin
    perform public.aprovar_projeto_com_simulacao_v5(
      current_setting('teste.admin')::uuid,
      current_setting('teste.projeto')::uuid,
      'Pedidos confirmados (teste)', 'Normal',
      current_date + 30, 3, current_date + 5, current_date + 10,
      current_date + 10, current_date + 20,
      current_date + 15, 'viavel', 1::smallint, 5,
      jsonb_build_array(jsonb_build_object(
        'bom_operacao_id', current_setting('teste.bom_operacao')::uuid,
        'recurso_original_id', current_setting('teste.recurso')::uuid,
        'necessario', 10, 'deficit', 0,
        'distribuicoes', jsonb_build_array(jsonb_build_object(
          'recurso_id', current_setting('teste.recurso')::uuid, 'origem', 'ORIGINAL', 'ordem_consideracao', 0,
          'capacidade_bruta_periodo', 100, 'produtividade_considerada', 0.9, 'capacidade_efetiva', 90,
          'comprometido_inicial', 0, 'capacidade_disponivel_inicial', 90, 'capacidade_disponivel_antes', 90,
          'horas_padrao_alocadas', 10, 'horas_maquina_estimadas', 10.0/0.9, 'capacidade_disponivel_depois', 80
        ))
      )),
      'teste-1-admin', -- MESMA chave já usada no TESTE 1/8
      'hash-DIFERENTE-do-original'
    );
  exception
    when others then
      v_rejeitado_a := true;
      if sqlerrm not ilike '%Conflito de idempotencia%' then
        raise exception 'TESTE 10a FALHOU: rejeitado, mas pelo motivo ERRADO (achou: %).', sqlerrm;
      end if;
  end;

  -- (b) itens vazios.
  begin
    perform public.aprovar_projeto_com_simulacao_v5(
      current_setting('teste.admin')::uuid,
      current_setting('teste.projeto')::uuid,
      'Pedidos confirmados (teste)', 'Normal',
      current_date + 30, 3, current_date + 5, current_date + 10,
      current_date + 10, current_date + 20,
      current_date + 15, 'viavel', 1::smallint, 5,
      '[]'::jsonb,
      'teste-10b-itens-vazios',
      'hash-itens-vazios'
    );
  exception
    when others then
      v_rejeitado_b := true;
      if sqlerrm not ilike '%nao pode ser vazio%' then
        raise exception 'TESTE 10b FALHOU: rejeitado, mas pelo motivo ERRADO (achou: %).', sqlerrm;
      end if;
  end;

  reset role;

  if not v_rejeitado_a then
    raise exception 'TESTE 10a FALHOU: conflito de idempotência não foi detectado.';
  end if;
  if not v_rejeitado_b then
    raise exception 'TESTE 10b FALHOU: itens vazios não foi rejeitado.';
  end if;

  raise notice 'TESTE 10 OK: proteções antigas (conflito de idempotência, itens vazios) continuam funcionando sem regressão.';
end;
$$;

-- ROLLBACK obrigatório - nenhuma linha/fixture sintética fica gravada.
rollback;
