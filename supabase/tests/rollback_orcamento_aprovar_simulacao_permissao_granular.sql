-- ROLLBACK MANUAL de
-- 20261130100000_candidata_orcamento_aprovar_simulacao_permissao_granular.sql.
--
-- NUNCA EXECUTADO AUTOMATICAMENTE. NÃO faz parte de supabase/migrations/
-- e não é aplicado por `supabase db reset`/`db push`. Existe só para
-- recuperação manual, caso decidam reverter a correção de autorização
-- granular de orcamento.aprovar_simulacao.
--
-- Contém a definição EXATA de aprovar_projeto_com_simulacao_v5 vigente
-- IMEDIATAMENTE ANTES da correção (sem a checagem de
-- usuario_tem_permissao) - a versão "Fase 6"
-- (202608110001_cenarios_schema_fase6.sql, seção 9.1), que é a que
-- realmente estava em produção, NÃO a versão original de
-- 202608030001 (essa foi substituída pela Fase 6 antes desta correção
-- existir). Mesma assinatura - um `create or replace function` aqui
-- basta para reverter; nenhuma coluna ou dado precisa ser desfeito (a
-- migration candidata não altera schema nem gera dado novo).
--
-- A linha inserida em public.permissoes (chave orcamento.aprovar_simulacao)
-- pode ficar inerte sem causar nenhum efeito, ou ser removida com:
--   delete from public.permissoes where chave = 'orcamento.aprovar_simulacao';
-- (só funciona se nenhuma linha em grupo_permissoes referenciar essa
-- permissao - não deveria haver nenhuma, já que esta correção não fez
-- nenhuma concessão automática).
--
-- Para reverter de fato, rode o `create or replace function` abaixo
-- contra o ambiente onde quiser desfazer (nunca direto neste arquivo -
-- ele não deve ser aplicado sem decisão explícita).

create or replace function public.aprovar_projeto_com_simulacao_v5(
  p_aprovado_por uuid,
  p_projeto_id uuid,
  p_cenario_demanda text,
  p_modo_producao text,
  p_data_necessidade date,
  p_margem_seguranca_dias integer,
  p_data_prevista_aprovacao_pedido date,
  p_data_chegada_prevista date,
  p_janela_inicio date,
  p_janela_fim date,
  p_estimativa_inicio_necessario date,
  p_estimativa_estado text,
  p_estimativa_metodo_versao smallint,
  p_folga_dias_produtivos integer,
  p_itens jsonb,
  p_chave_idempotencia text,
  p_hash_solicitacao text
)
returns uuid
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_empresa_id uuid;
  v_projeto_empresa_id uuid;
  v_snapshot_id uuid;
  v_hash_existente text;
  v_item jsonb;
  v_dist jsonb;
  v_bom_operacao_empresa_id uuid;
  v_recurso_original_empresa_id uuid;
  v_recurso_empresa_id uuid;
  v_recurso_key text;
  v_recursos_vistos_no_item text[];
  v_base_por_recurso jsonb := '{}'::jsonb;
  v_base_existente jsonb;
  v_saldo_esperado numeric;
  v_soma_alocada numeric;
  v_item_id uuid;
begin
  if p_aprovado_por is null then
    raise exception 'p_aprovado_por e obrigatorio - deve vir de auth.getUser() no servidor, nunca de parametro do navegador.';
  end if;

  if p_chave_idempotencia is null or btrim(p_chave_idempotencia) = '' then
    raise exception 'p_chave_idempotencia e obrigatoria.';
  end if;

  if p_hash_solicitacao is null or btrim(p_hash_solicitacao) = '' then
    raise exception 'p_hash_solicitacao e obrigatorio.';
  end if;

  if p_data_prevista_aprovacao_pedido is null then
    raise exception 'p_data_prevista_aprovacao_pedido e obrigatoria (PAD-008 v2.1 secao 17).';
  end if;

  if p_data_chegada_prevista is null then
    raise exception 'p_data_chegada_prevista e obrigatoria - deve vir do recalculo autoritativo no servidor.';
  end if;

  if p_janela_inicio is null or p_janela_fim is null then
    raise exception 'p_janela_inicio e p_janela_fim sao obrigatorios.';
  end if;

  if p_janela_fim < p_janela_inicio then
    raise exception 'p_janela_fim (%) nao pode ser anterior a p_janela_inicio (%).', p_janela_fim, p_janela_inicio;
  end if;

  if p_estimativa_estado is null or btrim(p_estimativa_estado) = '' then
    raise exception 'p_estimativa_estado e obrigatorio - a aprovacao via v5 exige uma Estimativa de Inicio Necessario ja calculada (estados tecnicos dados_insuficientes/horizonte_tecnico_excedido bloqueiam a aprovacao antes do cliente chegar aqui).';
  end if;

  if p_estimativa_estado not in ('viavel', 'viavel_no_limite', 'janela_insuficiente') then
    raise exception 'p_estimativa_estado invalido (%) - esperado viavel, viavel_no_limite ou janela_insuficiente (dados_insuficientes/horizonte_tecnico_excedido nunca sao persistidos).', p_estimativa_estado;
  end if;

  if p_estimativa_inicio_necessario is null then
    raise exception 'p_estimativa_inicio_necessario e obrigatorio.';
  end if;

  if p_estimativa_metodo_versao is null or p_estimativa_metodo_versao <> 1 then
    raise exception 'p_estimativa_metodo_versao invalido (%) - esta versao da RPC (v5) so reconhece a versao 1 do metodo de calculo (ESTIMATIVA_METODO_VERSAO em estimarInicioNecessario.ts).', p_estimativa_metodo_versao;
  end if;

  if p_folga_dias_produtivos is null then
    raise exception 'p_folga_dias_produtivos e obrigatorio.';
  end if;

  if p_estimativa_inicio_necessario > p_janela_fim then
    raise exception 'p_estimativa_inicio_necessario (%) nao pode ser posterior a p_janela_fim/Prazo Interno (%).', p_estimativa_inicio_necessario, p_janela_fim;
  end if;

  if p_estimativa_estado = 'viavel'
     and (p_folga_dias_produtivos <= 0 or p_janela_inicio >= p_estimativa_inicio_necessario) then
    raise exception 'Inconsistencia em viavel: p_folga_dias_produtivos=%, p_janela_inicio=%, p_estimativa_inicio_necessario=% - exige folga > 0 e janela_inicio < estimativa.', p_folga_dias_produtivos, p_janela_inicio, p_estimativa_inicio_necessario;
  end if;

  if p_estimativa_estado = 'viavel_no_limite'
     and (p_folga_dias_produtivos <> 0 or p_janela_inicio <> p_estimativa_inicio_necessario) then
    raise exception 'Inconsistencia em viavel_no_limite: p_folga_dias_produtivos=%, p_janela_inicio=%, p_estimativa_inicio_necessario=% - exige folga = 0 e janela_inicio = estimativa.', p_folga_dias_produtivos, p_janela_inicio, p_estimativa_inicio_necessario;
  end if;

  if p_estimativa_estado = 'janela_insuficiente'
     and (p_folga_dias_produtivos >= 0 or p_janela_inicio <= p_estimativa_inicio_necessario) then
    raise exception 'Inconsistencia em janela_insuficiente: p_folga_dias_produtivos=%, p_janela_inicio=%, p_estimativa_inicio_necessario=% - exige folga < 0 e janela_inicio > estimativa.', p_folga_dias_produtivos, p_janela_inicio, p_estimativa_inicio_necessario;
  end if;

  select empresa_id into v_empresa_id
  from public.usuarios
  where id = p_aprovado_por;

  if v_empresa_id is null then
    raise exception 'Usuario aprovador % nao encontrado em public.usuarios.', p_aprovado_por;
  end if;

  select id, hash_solicitacao into v_snapshot_id, v_hash_existente
  from public.simulacoes_comerciais
  where empresa_id = v_empresa_id
    and chave_idempotencia = p_chave_idempotencia;

  if v_snapshot_id is not null then
    if v_hash_existente is distinct from p_hash_solicitacao then
      raise exception 'Conflito de idempotencia: chave % ja foi usada para uma solicitacao com conteudo diferente.', p_chave_idempotencia;
    end if;

    return v_snapshot_id;
  end if;

  if p_itens is null or jsonb_array_length(p_itens) = 0 then
    raise exception 'p_itens nao pode ser vazio - uma simulacao sem nenhum recurso nao e valida.';
  end if;

  select empresa_id into v_projeto_empresa_id
  from public.projetos
  where id = p_projeto_id;

  if v_projeto_empresa_id is null then
    raise exception 'Projeto % nao encontrado.', p_projeto_id;
  end if;

  if v_projeto_empresa_id is distinct from v_empresa_id then
    raise exception 'Projeto % nao pertence a empresa do aprovador.', p_projeto_id;
  end if;

  for v_item in select * from jsonb_array_elements(p_itens)
  loop
    if not (v_item ? 'bom_operacao_id') or not (v_item ? 'recurso_original_id')
       or not (v_item ? 'necessario') or not (v_item ? 'deficit') or not (v_item ? 'distribuicoes') then
      raise exception 'Item de simulacao incompleto - bom_operacao_id, recurso_original_id, necessario, deficit e distribuicoes sao obrigatorios: %', v_item;
    end if;

    select empresa_id into v_bom_operacao_empresa_id
    from public.bom_operacoes
    where id = (nullif(v_item->>'bom_operacao_id', ''))::uuid;

    if v_bom_operacao_empresa_id is null then
      raise exception 'Operacao de roteiro % nao encontrada.', v_item->>'bom_operacao_id';
    end if;

    if v_bom_operacao_empresa_id <> v_empresa_id then
      raise exception 'Operacao de roteiro % nao pertence a empresa do aprovador.', v_item->>'bom_operacao_id';
    end if;

    select empresa_id into v_recurso_original_empresa_id
    from public.recursos_produtivos
    where id = (nullif(v_item->>'recurso_original_id', ''))::uuid;

    if v_recurso_original_empresa_id is null then
      raise exception 'Recurso original % nao encontrado.', v_item->>'recurso_original_id';
    end if;

    if v_recurso_original_empresa_id <> v_empresa_id then
      raise exception 'Recurso original % nao pertence a empresa do aprovador.', v_item->>'recurso_original_id';
    end if;

    if (nullif(v_item->>'necessario', ''))::numeric < 0 or (nullif(v_item->>'deficit', ''))::numeric < 0 then
      raise exception 'Item de simulacao com necessario/deficit negativo na operacao %: %', v_item->>'bom_operacao_id', v_item;
    end if;

    if (nullif(v_item->>'deficit', ''))::numeric > (nullif(v_item->>'necessario', ''))::numeric then
      raise exception 'deficit maior que necessario na operacao %: %', v_item->>'bom_operacao_id', v_item;
    end if;

    if jsonb_typeof(v_item->'distribuicoes') <> 'array' then
      raise exception 'distribuicoes precisa ser um array na operacao %.', v_item->>'bom_operacao_id';
    end if;

    v_soma_alocada := 0;
    v_recursos_vistos_no_item := array[]::text[];

    for v_dist in select * from jsonb_array_elements(v_item->'distribuicoes')
    loop
      if not (v_dist ? 'recurso_id') or not (v_dist ? 'origem')
         or not (v_dist ? 'capacidade_bruta_periodo') or not (v_dist ? 'produtividade_considerada')
         or not (v_dist ? 'capacidade_efetiva') or not (v_dist ? 'comprometido_inicial')
         or not (v_dist ? 'capacidade_disponivel_inicial') or not (v_dist ? 'capacidade_disponivel_antes')
         or not (v_dist ? 'horas_padrao_alocadas') or not (v_dist ? 'horas_maquina_estimadas')
         or not (v_dist ? 'capacidade_disponivel_depois') then
        raise exception 'Distribuicao incompleta na operacao %: %', v_item->>'bom_operacao_id', v_dist;
      end if;

      v_recurso_key := v_dist->>'recurso_id';

      if v_recurso_key = any(v_recursos_vistos_no_item) then
        raise exception 'Recurso % duplicado entre as distribuicoes da operacao % - corrupcao de dado.', v_recurso_key, v_item->>'bom_operacao_id';
      end if;
      v_recursos_vistos_no_item := array_append(v_recursos_vistos_no_item, v_recurso_key);

      if (v_dist->>'origem') not in ('ORIGINAL', 'COMPATIBILIDADE') then
        raise exception 'origem invalida (%) na distribuicao do recurso % - esperado ORIGINAL ou COMPATIBILIDADE.', v_dist->>'origem', v_recurso_key;
      end if;

      if v_dist->>'origem' = 'ORIGINAL' and (nullif(v_dist->>'ordem_consideracao', ''))::integer <> 0 then
        raise exception 'ordem_consideracao precisa ser 0 para origem ORIGINAL no recurso %.', v_recurso_key;
      end if;

      if v_dist->>'origem' = 'COMPATIBILIDADE' and (nullif(v_dist->>'ordem_consideracao', ''))::integer <= 0 then
        raise exception 'ordem_consideracao precisa ser > 0 para origem COMPATIBILIDADE no recurso %.', v_recurso_key;
      end if;

      select empresa_id into v_recurso_empresa_id
      from public.recursos_produtivos
      where id = (nullif(v_recurso_key, ''))::uuid;

      if v_recurso_empresa_id is null then
        raise exception 'Recurso % nao encontrado.', v_recurso_key;
      end if;

      if v_recurso_empresa_id <> v_empresa_id then
        raise exception 'Recurso % nao pertence a empresa do aprovador.', v_recurso_key;
      end if;

      if (nullif(v_dist->>'produtividade_considerada', ''))::numeric <= 0
         or (nullif(v_dist->>'produtividade_considerada', ''))::numeric > 1 then
        raise exception 'produtividade_considerada fora da faixa (0,1] para o recurso % - mesma faixa do cadastro (recursos_produtivos.produtividade).', v_recurso_key;
      end if;

      if (nullif(v_dist->>'horas_padrao_alocadas', ''))::numeric <= 0 then
        raise exception 'horas_padrao_alocadas precisa ser positiva para o recurso %.', v_recurso_key;
      end if;

      if (nullif(v_dist->>'capacidade_bruta_periodo', ''))::numeric < 0
         or (nullif(v_dist->>'capacidade_efetiva', ''))::numeric < 0
         or (nullif(v_dist->>'comprometido_inicial', ''))::numeric < 0
         or (nullif(v_dist->>'capacidade_disponivel_inicial', ''))::numeric < 0
         or (nullif(v_dist->>'capacidade_disponivel_antes', ''))::numeric < 0
         or (nullif(v_dist->>'capacidade_disponivel_depois', ''))::numeric < 0 then
        raise exception 'Distribuicao do recurso % com valor negativo.', v_recurso_key;
      end if;

      if abs((v_dist->>'capacidade_efetiva')::numeric
           - (v_dist->>'capacidade_bruta_periodo')::numeric * (v_dist->>'produtividade_considerada')::numeric) > 0.000001 then
        raise exception 'capacidade_efetiva incoerente com capacidade_bruta_periodo x produtividade para o recurso %.', v_recurso_key;
      end if;

      if abs((v_dist->>'capacidade_disponivel_inicial')::numeric
           - greatest(0, (v_dist->>'capacidade_efetiva')::numeric - (v_dist->>'comprometido_inicial')::numeric)) > 0.000001 then
        raise exception 'capacidade_disponivel_inicial incoerente para o recurso %.', v_recurso_key;
      end if;

      if v_base_por_recurso ? v_recurso_key then
        v_base_existente := v_base_por_recurso -> v_recurso_key;

        if abs((v_dist->>'capacidade_bruta_periodo')::numeric - (v_base_existente->>'capacidade_bruta_periodo')::numeric) > 0.000001
        or abs((v_dist->>'produtividade_considerada')::numeric - (v_base_existente->>'produtividade_considerada')::numeric) > 0.000001
        or abs((v_dist->>'capacidade_efetiva')::numeric - (v_base_existente->>'capacidade_efetiva')::numeric) > 0.000001
        or abs((v_dist->>'comprometido_inicial')::numeric - (v_base_existente->>'comprometido_inicial')::numeric) > 0.000001
        or abs((v_dist->>'capacidade_disponivel_inicial')::numeric - (v_base_existente->>'capacidade_disponivel_inicial')::numeric) > 0.000001
        then
          raise exception
            'Base de calculo do recurso % mudou entre alocacoes da mesma simulacao - capacidade bruta/produtividade/efetiva/comprometido/disponivel inicial devem ser identicos toda vez que o mesmo recurso aparece.',
            v_recurso_key;
        end if;

        v_saldo_esperado := (v_base_existente->>'saldo_atual')::numeric;
      else
        v_saldo_esperado := (v_dist->>'capacidade_disponivel_inicial')::numeric;
      end if;

      if abs((v_dist->>'capacidade_disponivel_antes')::numeric - v_saldo_esperado) > 0.000001 then
        raise exception
          'capacidade_disponivel_antes nao bate com o saldo acumulado do recurso % - capacidade artificial entre operacoes.',
          v_recurso_key;
      end if;

      if abs((v_dist->>'capacidade_disponivel_depois')::numeric
           - ((v_dist->>'capacidade_disponivel_antes')::numeric - (v_dist->>'horas_padrao_alocadas')::numeric)) > 0.000001 then
        raise exception 'Saldo apos alocacao incoerente para o recurso %.', v_recurso_key;
      end if;

      if abs((v_dist->>'horas_maquina_estimadas')::numeric
           - ((v_dist->>'horas_padrao_alocadas')::numeric / (v_dist->>'produtividade_considerada')::numeric)) > 0.000001 then
        raise exception 'Horas de maquina incoerentes para o recurso %.', v_recurso_key;
      end if;

      v_base_por_recurso := jsonb_set(
        v_base_por_recurso, array[v_recurso_key],
        jsonb_build_object(
          'capacidade_bruta_periodo', (v_dist->>'capacidade_bruta_periodo')::numeric,
          'produtividade_considerada', (v_dist->>'produtividade_considerada')::numeric,
          'capacidade_efetiva', (v_dist->>'capacidade_efetiva')::numeric,
          'comprometido_inicial', (v_dist->>'comprometido_inicial')::numeric,
          'capacidade_disponivel_inicial', (v_dist->>'capacidade_disponivel_inicial')::numeric,
          'saldo_atual', (v_dist->>'capacidade_disponivel_depois')::numeric
        )
      );

      v_soma_alocada := v_soma_alocada + (v_dist->>'horas_padrao_alocadas')::numeric;
    end loop;

    if abs(v_soma_alocada + (v_item->>'deficit')::numeric - (v_item->>'necessario')::numeric) > 0.000001 then
      raise exception 'Soma das distribuicoes + deficit diferente de necessario para a operacao %.', v_item->>'bom_operacao_id';
    end if;
  end loop;

  perform pg_advisory_xact_lock(hashtextextended('simulacoes_comerciais_aprovacao:' || p_projeto_id::text, 0));

  select id, hash_solicitacao into v_snapshot_id, v_hash_existente
  from public.simulacoes_comerciais
  where empresa_id = v_empresa_id
    and chave_idempotencia = p_chave_idempotencia;

  if v_snapshot_id is not null then
    if v_hash_existente is distinct from p_hash_solicitacao then
      raise exception 'Conflito de idempotencia: chave % ja foi usada para uma solicitacao com conteudo diferente.', p_chave_idempotencia;
    end if;

    return v_snapshot_id;
  end if;

  perform set_config('app.aprovacao_em_andamento_projeto_id', p_projeto_id::text, true);

  update public.simulacoes_comerciais
  set vigente = false
  where projeto_id = p_projeto_id
    and vigente = true;

  insert into public.simulacoes_comerciais (
    empresa_id, projeto_id, cenario_demanda, modo_producao, data_necessidade,
    margem_seguranca_dias, data_prevista_aprovacao_pedido, data_chegada_prevista,
    janela_inicio, janela_fim,
    estimativa_inicio_necessario, estimativa_estado, estimativa_metodo_versao, folga_dias_produtivos,
    aprovado_por,
    chave_idempotencia, hash_solicitacao, vigente
  )
  values (
    v_empresa_id, p_projeto_id, p_cenario_demanda, p_modo_producao, p_data_necessidade,
    p_margem_seguranca_dias, p_data_prevista_aprovacao_pedido, p_data_chegada_prevista,
    p_janela_inicio, p_janela_fim,
    p_estimativa_inicio_necessario, p_estimativa_estado, p_estimativa_metodo_versao, p_folga_dias_produtivos,
    p_aprovado_por,
    p_chave_idempotencia, p_hash_solicitacao, true
  )
  on conflict (empresa_id, chave_idempotencia) where chave_idempotencia is not null
  do nothing
  returning id into v_snapshot_id;

  if v_snapshot_id is null then
    select id, hash_solicitacao into v_snapshot_id, v_hash_existente
    from public.simulacoes_comerciais
    where empresa_id = v_empresa_id
      and chave_idempotencia = p_chave_idempotencia;

    if v_snapshot_id is null then
      raise exception 'Falha ao localizar snapshot apos conflito de insercao para chave %.', p_chave_idempotencia;
    end if;

    if v_hash_existente is distinct from p_hash_solicitacao then
      raise exception 'Conflito de idempotencia: chave % ja foi usada para uma solicitacao com conteudo diferente.', p_chave_idempotencia;
    end if;

    return v_snapshot_id;
  end if;

  for v_item in select * from jsonb_array_elements(p_itens)
  loop
    insert into public.simulacao_comercial_itens (
      empresa_id, simulacao_comercial_id, versao_resultado_motor,
      bom_operacao_id, recurso_original_id,
      necessario, deficit
    )
    values (
      v_empresa_id, v_snapshot_id, 2,
      (nullif(v_item->>'bom_operacao_id', ''))::uuid,
      (nullif(v_item->>'recurso_original_id', ''))::uuid,
      (nullif(v_item->>'necessario', ''))::numeric,
      (nullif(v_item->>'deficit', ''))::numeric
    )
    returning id into v_item_id;

    for v_dist in select * from jsonb_array_elements(v_item->'distribuicoes')
    loop
      insert into public.simulacao_comercial_item_distribuicoes (
        empresa_id, simulacao_comercial_item_id, recurso_id, ordem_consideracao, origem,
        capacidade_bruta_periodo, produtividade_considerada, capacidade_efetiva,
        comprometido_inicial, capacidade_disponivel_inicial,
        capacidade_disponivel_antes, horas_padrao_alocadas, horas_maquina_estimadas,
        capacidade_disponivel_depois
      )
      values (
        v_empresa_id, v_item_id, (nullif(v_dist->>'recurso_id', ''))::uuid,
        (nullif(v_dist->>'ordem_consideracao', ''))::integer,
        v_dist->>'origem',
        (nullif(v_dist->>'capacidade_bruta_periodo', ''))::numeric,
        (nullif(v_dist->>'produtividade_considerada', ''))::numeric,
        (nullif(v_dist->>'capacidade_efetiva', ''))::numeric,
        (nullif(v_dist->>'comprometido_inicial', ''))::numeric,
        (nullif(v_dist->>'capacidade_disponivel_inicial', ''))::numeric,
        (nullif(v_dist->>'capacidade_disponivel_antes', ''))::numeric,
        (nullif(v_dist->>'horas_padrao_alocadas', ''))::numeric,
        (nullif(v_dist->>'horas_maquina_estimadas', ''))::numeric,
        (nullif(v_dist->>'capacidade_disponivel_depois', ''))::numeric
      );
    end loop;
  end loop;

  perform set_config('app.aprovacao_via_function', 'true', true);

  update public.projetos
  set status = 'aprovado'
  where id = p_projeto_id;

  return v_snapshot_id;
end;
$function$;
