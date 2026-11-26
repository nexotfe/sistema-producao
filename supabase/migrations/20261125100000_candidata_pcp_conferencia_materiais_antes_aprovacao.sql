-- NEXOTFE-PCP — Conferência de matérias-primas (Momento Y) OBRIGATÓRIA
-- ANTES da aprovação da OF, quando o interruptor por empresa estiver
-- ligado.
--
-- *** MIGRATION CANDIDATA — ARTEFATO DE DESENVOLVIMENTO ***
-- NÃO aplicada contra o banco remoto/produção até autorização expressa
-- e separada (CLAUDE.md Regra 9). Autorizada exclusivamente para
-- preparação de código e testes em ambiente sandbox LOCAL descartável
-- (`supabase db reset`). Ver supabase/tests/pcp_conferencia_materiais_antes_aprovacao_teste.sql.
--
-- Decisão de negócio (aprovada pelo usuário, nenhuma decidida aqui):
--   1. A conferência de matérias-primas é obrigatória antes da
--      aprovação da OF, só para empresas com Momento Y habilitado.
--   2. Confirmar sem alterar nenhum material é permitido.
--   3. Corrigir/substituir/adicionar/consolidar materiais continua
--      permitido antes da confirmação oficial (nenhuma mudança nessa
--      lógica, que já existe em confirmar_necessidades_momento_y).
--   4. O BOM original (boms/bom_itens) nunca é escrito aqui — só lido.
--   5. NÃO implementa congelamento global de BOM — investigação prévia
--      (somente leitura) confirmou que necessidades_of_material já é
--      um snapshot imutável, sem FK para bom_itens: a confirmação de
--      uma OF já é, por construção, independente de qualquer alteração
--      posterior no BOM compartilhado por outras OFs do mesmo produto.
--      Nenhum mecanismo de versionamento novo foi introduzido.
--   6. Nova permissão granular pcp.conferir_materiais_of — cadastrada
--      no catálogo SEM nenhuma concessão a grupo (nenhuma linha em
--      grupo_permissoes), mesmo padrão já usado para pcp.aprovar_of /
--      pcp.criar_operacao_of etc. O Grupo ADM continua reconhecendo
--      qualquer chave do catálogo por autoridade derivada
--      (usuario_tem_permissao, já existente, inalterada) — nenhum
--      usuário comum ganha acesso automaticamente.
--
-- Risco real encontrado na investigação prévia (ponto B) e corrigido
-- aqui: confirmar_necessidades_momento_y grava origem_logica='momento_y',
-- enquanto gerar_necessidades_de_of (caminho legado) só verifica
-- duplicidade contra origem_logica='bom_expansao'. Se aprovar_of
-- decidisse o caminho pelo interruptor LIDO NA HORA, desligar o
-- interruptor entre a conferência e a aprovação faria o caminho legado
-- gerar um SEGUNDO conjunto de necessidades para a mesma OF (duplicação
-- real, não hipotética). Corrigido decidindo SEMPRE primeiro pelo fato
-- imutável da própria OF (necessidades_confirmadas_em is not null) e só
-- depois, se ainda não confirmada, consultando o interruptor atual —
-- nunca o contrário. Isso também resolve, pela mesma construção, o
-- caso do interruptor ser LIGADO depois de a OF já existir
-- aguardando_auditoria sem confirmação: a aprovação passa a exigir a
-- conferência a partir desse instante, sem backfill e sem bloquear
-- nenhuma OF já aprovada anteriormente (idempotência de aprovar_of já
-- cobre OF já aprovada, nesta migration inalterada).
--
-- Três funções tocadas, cada uma com a MENOR alteração possível em
-- relação à versão candidata anterior (nenhuma outra linha mudou):
--
--   A. calcular_proposta_bom_of — gate de estado relaxado de
--      "só 'aprovada'" para "'aguardando_auditoria' OU 'aprovada'"
--      (permite ao PCP ver a proposta ANTES da aprovação; continua
--      funcionando para o caso pós-aprovação legado/transição).
--
--   B. confirmar_necessidades_momento_y — duas mudanças:
--      B1. mesmo relaxamento de gate de estado do item A.
--      B2. checagem de permissão trocada de
--          usuario_e_admin() OR usuario_tem_papel_funcional('pcp')
--          para usuario_tem_permissao(auth.uid(), 'pcp.conferir_materiais_of')
--          — mesmo padrão seguro já usado por aprovar_of (chamada
--          interna, dentro de função security definer, nunca aceita
--          p_usuario_id de fora). Nenhuma outra linha da função mudou
--          — toda a lógica de consolidação, CI/CE, reserva, requisição,
--          Investigação A e o marcador atômico de confirmação única
--          permanecem byte-a-byte idênticos.
--
--   C. aprovar_of — nova decisão de branch ANTES do UPDATE de
--      aprovação (nunca aprova parcialmente):
--        1. necessidades_confirmadas_em IS NOT NULL -> aprova sem
--           chamar gerar_necessidades_de_of (Momento Y já cumprido,
--           inclusive se confirmado antes OU depois de uma aprovação
--           anterior nesta mesma OF — mesmo UPDATE condicional de
--           sempre decide a idempotência).
--        2. senão, se momento_y_ativo_para_empresa(empresa) -> BLOQUEIA
--           com uma mensagem distinta e compreensível (conferencia
--           obrigatoria pendente) — nenhuma escrita ocorre.
--        3. senão -> caminho legado de hoje, inalterado (chama
--           gerar_necessidades_de_of + decidir_ci_ce_de_of).
--      A checagem de permissão pcp.aprovar_of (já granular, da
--      candidata anterior) e todo o resto da função (idempotência,
--      locks, UPDATE) permanecem inalterados.
--
-- Fora do escopo desta migration (decisão explícita do usuário):
--   - aprovar_e_liberar_of e liberar_of NÃO são alteradas — a RPC
--     combinada já propaga qualquer exceção de aprovar_of sem
--     reescrever a mensagem; o teste de sandbox confirma que o novo
--     motivo "conferencia obrigatoria" atravessa sem exigir mudança
--     nessas duas funções.
--   - sugerir_proposta_momento_y (fachada de leitura) — ACHADO REAL em
--     sandbox (não hipotético): um usuário com SÓ a permissão granular
--     nova (pcp.conferir_materiais_of), sem o papel funcional genérico
--     'pcp' nem admin, conseguia CONFIRMAR materiais mas não conseguia
--     nem VER a proposta antes disso — ficava sem conseguir usar a
--     tela. Corrigido (seção D abaixo) com a checagem EXCLUSIVA
--     (admin OU pcp.conferir_materiais_of) desde o início desta
--     candidata - decisão definitiva do usuário, confirmada após
--     auditoria em sandbox: visualização e confirmação sob a MESMA
--     permissão granular, nunca o papel genérico 'pcp', mesmo critério
--     já usado por aprovar_of (autorização por ação via Grupo de
--     Acesso, decisão GLOBAL do NEXOTFE).

-- =====================================================================
-- 0. Catálogo de permissões — nenhuma concessão automática a nenhum
--    grupo (nenhuma linha em grupo_permissoes criada aqui).
-- =====================================================================
insert into public.permissoes (chave, recurso, acao, categoria, nome, descricao) values
  ('pcp.conferir_materiais_of', 'pcp', 'conferir_materiais_of', 'sensivel',
   'Conferir Matérias-Primas da OF (Momento Y)',
   'Permite confirmar oficialmente (com ou sem alterações) as matérias-primas de uma OF antes da aprovação, quando o Momento Y estiver habilitado para a empresa.')
on conflict (chave) do nothing;

-- =====================================================================
-- A. calcular_proposta_bom_of — gate de estado relaxado.
-- =====================================================================
create or replace function public.calcular_proposta_bom_of(p_of_id uuid, p_empresa_id uuid)
returns table(
  materia_prima_id uuid,
  quantidade_sugerida numeric,
  unidade text,
  descricao text,
  especificacao text
)
language plpgsql
security definer
set search_path = 'public'
as $function$
declare
  v_of record;
begin
  select produto_id, quantidade_planejada, bom_id, estado_aprovacao
    into v_of
  from public.ordens_fabricacao
  where id = p_of_id and empresa_id = p_empresa_id;

  if not found then
    raise exception 'calcular_proposta_bom_of: OF % nao encontrada na empresa %.', p_of_id, p_empresa_id;
  end if;

  -- RELAXADO (antes: só 'aprovada') — o PCP agora precisa ver a
  -- proposta ANTES da aprovação, para poder confirmar previamente.
  if v_of.estado_aprovacao not in ('aguardando_auditoria', 'aprovada') then
    raise exception 'calcular_proposta_bom_of: OF % nao esta aguardando auditoria nem aprovada.', p_of_id;
  end if;

  if v_of.bom_id is null then
    raise exception 'calcular_proposta_bom_of: OF % nao tem BOM resolvido.', p_of_id;
  end if;

  return query
    select
      expandido.materia_prima_id,
      sum(expandido.quantidade) as quantidade_sugerida,
      mp.unidade,
      mp.descricao,
      mp.material_especificacao as especificacao
    from public.expandir_bom_recursivo(v_of.bom_id, p_empresa_id, v_of.quantidade_planejada, 0) as expandido
    join public.materias_primas mp
      on mp.id = expandido.materia_prima_id and mp.empresa_id = p_empresa_id
    group by expandido.materia_prima_id, mp.unidade, mp.descricao, mp.material_especificacao
    order by mp.descricao;
end;
$function$;

comment on function public.calcular_proposta_bom_of(uuid, uuid) is
  'Momento Y (conferencia-antes-da-aprovacao): núcleo puro de cálculo da proposta, sem dependência de auth.uid()/empresa_atual_id() - recebe p_empresa_id já resolvido e validado pelo chamador. INTERNA, sem EXECUTE para nenhum papel de cliente. Aceita OF aguardando_auditoria OU aprovada (relaxado para permitir conferência antes da aprovação) - compartilhada por sugerir_proposta_momento_y e confirmar_necessidades_momento_y.';

revoke all on function public.calcular_proposta_bom_of(uuid, uuid) from public, anon, authenticated, service_role;

-- =====================================================================
-- B. confirmar_necessidades_momento_y — gate de estado relaxado +
--    permissão granular. Todo o resto é idêntico à candidata anterior
--    (20261104120000, revisão 4).
-- =====================================================================
create or replace function public.confirmar_necessidades_momento_y(
  p_of_id uuid,
  p_proposta_original jsonb,
  p_itens_confirmados jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = 'public'
as $function$
declare
  v_uid uuid;
  v_empresa_id uuid;
  v_of record;
  v_rows integer;
  v_fresco record;
  v_qtd_original numeric;
  v_qtd_count_original integer;
  v_qtd_count_fresco integer;
  v_item record;
  v_unidade_mp text;
  v_necessidade_id uuid;
  v_saldo_livre numeric;
  v_quantidade_ce numeric;
  v_requisicao_id uuid;
  v_total_itens integer := 0;
  v_total_ci integer := 0;
  v_total_ce integer := 0;
begin
  v_uid := auth.uid();
  if v_uid is null then
    raise exception 'confirmar_necessidades_momento_y: sessao invalida.';
  end if;

  v_empresa_id := public.empresa_atual_id();
  if v_empresa_id is null then
    raise exception 'confirmar_necessidades_momento_y: empresa atual nao encontrada.';
  end if;

  -- TROCADO (antes: usuario_e_admin() OR usuario_tem_papel_funcional('pcp'))
  -- — permissão granular, mesmo padrão seguro já usado por aprovar_of:
  -- chamada interna, dentro desta função security definer, nunca aceita
  -- identidade vinda de fora. Nenhuma concessão automática a grupo
  -- comum (ver catálogo acima) — só o Grupo ADM reconhece a chave por
  -- autoridade derivada, até que a administração decida delegar.
  if not coalesce(public.usuario_tem_permissao(v_uid, 'pcp.conferir_materiais_of'), false) then
    raise exception 'confirmar_necessidades_momento_y: usuario sem permissao para conferir materiais da OF.';
  end if;

  perform 1 from public.ordens_fabricacao where id = p_of_id and empresa_id = v_empresa_id;
  if not found then
    raise exception 'confirmar_necessidades_momento_y: OF nao encontrada.';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('of-transicao:' || p_of_id::text, 0));

  select * into v_of
  from public.ordens_fabricacao
  where id = p_of_id and empresa_id = v_empresa_id;

  if not found then
    raise exception 'confirmar_necessidades_momento_y: OF % nao encontrada na empresa %.', p_of_id, v_empresa_id;
  end if;

  if v_of.estado_execucao in ('cancelada', 'concluida', 'desdobrada') then
    raise exception 'confirmar_necessidades_momento_y: OF % esta em estado final (%) - nao e possivel confirmar necessidades.', p_of_id, v_of.estado_execucao;
  end if;

  -- RELAXADO (antes: só 'aprovada') — a conferência agora é feita,
  -- via de regra, ANTES da aprovação; mantém 'aprovada' aceita também,
  -- para não quebrar nenhuma OF que já estivesse no regime antigo
  -- (confirmação pós-aprovação, nenhuma existe em produção hoje, mas o
  -- contrato da função não deve presumir isso).
  if v_of.estado_aprovacao not in ('aguardando_auditoria', 'aprovada') then
    raise exception 'confirmar_necessidades_momento_y: OF % nao esta aguardando auditoria nem aprovada.', p_of_id;
  end if;

  -- ETAPA 63B (20261107140000, preservada byte-a-byte) — sem isto, a
  -- confirmação real nunca dependeria do interruptor, só a Server
  -- Action - contornável chamando a RPC diretamente.
  if not public.momento_y_ativo_para_empresa(v_empresa_id) then
    raise exception 'confirmar_necessidades_momento_y: confirmacao de materias-primas via Momento Y nao esta habilitada para esta empresa.';
  end if;

  if v_of.necessidades_confirmadas_em is not null then
    raise exception 'confirmar_necessidades_momento_y: OF % ja teve o Momento Y confirmado em % por %.', p_of_id, v_of.necessidades_confirmadas_em, v_of.necessidades_confirmadas_por;
  end if;

  select count(*) into v_qtd_count_original from jsonb_array_elements(p_proposta_original);

  v_qtd_count_fresco := 0;
  for v_fresco in select * from public.calcular_proposta_bom_of(p_of_id, v_empresa_id)
  loop
    v_qtd_count_fresco := v_qtd_count_fresco + 1;

    select (item->>'quantidade_sugerida')::numeric into v_qtd_original
    from jsonb_array_elements(p_proposta_original) as item
    where (item->>'materia_prima_id')::uuid = v_fresco.materia_prima_id;

    if v_qtd_original is null or v_qtd_original is distinct from v_fresco.quantidade_sugerida then
      raise exception 'confirmar_necessidades_momento_y: a proposta de materiais mudou desde a abertura da tela (material %, sugestao atual %) - releia a proposta antes de confirmar.', v_fresco.materia_prima_id, v_fresco.quantidade_sugerida;
    end if;
  end loop;

  if v_qtd_count_original <> v_qtd_count_fresco then
    raise exception 'confirmar_necessidades_momento_y: a proposta de materiais mudou desde a abertura da tela (quantidade de itens difere: original=%, atual=%) - releia a proposta antes de confirmar.', v_qtd_count_original, v_qtd_count_fresco;
  end if;

  for v_item in
    select
      x.materia_prima_id,
      x.origem_fornecimento,
      sum(x.quantidade_confirmada) as quantidade_confirmada,
      sum(coalesce(x.quantidade_ci, 0)) as quantidade_ci,
      max(trim(coalesce(x.observacao_tecnica, ''))) as observacao_tecnica,
      count(distinct trim(coalesce(x.observacao_tecnica, ''))) as qtd_observacoes_distintas
    from jsonb_to_recordset(p_itens_confirmados) as x(
      materia_prima_id uuid,
      origem_fornecimento text,
      quantidade_confirmada numeric,
      quantidade_ci numeric,
      observacao_tecnica text
    )
    group by x.materia_prima_id, x.origem_fornecimento
  loop
    if v_item.qtd_observacoes_distintas > 1 then
      raise exception 'confirmar_necessidades_momento_y: observacoes tecnicas divergentes para o material % (origem %) - revise e unifique antes de confirmar.', v_item.materia_prima_id, v_item.origem_fornecimento;
    end if;

    if v_item.quantidade_confirmada is null or v_item.quantidade_confirmada <= 0 then
      raise exception 'confirmar_necessidades_momento_y: quantidade confirmada invalida para o material %.', v_item.materia_prima_id;
    end if;

    if coalesce(v_item.origem_fornecimento, 'empresa') not in ('empresa', 'cliente') then
      raise exception 'confirmar_necessidades_momento_y: origem_fornecimento invalida (%) para o material % - use ''empresa'' ou ''cliente''.', v_item.origem_fornecimento, v_item.materia_prima_id;
    end if;
    v_item.origem_fornecimento := coalesce(v_item.origem_fornecimento, 'empresa');

    if v_item.origem_fornecimento = 'cliente' and coalesce(v_item.quantidade_ci, 0) <> 0 then
      raise exception 'confirmar_necessidades_momento_y: material % tem origem_fornecimento=''cliente'' mas quantidade_ci=% - material fornecido pelo cliente nao pode ter reserva CI propria, corrija o formulario antes de confirmar.', v_item.materia_prima_id, v_item.quantidade_ci;
    end if;
    v_item.quantidade_ci := coalesce(v_item.quantidade_ci, 0);

    if v_item.quantidade_ci < 0 or v_item.quantidade_ci > v_item.quantidade_confirmada then
      raise exception 'confirmar_necessidades_momento_y: quantidade CI invalida para o material % (CI=%, confirmado=%) - CI nao pode exceder a quantidade confirmada.', v_item.materia_prima_id, v_item.quantidade_ci, v_item.quantidade_confirmada;
    end if;

    select unidade into v_unidade_mp
    from public.materias_primas
    where id = v_item.materia_prima_id and empresa_id = v_empresa_id;

    if v_unidade_mp is null then
      raise exception 'confirmar_necessidades_momento_y: materia-prima % nao encontrada na empresa %.', v_item.materia_prima_id, v_empresa_id;
    end if;

    insert into public.necessidades_of_material (
      empresa_id, of_id, materia_prima_id, origem_logica, versao,
      versao_anterior_id, quantidade_necessaria, observacao_tecnica, origem_fornecimento, created_by
    ) values (
      v_empresa_id, p_of_id, v_item.materia_prima_id, 'momento_y', 1,
      null, v_item.quantidade_confirmada, v_item.observacao_tecnica, v_item.origem_fornecimento, v_uid
    )
    returning id into v_necessidade_id;

    v_total_itens := v_total_itens + 1;

    if v_item.quantidade_ci > 0 then
      select saldo_livre into v_saldo_livre
      from public.estoque_saldos
      where empresa_id = v_empresa_id and materia_prima_id = v_item.materia_prima_id and local_estoque = 'principal'
      for update;

      v_saldo_livre := coalesce(v_saldo_livre, 0);

      if v_saldo_livre < v_item.quantidade_ci then
        raise exception 'confirmar_necessidades_momento_y: saldo livre insuficiente para a reserva CI do material % (livre=%, confirmado=%).', v_item.materia_prima_id, v_saldo_livre, v_item.quantidade_ci;
      end if;

      update public.estoque_saldos
        set saldo_reservado = saldo_reservado + v_item.quantidade_ci
        where empresa_id = v_empresa_id and materia_prima_id = v_item.materia_prima_id and local_estoque = 'principal';

      insert into public.estoque_movimentacoes (
        empresa_id, materia_prima_id, local_estoque, tipo_movimento, quantidade,
        projeto_id, of_numero, of_id, necessidade_id, observacoes, created_by
      ) values (
        v_empresa_id, v_item.materia_prima_id, 'principal', 'reserva', v_item.quantidade_ci,
        v_of.projeto_id, v_of.numero_of, p_of_id, v_necessidade_id,
        'Reserva confirmada pelo PCP no Momento Y.', v_uid
      );

      v_total_ci := v_total_ci + 1;
    end if;

    if v_item.origem_fornecimento = 'cliente' then
      v_quantidade_ce := 0;
    else
      v_quantidade_ce := v_item.quantidade_confirmada - v_item.quantidade_ci;
    end if;

    if v_quantidade_ce > 0 then
      if v_requisicao_id is null then
        insert into public.requisicoes_compra (
          empresa_id, projeto_id, of_numero, of_id, data_necessidade_material, status, observacoes, created_by
        ) values (
          v_empresa_id, v_of.projeto_id, v_of.numero_of, p_of_id, current_date, 'aberta',
          'Requisicao gerada pela confirmacao do Momento Y.', v_uid
        )
        returning id into v_requisicao_id;
      end if;

      insert into public.requisicao_compra_itens (
        empresa_id, requisicao_compra_id, necessidade_id, materia_prima_id,
        quantidade_necessaria, unidade, observacoes, created_by
      ) values (
        v_empresa_id, v_requisicao_id, v_necessidade_id, v_item.materia_prima_id,
        v_quantidade_ce, v_unidade_mp,
        'Compra externa gerada pela confirmacao do Momento Y.', v_uid
      );

      v_total_ce := v_total_ce + 1;
    end if;
  end loop;

  update public.ordens_fabricacao
    set necessidades_confirmadas_em = now(),
        necessidades_confirmadas_por = v_uid
    where id = p_of_id
      and empresa_id = v_empresa_id
      and necessidades_confirmadas_em is null;

  get diagnostics v_rows = row_count;
  if v_rows <> 1 then
    raise exception 'confirmar_necessidades_momento_y: falha ao confirmar OF % - o Momento Y foi confirmado por outra operacao durante esta chamada.', p_of_id;
  end if;

  return jsonb_build_object(
    'resultado', 'confirmado',
    'of_id', p_of_id,
    'total_materiais', v_total_itens,
    'total_reservas_ci', v_total_ci,
    'total_itens_requisicao_ce', v_total_ce,
    'requisicao_compra_id', v_requisicao_id
  );
end;
$function$;

comment on function public.confirmar_necessidades_momento_y(uuid, jsonb, jsonb) is
  'Momento Y (conferencia-antes-da-aprovacao): confirmação oficial de matérias-primas de uma OF, atômica. Aceita OF aguardando_auditoria OU aprovada (relaxado para permitir conferência antes da aprovação). Exige permissão granular pcp.conferir_materiais_of (trocada da checagem genérica anterior - nenhuma concessão automática a grupo comum). Todo o resto (consolidação por material+origem_fornecimento, Investigação A, reserva CI, requisição CE, marcador atômico de confirmação única) idêntico à candidata anterior (20261104120000).';

revoke all on function public.confirmar_necessidades_momento_y(uuid, jsonb, jsonb) from public, anon, service_role;
grant execute on function public.confirmar_necessidades_momento_y(uuid, jsonb, jsonb) to authenticated;

-- =====================================================================
-- C. aprovar_of — nova decisão de branch ANTES do UPDATE de aprovação.
-- =====================================================================
create or replace function public.aprovar_of(p_of_id uuid, p_observacao text default null)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_uid uuid;
  v_empresa_id uuid;
  v_of record;
  v_rows integer;
  v_necessidades jsonb;
  v_ci_ce jsonb;
begin
  v_uid := auth.uid();
  if v_uid is null then
    raise exception 'aprovar_of: sessao invalida.';
  end if;

  v_empresa_id := public.empresa_atual_id();
  if v_empresa_id is null then
    raise exception 'aprovar_of: empresa atual nao encontrada.';
  end if;

  if not coalesce(public.usuario_tem_permissao(v_uid, 'pcp.aprovar_of'), false) then
    raise exception 'aprovar_of: usuario sem permissao para aprovar OF.';
  end if;

  perform 1 from public.ordens_fabricacao where id = p_of_id and empresa_id = v_empresa_id;
  if not found then
    raise exception 'aprovar_of: OF nao encontrada.';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('of-transicao:' || p_of_id::text, 0));

  select * into v_of from public.ordens_fabricacao where id = p_of_id and empresa_id = v_empresa_id;
  if not found then
    raise exception 'aprovar_of: OF nao encontrada.';
  end if;

  if v_of.estado_aprovacao is not distinct from 'aprovada'
     and v_of.estado_execucao is not distinct from 'planejada' then
    return jsonb_build_object('resultado', 'ja_aprovada', 'of_id', v_of.id, 'numero_of', v_of.numero_of);
  end if;

  if v_of.estado_aprovacao is distinct from 'aguardando_auditoria'
     or v_of.estado_execucao is distinct from 'planejada' then
    raise exception 'aprovar_of: transicao invalida - OF % em %/%.', v_of.numero_of, v_of.estado_aprovacao, v_of.estado_execucao;
  end if;

  -- NOVO: decide o regime Momento Y ANTES de qualquer escrita - nunca
  -- aprova parcialmente. Ordem deliberada: primeiro o fato imutável da
  -- própria OF (já confirmou?), só depois o interruptor atual da
  -- empresa - assim, mudar o interruptor entre a conferência e a
  -- aprovação nunca duplica necessidade nem bloqueia uma OF que já
  -- cumpriu a regra (ver cabeçalho desta migration).
  if v_of.necessidades_confirmadas_em is null and public.momento_y_ativo_para_empresa(v_empresa_id) then
    raise exception 'aprovar_of: conferencia obrigatoria de materias-primas (Momento Y) ainda nao foi realizada para a OF % - confirme os materiais antes de aprovar.', v_of.numero_of;
  end if;

  perform pg_advisory_xact_lock(hashtextextended('subconjunto-grafo:' || v_empresa_id::text, 0));

  update public.ordens_fabricacao
    set estado_aprovacao = 'aprovada',
        estado_execucao = 'planejada',
        estado_aprovacao_em = now(),
        estado_aprovacao_por = v_uid,
        estado_aprovacao_observacao = p_observacao
    where id = p_of_id
      and empresa_id = v_empresa_id
      and estado_aprovacao = 'aguardando_auditoria'
      and estado_execucao = 'planejada';
  get diagnostics v_rows = row_count;
  if v_rows <> 1 then
    raise exception 'aprovar_of: falha ao aprovar OF % - estado mudou durante a operacao.', p_of_id;
  end if;

  -- Momento Y já confirmado (antes da aprovação, caminho novo) - nunca
  -- chama gerar_necessidades_de_of, que duplicaria (origem_logica
  -- diferente: 'momento_y' x 'bom_expansao' - o invariante de
  -- gerar_necessidades_de_of não veria a confirmação já existente).
  if v_of.necessidades_confirmadas_em is not null then
    return jsonb_build_object(
      'resultado', 'aprovada', 'of_id', p_of_id, 'numero_of', v_of.numero_of,
      'momento_y_confirmado', true
    );
  end if;

  -- Caminho legado (interruptor desligado) - inalterado.
  v_necessidades := public.gerar_necessidades_de_of(p_of_id, v_empresa_id);
  v_ci_ce := public.decidir_ci_ce_de_of(p_of_id, v_empresa_id);

  return jsonb_build_object(
    'resultado', 'aprovada', 'of_id', p_of_id, 'numero_of', v_of.numero_of,
    'necessidades', v_necessidades,
    'decisao_ci_ce', v_ci_ce
  );
end;
$function$;

comment on function public.aprovar_of(uuid, text) is
  'PCP: aguardando_auditoria+planejada -> aprovada+planejada. Momento Y (conferencia-antes-da-aprovacao): decide o regime ANTES de qualquer escrita, pela ordem necessidades_confirmadas_em (fato imutável da OF) -> momento_y_ativo_para_empresa (interruptor atual) -> legado. Confirmado -> aprova sem gerar necessidade legada (nunca duplica). Não confirmado + interruptor ligado -> bloqueia com mensagem distinta, nenhuma escrita ocorre. Caminho legado inalterado (gerar_necessidades_de_of + decidir_ci_ce_de_of). Exige permissão granular pcp.aprovar_of (candidata anterior, inalterada).';

revoke all on function public.aprovar_of(uuid, text)
  from public, anon, authenticated, service_role;
grant execute on function public.aprovar_of(uuid, text) to authenticated;

-- =====================================================================
-- D. sugerir_proposta_momento_y — DECISÃO DEFINITIVA DO USUÁRIO
--    (substitui a versão aditiva anterior desta mesma candidata):
--    visualização e confirmação passam a exigir EXCLUSIVAMENTE a
--    permissão granular pcp.conferir_materiais_of, nunca o papel
--    funcional genérico 'pcp' - mesmo padrão já usado por aprovar_of
--    (autorização por AÇÃO via Grupo de Acesso, nunca por papel/flag
--    solto - decisão GLOBAL já registrada para o NEXOTFE). Autoridade
--    do ADM preservada (usuario_e_admin() continua bypassando, igual a
--    confirmar_necessidades_momento_y via usuario_tem_permissao - ver
--    item B acima, que já usa só a permissão granular, nunca o papel
--    genérico, sem precisar de nenhuma mudança nesta rodada).
-- =====================================================================
create or replace function public.sugerir_proposta_momento_y(p_of_id uuid)
returns table(
  materia_prima_id uuid,
  quantidade_sugerida numeric,
  unidade text,
  descricao text,
  especificacao text
)
language plpgsql
security definer
set search_path = 'public'
as $function$
declare
  v_empresa_id uuid := public.empresa_atual_id();
begin
  if v_empresa_id is null then
    raise exception 'sugerir_proposta_momento_y: empresa atual nao encontrada.';
  end if;

  if not (
    public.usuario_e_admin()
    or coalesce(public.usuario_tem_permissao(auth.uid(), 'pcp.conferir_materiais_of'), false)
  ) then
    raise exception 'sugerir_proposta_momento_y: exige administrador ou a permissao pcp.conferir_materiais_of.';
  end if;

  return query select * from public.calcular_proposta_bom_of(p_of_id, v_empresa_id);
end;
$function$;

comment on function public.sugerir_proposta_momento_y(uuid) is
  'Momento Y (conferencia-antes-da-aprovacao): fachada autenticada de calcular_proposta_bom_of, para a tela do PCP. Acesso EXCLUSIVO: administrador OU pcp.conferir_materiais_of (granular) - nunca o papel funcional generico pcp, mesmo criterio de confirmar_necessidades_momento_y (visualizacao e confirmacao sob a MESMA permissao). Só leitura, nunca persiste.';

revoke all on function public.sugerir_proposta_momento_y(uuid) from public, anon;
grant execute on function public.sugerir_proposta_momento_y(uuid) to authenticated;
