-- TESTE (pré-aplicação, ambiente DESCARTÁVEL) da migration candidata
-- 20261125100000_candidata_pcp_conferencia_materiais_antes_aprovacao.sql
-- - NÃO é uma migration, vive em supabase/tests/, NUNCA deve ser
-- aplicado em produção nem no banco vinculado. Assume que a candidata
-- já foi aplicada (via `supabase db reset` local) - NÃO embute o DDL
-- dela.
--
-- Matriz coberta (autorizada pelo usuário nesta rodada):
--   1. Confirmar sem nenhuma alteração.
--   2. Corrigir quantidade + substituir material + adicionar material
--      fora da proposta + consolidar duplicados, numa única OF.
--   3. Aprovar sem confirmar (interruptor ligado) - bloqueado, sem
--      escrita parcial.
--   4. OF sem matéria-prima (BOM vazio, ex. Serviço) - confirma com
--      zero materiais, aprova normalmente.
--   5. Interruptor desligado DEPOIS da confirmação, ANTES da aprovação
--      - aprova pelo fato já confirmado, sem duplicar necessidade.
--   6. Interruptor ligado DEPOIS de a OF existir sem confirmação -
--      aprovação passa a exigir conferência a partir desse instante.
--   7. BOM editado DEPOIS da confirmação, ANTES da aprovação - a
--      necessidade confirmada permanece intacta (independência do
--      ponto A da investigação prévia).
--   8. Regressão legado - empresa com interruptor ausente/OFF aprova
--      exatamente como antes (gerar_necessidades_de_of, bom_expansao).
--   9. Permissões: usuário sem pcp.conferir_materiais_of é rejeitado;
--      usuário com pcp.conferir_materiais_of mas sem pcp.aprovar_of
--      confirma mas não aprova; administrador continua funcionando
--      sem nenhuma concessão explícita (autoridade derivada, já
--      existente); nenhum grupo comum recebe a permissão nova
--      automaticamente.
--  10. Excluir matéria-prima referenciada por necessidade confirmada -
--      bloqueado por FK (nenhuma trava nova - já existia).
--
-- Fora de escopo deste arquivo (mesma limitação já documentada no
-- teste da RPC combinada): concorrência real com 2 conexões
-- simultâneas - este script é sequencial numa única sessão psql.

begin;

do $$
declare
  v_empresa_a uuid := gen_random_uuid();
  v_empresa_c uuid := gen_random_uuid();
  v_admin uuid := gen_random_uuid();
  v_admin_c uuid := gen_random_uuid();
  v_operador_sem_conferir uuid := gen_random_uuid();
  v_operador_so_confere uuid := gen_random_uuid();
  v_operador_so_granular uuid := gen_random_uuid();
  v_grupo_adm uuid;
  v_grupo_adm_c uuid;
  v_grupo_sem_conferir uuid := gen_random_uuid();
  v_grupo_so_confere uuid := gen_random_uuid();
  v_permissao_conferir_id uuid;
  v_produto uuid := gen_random_uuid();
  v_produto_c uuid := gen_random_uuid();
  v_produto_servico uuid := gen_random_uuid();
  v_mp_a uuid := gen_random_uuid();
  v_mp_b uuid := gen_random_uuid();
  v_mp_c uuid := gen_random_uuid();
  v_mp_legado uuid := gen_random_uuid();
  v_bom uuid := gen_random_uuid();
  v_bom_servico uuid := gen_random_uuid();
  v_bom_legado uuid := gen_random_uuid();
  v_projeto uuid := gen_random_uuid();
  v_projeto_c uuid := gen_random_uuid();
  v_of1 uuid := gen_random_uuid();
  v_of2 uuid := gen_random_uuid();
  v_of3 uuid := gen_random_uuid();
  v_of4 uuid := gen_random_uuid();
  v_of5 uuid := gen_random_uuid();
  v_of7 uuid := gen_random_uuid();
  v_of9a uuid := gen_random_uuid();
  v_of9b uuid := gen_random_uuid();
  v_of10 uuid := gen_random_uuid();
  v_of6 uuid := gen_random_uuid();
  v_of8 uuid := gen_random_uuid();
  v_of11 uuid := gen_random_uuid();
begin
  insert into auth.users (id, is_sso_user, is_anonymous) values
    (v_admin, false, false),
    (v_admin_c, false, false),
    (v_operador_sem_conferir, false, false),
    (v_operador_so_confere, false, false),
    (v_operador_so_granular, false, false);

  insert into public.empresas (id, nome, slug, codigo, created_by) values
    (v_empresa_a, 'Empresa Teste A (conferencia antes aprovacao, local)', 'empresa-teste-conferencia-a', 900401, v_admin),
    (v_empresa_c, 'Empresa Teste C (legado/interruptor dinamico, local)', 'empresa-teste-conferencia-c', 900402, v_admin_c);

  select id into v_grupo_adm from public.grupos_acesso where empresa_id = v_empresa_a and e_grupo_adm = true;
  select id into v_grupo_adm_c from public.grupos_acesso where empresa_id = v_empresa_c and e_grupo_adm = true;
  if v_grupo_adm is null or v_grupo_adm_c is null then
    raise exception 'PRÉ-CHECAGEM FALHOU: grupo ADM automático não foi criado para alguma das empresas sintéticas.';
  end if;

  insert into public.grupos_acesso (id, empresa_id, nome, e_grupo_adm, created_by) values
    (v_grupo_sem_conferir, v_empresa_a, 'Sem conferir materiais (teste)', false, v_admin),
    (v_grupo_so_confere, v_empresa_a, 'So confere materiais (teste)', false, v_admin);

  select id into v_permissao_conferir_id from public.permissoes where chave = 'pcp.conferir_materiais_of';
  if v_permissao_conferir_id is null then
    raise exception 'PRÉ-CHECAGEM FALHOU: chave pcp.conferir_materiais_of não existe no catálogo - a candidata não foi aplicada neste ambiente local.';
  end if;

  -- Só o grupo "so_confere" recebe a permissão nova - nenhuma concessão
  -- automática a nenhum outro grupo comum (ver PONTO 9 abaixo). Os dois
  -- usuários abaixo (so_confere e so_granular) compartilham este MESMO
  -- grupo/permissão - a diferença entre eles é só o papel funcional
  -- genérico 'pcp' (atribuído a um, nunca ao outro), para provar o
  -- PONTO 11 (visualização aditiva) isoladamente.
  insert into public.grupo_permissoes (grupo_id, empresa_id, permissao_id, created_by) values
    (v_grupo_so_confere, v_empresa_a, v_permissao_conferir_id, v_admin);

  insert into public.profiles (id, empresa_id, nome, nivel_acesso, ativo, grupo_id) values
    (v_admin, v_empresa_a, 'Admin PCP (teste)', 'admin', true, v_grupo_adm),
    (v_operador_sem_conferir, v_empresa_a, 'Operador sem conferir (teste)', 'operador', true, v_grupo_sem_conferir),
    (v_operador_so_confere, v_empresa_a, 'Operador so confere (teste)', 'operador', true, v_grupo_so_confere),
    (v_operador_so_granular, v_empresa_a, 'Operador so permissao granular, SEM papel generico (teste)', 'operador', true, v_grupo_so_confere);

  insert into public.usuarios (id, empresa_id, nome, email, nivel_acesso) values
    (v_admin, v_empresa_a, 'Admin PCP (teste)', 'admin.teste@conferencia.local', 'admin'),
    (v_operador_sem_conferir, v_empresa_a, 'Operador sem conferir (teste)', 'sem.conferir.teste@conferencia.local', 'operador'),
    (v_operador_so_confere, v_empresa_a, 'Operador so confere (teste)', 'so.confere.teste@conferencia.local', 'operador'),
    (v_operador_so_granular, v_empresa_a, 'Operador so permissao granular (teste)', 'so.granular.teste@conferencia.local', 'operador');

  -- Administrador PRÓPRIO da empresa C (legado) - nunca o mesmo id do
  -- admin de A: usuarios.id é PK (1 usuário pertence a só 1 empresa),
  -- reaproveitar o mesmo id faria o 2º insert ser ignorado por
  -- conflito e o admin de A nunca pertenceria de fato à empresa C.
  insert into public.profiles (id, empresa_id, nome, nivel_acesso, ativo, grupo_id) values
    (v_admin_c, v_empresa_c, 'Admin PCP C (teste)', 'admin', true, v_grupo_adm_c);
  insert into public.usuarios (id, empresa_id, nome, email, nivel_acesso) values
    (v_admin_c, v_empresa_c, 'Admin PCP C (teste)', 'admin.teste@legado.local', 'admin');

  -- Momento Y ligado para a empresa A desde o início - empresa C
  -- começa SEM nenhuma linha (= false, legado), ligada mais tarde só
  -- no bloco do PONTO 6.
  insert into public.configuracoes_empresa (empresa_id, chave, valor, ativo, created_by) values
    (v_empresa_a, 'pcp.ci_ce_momento_y.ativo', 'true'::jsonb, true, v_admin);

  insert into public.itens_industriais (id, empresa_id, codigo, descricao, unidade, tipo_item, created_by) values
    (v_produto, v_empresa_a, '900401-PROD-1', 'Produto teste conferencia', 'unidade', 'produto acabado', v_admin),
    (v_produto_servico, v_empresa_a, '900401-PROD-2', 'Produto teste servico (BOM vazio)', 'unidade', 'produto acabado', v_admin);

  insert into public.materias_primas (id, empresa_id, descricao, unidade, created_by) values
    (v_mp_a, v_empresa_a, 'Materia-prima A (BOM real)', 'kg', v_admin),
    (v_mp_b, v_empresa_a, 'Materia-prima B (adicionada fora da proposta)', 'kg', v_admin),
    (v_mp_c, v_empresa_a, 'Materia-prima C (consolidacao)', 'kg', v_admin);

  insert into public.boms (id, empresa_id, produto_id, created_by) values
    (v_bom, v_empresa_a, v_produto, v_admin),
    (v_bom_servico, v_empresa_a, v_produto_servico, v_admin);

  insert into public.bom_itens (bom_id, empresa_id, materia_prima_id, componente_tipo, quantidade, unidade, created_by) values
    (v_bom, v_empresa_a, v_mp_a, 'materia_prima', 2, 'kg', v_admin);
  -- v_bom_servico fica SEM NENHUM item - BOM vazio de propósito (PONTO 4).

  insert into public.projetos (id, empresa_id, numero_projeto, tipo_projeto, status, created_by, nome) values
    (v_projeto, v_empresa_a, '900401', 'fabricacao', 'em_analise', v_admin, 'Projeto teste conferencia');

  insert into public.ordens_fabricacao (id, empresa_id, projeto_id, produto_id, bom_id, numero_of, unidade, quantidade_planejada, created_by, estado_aprovacao, estado_execucao) values
    (v_of1, v_empresa_a, v_projeto, v_produto, v_bom, '900401-0001', 'unidade', 10, v_admin, 'aguardando_auditoria', 'planejada'),
    (v_of2, v_empresa_a, v_projeto, v_produto, v_bom, '900401-0002', 'unidade', 10, v_admin, 'aguardando_auditoria', 'planejada'),
    (v_of3, v_empresa_a, v_projeto, v_produto, v_bom, '900401-0003', 'unidade', 10, v_admin, 'aguardando_auditoria', 'planejada'),
    (v_of5, v_empresa_a, v_projeto, v_produto, v_bom, '900401-0005', 'unidade', 10, v_admin, 'aguardando_auditoria', 'planejada'),
    (v_of7, v_empresa_a, v_projeto, v_produto, v_bom, '900401-0007', 'unidade', 10, v_admin, 'aguardando_auditoria', 'planejada'),
    (v_of9a, v_empresa_a, v_projeto, v_produto, v_bom, '900401-0009', 'unidade', 10, v_admin, 'aguardando_auditoria', 'planejada'),
    (v_of9b, v_empresa_a, v_projeto, v_produto, v_bom, '900401-0010', 'unidade', 10, v_admin, 'aguardando_auditoria', 'planejada'),
    (v_of10, v_empresa_a, v_projeto, v_produto, v_bom, '900401-0011', 'unidade', 10, v_admin, 'aguardando_auditoria', 'planejada'),
    (v_of11, v_empresa_a, v_projeto, v_produto, v_bom, '900401-0012', 'unidade', 10, v_admin, 'aguardando_auditoria', 'planejada');

  insert into public.ordens_fabricacao (id, empresa_id, projeto_id, produto_id, bom_id, numero_of, unidade, quantidade_planejada, created_by, estado_aprovacao, estado_execucao) values
    (v_of4, v_empresa_a, v_projeto, v_produto_servico, v_bom_servico, '900401-0004', 'unidade', 10, v_admin, 'aguardando_auditoria', 'planejada');

  -- Empresa C (legado) - produto, BOM e materia-prima PRÓPRIOS,
  -- nenhum id compartilhado com a empresa A (isolamento real de
  -- tenant, nunca um atalho de "mesmo id, empresa_id diferente").
  insert into public.itens_industriais (id, empresa_id, codigo, descricao, unidade, tipo_item, created_by) values
    (v_produto_c, v_empresa_c, '900402-PROD-1', 'Produto teste legado C', 'unidade', 'produto acabado', v_admin_c);
  insert into public.materias_primas (id, empresa_id, descricao, unidade, created_by) values
    (v_mp_legado, v_empresa_c, 'Materia-prima legado C', 'kg', v_admin_c);
  insert into public.boms (id, empresa_id, produto_id, created_by) values
    (v_bom_legado, v_empresa_c, v_produto_c, v_admin_c);
  insert into public.bom_itens (bom_id, empresa_id, materia_prima_id, componente_tipo, quantidade, unidade, created_by) values
    (v_bom_legado, v_empresa_c, v_mp_legado, 'materia_prima', 1, 'kg', v_admin_c);
  insert into public.projetos (id, empresa_id, numero_projeto, tipo_projeto, status, created_by, nome) values
    (v_projeto_c, v_empresa_c, '900402', 'fabricacao', 'em_analise', v_admin_c, 'Projeto teste legado C');
  insert into public.ordens_fabricacao (id, empresa_id, projeto_id, produto_id, bom_id, numero_of, unidade, quantidade_planejada, created_by, estado_aprovacao, estado_execucao) values
    (v_of8, v_empresa_c, v_projeto_c, v_produto_c, v_bom_legado, '900402-0001', 'unidade', 10, v_admin_c, 'aguardando_auditoria', 'planejada'),
    (v_of6, v_empresa_c, v_projeto_c, v_produto_c, v_bom_legado, '900402-0002', 'unidade', 10, v_admin_c, 'aguardando_auditoria', 'planejada');

  perform set_config('teste.empresa_a', v_empresa_a::text, true);
  perform set_config('teste.empresa_c', v_empresa_c::text, true);
  perform set_config('teste.admin', v_admin::text, true);
  perform set_config('teste.admin_c', v_admin_c::text, true);
  perform set_config('teste.operador_sem_conferir', v_operador_sem_conferir::text, true);
  perform set_config('teste.operador_so_confere', v_operador_so_confere::text, true);
  perform set_config('teste.mp_a', v_mp_a::text, true);
  perform set_config('teste.mp_b', v_mp_b::text, true);
  perform set_config('teste.mp_c', v_mp_c::text, true);
  perform set_config('teste.bom', v_bom::text, true);
  perform set_config('teste.of1', v_of1::text, true);
  perform set_config('teste.of2', v_of2::text, true);
  perform set_config('teste.of3', v_of3::text, true);
  perform set_config('teste.of4', v_of4::text, true);
  perform set_config('teste.of5', v_of5::text, true);
  perform set_config('teste.of6', v_of6::text, true);
  perform set_config('teste.of7', v_of7::text, true);
  perform set_config('teste.of8', v_of8::text, true);
  perform set_config('teste.of9a', v_of9a::text, true);
  perform set_config('teste.of9b', v_of9b::text, true);
  perform set_config('teste.of10', v_of10::text, true);
  perform set_config('teste.of11', v_of11::text, true);
  perform set_config('teste.operador_so_granular', v_operador_so_granular::text, true);

  raise notice 'FIXTURES OK: empresa_a=%, empresa_c=%, admin=%, of1..of10 criadas.', v_empresa_a, v_empresa_c, v_admin;
end;
$$;

create function pg_temp.ler_of_teste(p_id uuid) returns public.ordens_fabricacao
  language sql security definer as $$ select * from public.ordens_fabricacao where id = p_id $$;

create function pg_temp.contar_necessidades_teste(p_of_id uuid, p_origem text default null) returns bigint
  language sql security definer as $$
    select count(*) from public.necessidades_of_material
    where of_id = p_of_id and (p_origem is null or origem_logica = p_origem)
  $$;

create function pg_temp.somar_necessidade_teste(p_of_id uuid, p_mp_id uuid) returns numeric
  language sql security definer as $$
    select coalesce(sum(quantidade_necessaria), 0) from public.necessidades_of_material
    where of_id = p_of_id and materia_prima_id = p_mp_id and ativo = true
  $$;

-- ---------------------------------------------------------------------
-- PONTO 1: confirmar sem nenhuma alteração.
-- ---------------------------------------------------------------------
do $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', current_setting('teste.admin'), 'role', 'authenticated')::text, true);
end;
$$;
set role authenticated;

-- DECISÃO DEFINITIVA (fechamento desta candidata): visualização e
-- confirmação exigem EXCLUSIVAMENTE pcp.conferir_materiais_of - o
-- papel funcional GENERICO 'pcp' nunca é aceito como alternativa
-- (nem para ver, nem para confirmar). Concede o papel genérico aqui
-- APENAS ao operador_sem_conferir, para provar no PONTO 9d que isso,
-- sozinho, NÃO basta para visualizar - operador_so_confere nunca
-- precisou do papel genérico (sua permissão granular já basta para
-- ver E confirmar, provado no PONTO 11). Inserida aqui (sessão
-- autenticada do admin) porque a trigger de validação desta tabela
-- exige auth.uid() + usuario_e_admin().
do $$
begin
  insert into public.usuarios_papeis_funcionais (empresa_id, usuario_id, papel_id, atribuido_por) values
    (current_setting('teste.empresa_a')::uuid, current_setting('teste.operador_sem_conferir')::uuid, (select id from public.papeis_funcionais where chave = 'pcp'), current_setting('teste.admin')::uuid);
end;
$$;

do $$
declare
  v_proposta jsonb;
  v_confirmados jsonb;
  v_resultado jsonb;
  v_aprov jsonb;
  v_of record;
begin
  select jsonb_agg(jsonb_build_object('materia_prima_id', materia_prima_id, 'quantidade_sugerida', quantidade_sugerida))
    into v_proposta
  from public.sugerir_proposta_momento_y(current_setting('teste.of1')::uuid);

  select jsonb_agg(jsonb_build_object('materia_prima_id', materia_prima_id, 'origem_fornecimento', 'empresa', 'quantidade_confirmada', quantidade_sugerida, 'quantidade_ci', 0))
    into v_confirmados
  from public.sugerir_proposta_momento_y(current_setting('teste.of1')::uuid);

  v_resultado := public.confirmar_necessidades_momento_y(current_setting('teste.of1')::uuid, v_proposta, v_confirmados);
  if v_resultado->>'resultado' <> 'confirmado' then
    raise exception 'PONTO 1 FALHOU: confirmacao sem alteracao deveria ter sucesso (veio %).', v_resultado;
  end if;

  v_aprov := public.aprovar_of(current_setting('teste.of1')::uuid, 'Teste conferencia sem alteracao');
  if v_aprov->>'resultado' <> 'aprovada' or (v_aprov->>'momento_y_confirmado')::boolean is not true then
    raise exception 'PONTO 1 FALHOU: aprovacao pos-confirmacao deveria devolver aprovada+momento_y_confirmado (veio %).', v_aprov;
  end if;

  if pg_temp.contar_necessidades_teste(current_setting('teste.of1')::uuid, 'bom_expansao') <> 0 then
    raise exception 'PONTO 1 FALHOU: nao deveria existir nenhuma necessidade bom_expansao (legado) para uma OF Momento Y.';
  end if;
  if pg_temp.contar_necessidades_teste(current_setting('teste.of1')::uuid, 'momento_y') <> 1 then
    raise exception 'PONTO 1 FALHOU: deveria existir exatamente 1 necessidade momento_y.';
  end if;

  raise notice 'PONTO 1 OK: confirmar sem alteracao + aprovar funcionou, sem gerar necessidade legada.';
end;
$$;

-- ---------------------------------------------------------------------
-- PONTO 2: corrigir quantidade + substituir + adicionar + consolidar.
-- ---------------------------------------------------------------------
do $$
declare
  v_proposta jsonb;
  v_confirmados jsonb;
  v_resultado jsonb;
  v_qtd_a numeric;
  v_qtd_c numeric;
begin
  select jsonb_agg(jsonb_build_object('materia_prima_id', materia_prima_id, 'quantidade_sugerida', quantidade_sugerida))
    into v_proposta
  from public.sugerir_proposta_momento_y(current_setting('teste.of2')::uuid);

  -- itens_confirmados: materia A com quantidade CORRIGIDA (18, nao 20),
  -- materia B ADICIONADA (nao estava na proposta), materia C em 2
  -- entradas DUPLICADAS (3 + 4 = 7, consolidacao). "Substituir" aqui e
  -- modelado como nao incluir a sugestao original e incluir outra em
  -- seu lugar - a RPC nunca exige que todo item da proposta apareca.
  v_confirmados := jsonb_build_array(
    jsonb_build_object('materia_prima_id', current_setting('teste.mp_a'), 'origem_fornecimento', 'empresa', 'quantidade_confirmada', 18, 'quantidade_ci', 0),
    jsonb_build_object('materia_prima_id', current_setting('teste.mp_b'), 'origem_fornecimento', 'empresa', 'quantidade_confirmada', 5, 'quantidade_ci', 0),
    jsonb_build_object('materia_prima_id', current_setting('teste.mp_c'), 'origem_fornecimento', 'empresa', 'quantidade_confirmada', 3, 'quantidade_ci', 0),
    jsonb_build_object('materia_prima_id', current_setting('teste.mp_c'), 'origem_fornecimento', 'empresa', 'quantidade_confirmada', 4, 'quantidade_ci', 0)
  );

  v_resultado := public.confirmar_necessidades_momento_y(current_setting('teste.of2')::uuid, v_proposta, v_confirmados);
  if v_resultado->>'resultado' <> 'confirmado' or (v_resultado->>'total_materiais')::int <> 3 then
    raise exception 'PONTO 2 FALHOU: deveria confirmar 3 materiais distintos (A corrigido, B adicionado, C consolidado) (veio %).', v_resultado;
  end if;

  v_qtd_a := pg_temp.somar_necessidade_teste(current_setting('teste.of2')::uuid, current_setting('teste.mp_a')::uuid);
  v_qtd_c := pg_temp.somar_necessidade_teste(current_setting('teste.of2')::uuid, current_setting('teste.mp_c')::uuid);
  if v_qtd_a <> 18 then
    raise exception 'PONTO 2 FALHOU: quantidade corrigida da materia A deveria ser 18 (veio %).', v_qtd_a;
  end if;
  if v_qtd_c <> 7 then
    raise exception 'PONTO 2 FALHOU: materia C deveria estar consolidada em 7 (3+4) (veio %).', v_qtd_c;
  end if;

  perform public.aprovar_of(current_setting('teste.of2')::uuid, null);

  raise notice 'PONTO 2 OK: correcao de quantidade + substituicao + adicao + consolidacao, tudo confirmado e aprovado corretamente.';
end;
$$;

-- ---------------------------------------------------------------------
-- PONTO 3: aprovar sem confirmar - bloqueado, sem escrita parcial.
-- ---------------------------------------------------------------------
do $$
declare
  v_of_antes record;
  v_of_depois record;
begin
  select * into v_of_antes from pg_temp.ler_of_teste(current_setting('teste.of3')::uuid);

  begin
    perform public.aprovar_of(current_setting('teste.of3')::uuid, null);
    raise exception 'PONTO 3 FALHOU: aprovar_of deveria ter bloqueado a OF sem conferencia.';
  exception
    when others then
      if sqlerrm like 'PONTO 3 FALHOU%' then raise; end if;
      if sqlerrm not ilike '%conferencia obrigatoria de materias-primas%' then
        raise exception 'PONTO 3 FALHOU: bloqueado, mas pelo motivo ERRADO (achou: %).', sqlerrm;
      end if;
  end;

  select * into v_of_depois from pg_temp.ler_of_teste(current_setting('teste.of3')::uuid);
  if v_of_depois.estado_aprovacao <> v_of_antes.estado_aprovacao or v_of_depois.estado_aprovacao_por is not null then
    raise exception 'PONTO 3 FALHOU: a OF nao deveria ter sido alterada (escrita parcial detectada).';
  end if;

  raise notice 'PONTO 3 OK: aprovacao sem conferencia bloqueada com mensagem compreensivel, nenhuma escrita parcial.';
end;
$$;

-- ---------------------------------------------------------------------
-- PONTO 4: OF sem materia-prima (BOM vazio) - confirma e aprova.
-- ---------------------------------------------------------------------
do $$
declare
  v_resultado jsonb;
  v_aprov jsonb;
begin
  v_resultado := public.confirmar_necessidades_momento_y(current_setting('teste.of4')::uuid, '[]'::jsonb, '[]'::jsonb);
  if v_resultado->>'resultado' <> 'confirmado' or (v_resultado->>'total_materiais')::int <> 0 then
    raise exception 'PONTO 4 FALHOU: confirmacao com BOM vazio deveria ter sucesso com 0 materiais (veio %).', v_resultado;
  end if;

  v_aprov := public.aprovar_of(current_setting('teste.of4')::uuid, null);
  if v_aprov->>'resultado' <> 'aprovada' then
    raise exception 'PONTO 4 FALHOU: aprovacao de OF de servico (sem material) deveria ter sucesso (veio %).', v_aprov;
  end if;

  raise notice 'PONTO 4 OK: OF sem materia-prima (Servico) confirma e aprova normalmente, com zero necessidades.';
end;
$$;

-- ---------------------------------------------------------------------
-- PONTO 7: BOM editado DEPOIS da confirmacao, ANTES da aprovacao - a
-- necessidade confirmada permanece intacta.
-- ---------------------------------------------------------------------
do $$
declare
  v_proposta jsonb;
  v_confirmados jsonb;
  v_qtd_confirmada numeric;
  v_qtd_depois_edicao numeric;
  v_aprov jsonb;
begin
  select jsonb_agg(jsonb_build_object('materia_prima_id', materia_prima_id, 'quantidade_sugerida', quantidade_sugerida))
    into v_proposta
  from public.sugerir_proposta_momento_y(current_setting('teste.of7')::uuid);

  select jsonb_agg(jsonb_build_object('materia_prima_id', materia_prima_id, 'origem_fornecimento', 'empresa', 'quantidade_confirmada', quantidade_sugerida, 'quantidade_ci', 0))
    into v_confirmados
  from public.sugerir_proposta_momento_y(current_setting('teste.of7')::uuid);

  perform public.confirmar_necessidades_momento_y(current_setting('teste.of7')::uuid, v_proposta, v_confirmados);
  v_qtd_confirmada := pg_temp.somar_necessidade_teste(current_setting('teste.of7')::uuid, current_setting('teste.mp_a')::uuid);

  -- Edita o BOM COMPARTILHADO diretamente (mesmo bom_id de OF1/OF2,
  -- ja aprovadas) - simula alteracao legitima de cadastro para OUTRAS
  -- OFs do mesmo produto, depois que OF7 ja confirmou.
  update public.bom_itens set quantidade = 999 where bom_id = current_setting('teste.bom')::uuid and materia_prima_id = current_setting('teste.mp_a')::uuid;

  v_qtd_depois_edicao := pg_temp.somar_necessidade_teste(current_setting('teste.of7')::uuid, current_setting('teste.mp_a')::uuid);
  if v_qtd_depois_edicao <> v_qtd_confirmada then
    raise exception 'PONTO 7 FALHOU: a necessidade confirmada da OF7 mudou depois da edicao do BOM (era %, ficou %) - nao deveria ter nenhuma dependencia viva do BOM.', v_qtd_confirmada, v_qtd_depois_edicao;
  end if;

  v_aprov := public.aprovar_of(current_setting('teste.of7')::uuid, null);
  if v_aprov->>'resultado' <> 'aprovada' then
    raise exception 'PONTO 7 FALHOU: aprovacao da OF7 deveria funcionar normalmente mesmo com o BOM alterado depois da confirmacao (veio %).', v_aprov;
  end if;

  raise notice 'PONTO 7 OK: necessidade confirmada da OF7 permaneceu intacta (%) apos edicao do BOM compartilhado - independencia confirmada, sem congelamento global.', v_qtd_confirmada;
end;
$$;

-- ---------------------------------------------------------------------
-- PONTO 9a: operador SEM pcp.conferir_materiais_of e rejeitado.
-- ---------------------------------------------------------------------
do $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', current_setting('teste.operador_sem_conferir'), 'role', 'authenticated')::text, true);
end;
$$;

do $$
begin
  begin
    perform public.confirmar_necessidades_momento_y(current_setting('teste.of9a')::uuid, '[]'::jsonb, '[]'::jsonb);
    raise exception 'PONTO 9a FALHOU: operador sem a permissao conseguiu confirmar materiais.';
  exception
    when others then
      if sqlerrm like 'PONTO 9a FALHOU%' then raise; end if;
      if sqlerrm not ilike '%sem permissao para conferir materiais%' then
        raise exception 'PONTO 9a FALHOU: rejeitado, mas pelo motivo ERRADO (achou: %).', sqlerrm;
      end if;
  end;
  raise notice 'PONTO 9a OK: operador sem pcp.conferir_materiais_of rejeitado na confirmacao.';
end;
$$;

-- ---------------------------------------------------------------------
-- PONTO 9d: o MESMO operador agora tem o papel funcional GENERICO
-- 'pcp' (concedido na fixture acima) mas continua SEM a permissao
-- granular - decisao definitiva do usuario: o papel generico nunca e
-- aceito como alternativa, nem para visualizar. Prova que
-- sugerir_proposta_momento_y exige EXCLUSIVAMENTE admin ou a
-- permissao granular.
-- ---------------------------------------------------------------------
do $$
begin
  begin
    perform public.sugerir_proposta_momento_y(current_setting('teste.of9a')::uuid);
    raise exception 'PONTO 9d FALHOU: operador com SO o papel generico pcp conseguiu ver a proposta.';
  exception
    when others then
      if sqlerrm like 'PONTO 9d FALHOU%' then raise; end if;
      if sqlerrm not ilike '%exige administrador ou a permissao pcp.conferir_materiais_of%' then
        raise exception 'PONTO 9d FALHOU: rejeitado, mas pelo motivo ERRADO (achou: %).', sqlerrm;
      end if;
  end;
  raise notice 'PONTO 9d OK: papel funcional generico pcp, por si so, NAO basta para visualizar a proposta - exige exclusivamente admin ou pcp.conferir_materiais_of.';
end;
$$;

-- ---------------------------------------------------------------------
-- PONTO 9b: operador COM pcp.conferir_materiais_of (mas SEM
-- pcp.aprovar_of) confirma, mas nao aprova.
-- ---------------------------------------------------------------------
do $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', current_setting('teste.operador_so_confere'), 'role', 'authenticated')::text, true);
end;
$$;

do $$
declare
  v_proposta jsonb;
  v_resultado jsonb;
begin
  select jsonb_agg(jsonb_build_object('materia_prima_id', materia_prima_id, 'quantidade_sugerida', quantidade_sugerida))
    into v_proposta
  from public.sugerir_proposta_momento_y(current_setting('teste.of9b')::uuid);

  v_resultado := public.confirmar_necessidades_momento_y(current_setting('teste.of9b')::uuid, v_proposta, '[]'::jsonb);
  if v_resultado->>'resultado' <> 'confirmado' then
    raise exception 'PONTO 9b FALHOU: operador com pcp.conferir_materiais_of deveria conseguir confirmar (veio %).', v_resultado;
  end if;

  begin
    perform public.aprovar_of(current_setting('teste.of9b')::uuid, null);
    raise exception 'PONTO 9b FALHOU: operador sem pcp.aprovar_of conseguiu aprovar.';
  exception
    when others then
      if sqlerrm like 'PONTO 9b FALHOU%' then raise; end if;
      if sqlerrm not ilike '%permissao para aprovar%' then
        raise exception 'PONTO 9b FALHOU: aprovacao rejeitada, mas pelo motivo ERRADO (achou: %).', sqlerrm;
      end if;
  end;
  raise notice 'PONTO 9b OK: permissao de conferir e permissao de aprovar sao independentes - confirmar nao implica aprovar.';
end;
$$;

reset role;

-- ---------------------------------------------------------------------
-- PONTO 9c: administrador continua funcionando sem nenhuma concessao
-- explicita (autoridade derivada, ja existente - nenhuma mudanca).
-- ---------------------------------------------------------------------
do $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', current_setting('teste.admin'), 'role', 'authenticated')::text, true);
end;
$$;
set role authenticated;

do $$
declare
  v_proposta jsonb;
  v_resultado jsonb;
begin
  select jsonb_agg(jsonb_build_object('materia_prima_id', materia_prima_id, 'quantidade_sugerida', quantidade_sugerida))
    into v_proposta
  from public.sugerir_proposta_momento_y(current_setting('teste.of10')::uuid);

  v_resultado := public.confirmar_necessidades_momento_y(current_setting('teste.of10')::uuid, v_proposta, '[]'::jsonb);
  if v_resultado->>'resultado' <> 'confirmado' then
    raise exception 'PONTO 9c FALHOU: administrador (grupo ADM) deveria conseguir confirmar sem nenhuma concessao explicita (veio %).', v_resultado;
  end if;
  raise notice 'PONTO 9c OK: administrador continua confirmando por autoridade derivada, sem nenhuma permissao concedida manualmente.';
end;
$$;

-- ---------------------------------------------------------------------
-- PONTO 11: correcao da lacuna de visualizacao (ACHADO da rodada
-- anterior) - usuario com SOMENTE pcp.conferir_materiais_of, SEM o
-- papel funcional generico 'pcp' e SEM admin, agora consegue VER a
-- proposta (sugerir_proposta_momento_y) e CONFIRMAR, de ponta a ponta -
-- prova que a checagem aditiva (OR) realmente resolveu o problema.
-- ---------------------------------------------------------------------
do $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', current_setting('teste.operador_so_granular'), 'role', 'authenticated')::text, true);
end;
$$;

do $$
declare
  v_proposta jsonb;
  v_resultado jsonb;
begin
  select jsonb_agg(jsonb_build_object('materia_prima_id', materia_prima_id, 'quantidade_sugerida', quantidade_sugerida))
    into v_proposta
  from public.sugerir_proposta_momento_y(current_setting('teste.of11')::uuid);

  if v_proposta is null or jsonb_array_length(v_proposta) <> 1 then
    raise exception 'PONTO 11 FALHOU: usuario com so a permissao granular deveria conseguir VER a proposta (veio %).', v_proposta;
  end if;

  v_resultado := public.confirmar_necessidades_momento_y(current_setting('teste.of11')::uuid, v_proposta, '[]'::jsonb);
  if v_resultado->>'resultado' <> 'confirmado' then
    raise exception 'PONTO 11 FALHOU: usuario com so a permissao granular deveria conseguir confirmar (veio %).', v_resultado;
  end if;

  raise notice 'PONTO 11 OK: usuario com SOMENTE pcp.conferir_materiais_of (sem papel generico, sem admin) ve a proposta e confirma de ponta a ponta - lacuna de visualizacao corrigida.';
end;
$$;

-- Restaura a identidade do admin (role já é authenticated desde o
-- PONTO 9c) - o PONTO 5 abaixo continua exatamente como antes desta
-- adição, sem nenhuma mudança de sessão própria.
do $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', current_setting('teste.admin'), 'role', 'authenticated')::text, true);
end;
$$;

-- ---------------------------------------------------------------------
-- PONTO 5: interruptor desligado DEPOIS da confirmacao, ANTES da
-- aprovacao - aprova pelo fato ja confirmado, sem duplicar.
-- ---------------------------------------------------------------------
do $$
declare
  v_proposta jsonb;
  v_confirmados jsonb;
  v_aprov jsonb;
begin
  select jsonb_agg(jsonb_build_object('materia_prima_id', materia_prima_id, 'quantidade_sugerida', quantidade_sugerida))
    into v_proposta
  from public.sugerir_proposta_momento_y(current_setting('teste.of5')::uuid);

  select jsonb_agg(jsonb_build_object('materia_prima_id', materia_prima_id, 'origem_fornecimento', 'empresa', 'quantidade_confirmada', quantidade_sugerida, 'quantidade_ci', 0))
    into v_confirmados
  from public.sugerir_proposta_momento_y(current_setting('teste.of5')::uuid);

  perform public.confirmar_necessidades_momento_y(current_setting('teste.of5')::uuid, v_proposta, v_confirmados);

  -- Desliga o interruptor da empresa A DEPOIS da confirmacao (ultimo
  -- uso do interruptor ON em A neste arquivo - os pontos restantes nao
  -- dependem mais dele).
  update public.configuracoes_empresa set valor = 'false'::jsonb
    where empresa_id = current_setting('teste.empresa_a')::uuid and chave = 'pcp.ci_ce_momento_y.ativo';

  v_aprov := public.aprovar_of(current_setting('teste.of5')::uuid, null);
  if v_aprov->>'resultado' <> 'aprovada' or (v_aprov->>'momento_y_confirmado')::boolean is not true then
    raise exception 'PONTO 5 FALHOU: aprovacao deveria seguir pelo fato ja confirmado, mesmo com o interruptor desligado depois (veio %).', v_aprov;
  end if;

  if pg_temp.contar_necessidades_teste(current_setting('teste.of5')::uuid, 'bom_expansao') <> 0 then
    raise exception 'PONTO 5 FALHOU: nao deveria ter gerado uma SEGUNDA necessidade (bom_expansao) - duplicacao real detectada.';
  end if;
  if pg_temp.contar_necessidades_teste(current_setting('teste.of5')::uuid, 'momento_y') <> 1 then
    raise exception 'PONTO 5 FALHOU: deveria continuar existindo exatamente 1 necessidade momento_y (a original da confirmacao).';
  end if;

  raise notice 'PONTO 5 OK: desligar o interruptor entre a confirmacao e a aprovacao nao duplicou necessidade nem bloqueou a OF.';
end;
$$;

reset role;

-- ---------------------------------------------------------------------
-- PONTO 10: excluir materia-prima referenciada por necessidade
-- confirmada - bloqueado por FK (nenhuma trava nova).
-- ---------------------------------------------------------------------
do $$
begin
  begin
    delete from public.materias_primas where id = current_setting('teste.mp_a')::uuid;
    raise exception 'PONTO 10 FALHOU: deveria ter sido bloqueado por violacao de FK.';
  exception
    when others then
      if sqlerrm like 'PONTO 10 FALHOU%' then raise; end if;
      if sqlstate <> '23503' then
        raise exception 'PONTO 10 FALHOU: bloqueado, mas com sqlstate errado (esperava 23503 - FK, achou %: %).', sqlstate, sqlerrm;
      end if;
  end;
  raise notice 'PONTO 10 OK: exclusao de materia-prima referenciada por necessidade confirmada bloqueada por FK existente.';
end;
$$;

-- ---------------------------------------------------------------------
-- PONTO 8: regressao legado - empresa C (interruptor AUSENTE = false)
-- aprova exatamente como antes.
-- ---------------------------------------------------------------------
do $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', current_setting('teste.admin_c'), 'role', 'authenticated')::text, true);
end;
$$;
set role authenticated;

do $$
declare
  v_aprov jsonb;
begin
  v_aprov := public.aprovar_of(current_setting('teste.of8')::uuid, 'Teste regressao legado');
  if v_aprov->>'resultado' <> 'aprovada' or v_aprov ? 'momento_y_confirmado' then
    raise exception 'PONTO 8 FALHOU: OF legado deveria aprovar pelo caminho de sempre, sem a chave momento_y_confirmado (veio %).', v_aprov;
  end if;
  if pg_temp.contar_necessidades_teste(current_setting('teste.of8')::uuid, 'bom_expansao') <> 1 then
    raise exception 'PONTO 8 FALHOU: deveria ter gerado exatamente 1 necessidade bom_expansao (comportamento legado inalterado).';
  end if;
  raise notice 'PONTO 8 OK: empresa sem Momento Y aprova exatamente como antes (gerar_necessidades_de_of, origem bom_expansao).';
end;
$$;

-- ---------------------------------------------------------------------
-- PONTO 6: interruptor ligado DEPOIS de a OF existir sem confirmacao -
-- aprovacao passa a exigir conferencia a partir desse instante.
-- ---------------------------------------------------------------------
do $$
declare
  v_of_antes record;
  v_of_depois record;
begin
  select * into v_of_antes from pg_temp.ler_of_teste(current_setting('teste.of6')::uuid);

  insert into public.configuracoes_empresa (empresa_id, chave, valor, ativo, created_by) values
    (current_setting('teste.empresa_c')::uuid, 'pcp.ci_ce_momento_y.ativo', 'true'::jsonb, true, current_setting('teste.admin_c')::uuid);

  begin
    perform public.aprovar_of(current_setting('teste.of6')::uuid, null);
    raise exception 'PONTO 6 FALHOU: OF criada antes do interruptor ligar deveria MESMO ASSIM exigir conferencia a partir de agora.';
  exception
    when others then
      if sqlerrm like 'PONTO 6 FALHOU%' then raise; end if;
      if sqlerrm not ilike '%conferencia obrigatoria de materias-primas%' then
        raise exception 'PONTO 6 FALHOU: bloqueado, mas pelo motivo ERRADO (achou: %).', sqlerrm;
      end if;
  end;

  select * into v_of_depois from pg_temp.ler_of_teste(current_setting('teste.of6')::uuid);
  if v_of_depois.estado_aprovacao <> v_of_antes.estado_aprovacao then
    raise exception 'PONTO 6 FALHOU: a OF nao deveria ter sido alterada.';
  end if;

  raise notice 'PONTO 6 OK: ligar o interruptor depois da OF existir passou a exigir conferencia a partir de agora, sem nenhum backfill.';
end;
$$;

reset role;

-- ROLLBACK obrigatório - nenhuma linha/fixture sintética fica gravada.
rollback;
