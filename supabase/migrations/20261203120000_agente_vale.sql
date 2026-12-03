-- Agente do gerente, etapa 3 (vale) (Kadu, 03/12/2026): o robô do WhatsApp consulta e dá baixa em Vale Ditado.
-- O Gilberto (gerente_noite) manda a foto ou o código do vale, o robô mostra o que tem e, depois do "sim", dá baixa
-- de tudo de uma vez, com as mesmas travas da tela de resgate (baixa total, documento com foto quando tem álcool,
-- uma visita só, validade). A baixa fica em nome de quem pediu ("Gilberto (WhatsApp)") e em agente_gerente_log.
--
-- Como o gerente não tem login no sistema, a regra da baixa sai de fn_vale_resgatar para fn_vale_resgatar_exec
-- (sem a checagem do login). A tela continua chamando fn_vale_resgatar, que checa o login e chama a mesma regra.

-- ───────────── leitura e baixa sem checagem de login (só para funções do banco) ─────────────
create or replace function public.fn_vale_resgate_ler_exec(p_codigo text)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
declare k vale_codigos%rowtype; pr vale_produtos%rowtype; v_cod text;
begin
  v_cod := upper(btrim(regexp_replace(coalesce(p_codigo, ''), '^.*/', '')));
  if v_cod !~ '^DIT-' and length(regexp_replace(v_cod, '[^A-Z0-9]', '', 'g')) = 8 then
    v_cod := regexp_replace(v_cod, '[^A-Z0-9]', '', 'g');
    v_cod := 'DIT-' || left(v_cod, 4) || '-' || right(v_cod, 4);
  end if;
  select * into k from vale_codigos where codigo = v_cod;
  if k.id is null then return jsonb_build_object('encontrado', false, 'codigo', v_cod); end if;
  select * into pr from vale_produtos where id = k.produto_id;
  return jsonb_build_object(
    'encontrado', true, 'id', k.id, 'codigo', k.codigo, 'produto', pr.nome, 'tipo', pr.tipo,
    'titular', fn_vale_nome_curto(k.titular_nome), 'validade', k.validade,
    'status', fn_vale_status_exibido(k.status, k.validade), 'preco_pago', k.preco_pago, 'preco_de', pr.preco_de,
    'credito_total', k.credito_total, 'saldo_credito', k.saldo_credito,
    'trava_happy_hour', pr.trava_happy_hour, 'happy_hour_agora', fn_vale_happy_hour_agora(),
    'uso_unico', (select uso_unico from vale_campanha where id = 1), 'aberto_em', k.aberto_em,
    'fechado', k.aberto_em is not null and fn_vale_fechado(k.aberto_em),
    'happy_hour_fim', (select to_char(happy_hour_fim, 'HH24:MI') from vale_campanha where id = 1),
    'saldos', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'descricao', s.descricao, 'total', s.quantidade_total,
               'usado', s.quantidade_usada, 'tem_alcool', s.tem_alcool, 'brinde', s.brinde) order by s.ordem)
               from vale_codigo_saldos s where s.codigo_id = k.id), '[]'::jsonb),
    'resgates', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'descricao', r.descricao, 'quantidade', r.quantidade,
               'valor', r.valor, 'taxa', r.taxa_servico_sugerida, 'quem', r.usuario_nome, 'quando', r.criado_em, 'comanda', r.comanda_zig,
               'desfeito', r.desfeito_em is not null) order by r.criado_em desc) from vale_resgates r where r.codigo_id = k.id), '[]'::jsonb));
end $function$;

create or replace function public.fn_vale_resgate_ler(p_codigo text)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
begin
  if not fn_vale_pode(false) then raise exception 'sem acesso ao resgate de vales'; end if;
  return fn_vale_resgate_ler_exec(p_codigo);
end $function$;

create or replace function public.fn_vale_resgatar_exec(p_codigo text, p_itens jsonb, p_valor numeric, p_comanda text,
  p_documento boolean, p_credito_alcool boolean, p_uid uuid, p_nome text)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare
  k vale_codigos%rowtype; pr vale_produtos%rowtype; s record;
  v_taxa numeric; v_n integer := 0;
  v_fator numeric; v_resta integer; v_pedido integer; v_comanda text := nullif(btrim(coalesce(p_comanda, '')), '');
begin
  select * into k from vale_codigos where codigo = upper(btrim(coalesce(p_codigo, ''))) for update;
  if k.id is null then raise exception 'vale não encontrado'; end if;
  if k.status = 'estornado' then raise exception 'este vale foi cancelado e o valor devolvido'; end if;
  if k.status = 'resgatado' then raise exception 'este vale já foi todo usado'; end if;
  if k.validade < fn_vale_hoje() then raise exception 'este vale venceu em %', to_char(k.validade, 'DD/MM/YYYY'); end if;
  if k.aberto_em is not null and fn_vale_fechado(k.aberto_em) then
    raise exception 'este vale já foi usado na noite de %: o que sobrou não vale mais', to_char(fn_vale_noite(k.aberto_em), 'DD/MM');
  end if;
  select * into pr from vale_produtos where id = k.produto_id;
  if pr.trava_happy_hour and fn_vale_happy_hour_agora() then
    raise exception 'produto com chopp não vale no happy hour: libera às %', (select to_char(happy_hour_fim, 'HH24:MI') from vale_campanha where id = 1);
  end if;
  -- 10% sobre o valor pago, proporcional ao preço de cardápio do que foi usado
  v_fator := case when pr.preco_de > 0 then k.preco_pago / pr.preco_de else 1 end;

  if pr.tipo = 'credito' then
    -- baixa total (Kadu, 01/12): o crédito inteiro de uma vez
    if p_valor is not null and round(p_valor, 2) <> round(k.saldo_credito, 2) then
      raise exception 'a baixa é do vale inteiro: abata R$ % de uma vez', replace(to_char(k.saldo_credito, 'FM999990.00'), '.', ',');
    end if;
    if coalesce(p_credito_alcool, false) and not coalesce(p_documento, false) then
      raise exception 'confira o documento com foto antes de baixar bebida alcoólica';
    end if;
    if k.saldo_credito > 0 then
      v_taxa := round(k.saldo_credito * (k.preco_pago / nullif(k.credito_total, 0)) * 0.10, 2);
      insert into vale_resgates (codigo_id, descricao, valor, taxa_servico_sugerida, usuario_id, usuario_nome, comanda_zig, documento_conferido)
      values (k.id, 'Crédito', round(k.saldo_credito, 2), v_taxa, p_uid, p_nome, v_comanda, coalesce(p_documento, false));
      v_n := 1;
    end if;
  else
    -- baixa total (Kadu, 01/12): se vieram itens, eles têm que cobrir tudo o que falta
    if p_itens is not null and jsonb_typeof(p_itens) = 'array' and jsonb_array_length(p_itens) > 0 then
      for s in select x.* from vale_codigo_saldos x where x.codigo_id = k.id and x.quantidade_usada < x.quantidade_total and not x.brinde loop
        select coalesce(sum((e->>'quantidade')::int), 0) into v_pedido
          from jsonb_array_elements(p_itens) e where (e->>'saldo_id')::uuid = s.id;
        if v_pedido < s.quantidade_total - s.quantidade_usada then
          raise exception 'a baixa é do vale inteiro: marque tudo o que falta (% de %)', s.quantidade_total - s.quantidade_usada, s.descricao;
        end if;
      end loop;
    end if;
    if not coalesce(p_documento, false) and exists (select 1 from vale_codigo_saldos x where x.codigo_id = k.id
         and x.quantidade_usada < x.quantidade_total and x.tem_alcool) then
      raise exception 'confira o documento com foto antes de baixar bebida alcoólica';
    end if;
  end if;

  -- tudo o que falta nos itens (no crédito, só o brinde) sai nesta baixa
  for s in select x.* from vale_codigo_saldos x where x.codigo_id = k.id and x.quantidade_usada < x.quantidade_total order by x.ordem for update loop
    v_resta := s.quantidade_total - s.quantidade_usada;
    update vale_codigo_saldos set quantidade_usada = quantidade_total where id = s.id;
    v_taxa := case when s.brinde then 0 else round(coalesce(s.valor_cardapio, 0) * v_resta * v_fator * 0.10, 2) end;
    insert into vale_resgates (codigo_id, saldo_id, descricao, quantidade, taxa_servico_sugerida, usuario_id, usuario_nome, comanda_zig, documento_conferido)
    values (k.id, s.id, s.descricao, v_resta, v_taxa, p_uid, p_nome, v_comanda, coalesce(p_documento, false));
    v_n := v_n + 1;
  end loop;

  if v_n = 0 then raise exception 'este vale não tem mais nada para usar'; end if;
  update vale_codigos set atualizado_em = now(), aberto_em = coalesce(aberto_em, now()), status = 'resgatado',
         saldo_credito = case when pr.tipo = 'credito' then 0 else saldo_credito end
   where id = k.id;
  return fn_vale_resgate_ler_exec(k.codigo);
end $function$;

create or replace function public.fn_vale_resgatar(p_codigo text, p_itens jsonb, p_valor numeric, p_comanda text,
  p_documento boolean, p_credito_alcool boolean default false)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
begin
  if not fn_vale_pode(false) then raise exception 'sem acesso ao resgate de vales'; end if;
  return fn_vale_resgatar_exec(p_codigo, p_itens, p_valor, p_comanda, p_documento, p_credito_alcool,
                               fn_usuario_sistema_id(), fn_vale_usuario_nome());
end $function$;

revoke all on function public.fn_vale_resgate_ler_exec(text) from public, anon, authenticated;
revoke all on function public.fn_vale_resgatar_exec(text, jsonb, numeric, text, boolean, boolean, uuid, text) from public, anon, authenticated;

-- ───────────── permissão: gerente da noite, gerente geral e dono ─────────────
insert into agente_permissoes (papel, acao, modo) values
  ('gerente_noite', 'vales', 'direto'), ('gerente_geral', 'vales', 'direto'), ('dono', 'vales', 'direto')
on conflict do nothing;

-- ───────────── o que o robô chama ─────────────
-- p_op 'ler':    {codigo} ou {cpf} (11 números) → o vale (sem dado pessoal além do nome curto do titular) ou a lista do CPF
-- p_op 'baixar': {codigo, documento_conferido, alcool_na_conta, comanda} → baixa de tudo, em nome da pessoa
create or replace function public.fn_agente_vale(p_pessoa uuid, p_op text, p_args jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_e agente_equipe;
  v_ensaio boolean := coalesce((fn_agente_cfg('modo_ensaio') #>> '{}')::boolean, true);
  v_quem text;
  v_cpf text := regexp_replace(coalesce(p_args->>'cpf', ''), '\D', '', 'g');
  v_v jsonb; v_faltam jsonb; v_alc boolean; v_motivo text; v_r jsonb; v_novos jsonb;
begin
  select * into v_e from agente_equipe where id = p_pessoa and ativo;
  if not found then return jsonb_build_object('status', 'erro', 'motivo', 'Pessoa não cadastrada ou inativa.'); end if;
  if not exists (select 1 from agente_permissoes where papel = v_e.papel and acao = 'vales') then
    return jsonb_build_object('status', 'negado', 'motivo', 'O seu papel não permite mexer em vale.');
  end if;
  v_quem := v_e.nome || ' (WhatsApp)';

  if p_op = 'ler' and v_cpf <> '' then
    if length(v_cpf) <> 11 then return jsonb_build_object('status', 'erro', 'motivo', 'O CPF tem que ter 11 números.'); end if;
    return jsonb_build_object('status', 'ok', 'vales', coalesce((
      select jsonb_agg(jsonb_build_object('codigo', k.codigo, 'produto', pr.nome, 'titular', fn_vale_nome_curto(k.titular_nome),
               'validade', k.validade, 'situacao', case when k.status = 'parcial' and fn_vale_fechado(k.aberto_em) then 'resgatado'
                                                       else fn_vale_status_exibido(k.status, k.validade) end)
               order by (k.status in ('ativo', 'parcial') and k.validade >= fn_vale_hoje()) desc, k.validade, k.codigo)
        from vale_codigos k join vale_produtos pr on pr.id = k.produto_id join vale_pedidos p on p.id = k.pedido_id
       where (k.titular_cpf = v_cpf or p.cpf = v_cpf) and p.status = 'pago'), '[]'::jsonb));
  end if;

  if p_op not in ('ler', 'baixar') then return jsonb_build_object('status', 'erro', 'motivo', 'Operação desconhecida.'); end if;
  if btrim(coalesce(p_args->>'codigo', '')) = '' then
    return jsonb_build_object('status', 'erro', 'motivo', 'Falta o código do vale (DIT-XXXX-XXXX) ou o CPF completo do cliente.');
  end if;

  v_v := fn_vale_resgate_ler_exec(p_args->>'codigo');
  if not (v_v->>'encontrado')::boolean then
    return jsonb_build_object('status', 'erro', 'motivo', 'Nenhum vale com o código ' || (v_v->>'codigo') || '. Confira o código na foto.');
  end if;
  v_faltam := coalesce((select jsonb_agg(jsonb_build_object('item', s->>'descricao', 'quantidade', (s->>'total')::int - (s->>'usado')::int,
                          'alcool', (s->>'tem_alcool')::boolean, 'brinde', (s->>'brinde')::boolean))
                          from jsonb_array_elements(v_v->'saldos') s where (s->>'usado')::int < (s->>'total')::int), '[]'::jsonb);
  v_alc := exists (select 1 from jsonb_array_elements(v_faltam) f where (f->>'alcool')::boolean);
  v_motivo := case
    when v_v->>'status' = 'estornado' then 'Este vale foi cancelado e o valor devolvido.'
    when v_v->>'status' = 'vencido' then 'Este vale venceu em ' || to_char((v_v->>'validade')::date, 'DD/MM/YYYY') || '.'
    when (v_v->>'fechado')::boolean then 'Este vale já foi usado na noite de ' || to_char(fn_vale_noite((v_v->>'aberto_em')::timestamptz), 'DD/MM') || ': o que sobrou não vale mais.'
    when v_v->>'status' = 'resgatado' then 'Este vale já foi todo usado.'
    when (v_v->>'trava_happy_hour')::boolean and (v_v->>'happy_hour_agora')::boolean then 'Produto com chopp não vale no happy hour: libera às ' || (v_v->>'happy_hour_fim') || '.'
  end;

  if p_op = 'ler' then
    return jsonb_build_object('status', 'ok', 'codigo', v_v->>'codigo', 'produto', v_v->>'produto', 'tipo', v_v->>'tipo',
      'titular', v_v->>'titular', 'validade', v_v->>'validade', 'situacao', v_v->>'status',
      'credito_a_abater', case when v_v->>'tipo' = 'credito' then (v_v->>'saldo_credito')::numeric end,
      'sai_na_baixa', v_faltam, 'tem_alcool', v_alc, 'pode_baixar', v_motivo is null, 'motivo', v_motivo,
      'ja_usado', coalesce((select jsonb_agg(jsonb_build_object('item', r->>'descricao', 'quantidade', r->>'quantidade', 'valor', r->>'valor',
                    'quem', r->>'quem', 'quando', to_char((r->>'quando')::timestamptz at time zone 'America/Cuiaba', 'DD/MM HH24:MI')))
                    from jsonb_array_elements(v_v->'resgates') r where not (r->>'desfeito')::boolean), '[]'::jsonb));
  end if;

  -- baixar
  if v_motivo is not null then return jsonb_build_object('status', 'erro', 'motivo', v_motivo); end if;
  if v_alc and not coalesce((p_args->>'documento_conferido')::boolean, false) then
    return jsonb_build_object('status', 'erro', 'motivo', 'Tem bebida alcoólica: confira o documento com foto do titular antes da baixa.');
  end if;
  if v_ensaio then
    return jsonb_build_object('status', 'ensaio', 'codigo', v_v->>'codigo', 'produto', v_v->>'produto', 'sai_na_baixa', v_faltam,
                              'credito_a_abater', case when v_v->>'tipo' = 'credito' then (v_v->>'saldo_credito')::numeric end);
  end if;
  begin
    v_r := fn_vale_resgatar_exec(v_v->>'codigo', null, null, coalesce(nullif(btrim(p_args->>'comanda'), ''), 'Baixa pelo WhatsApp'),
                                 coalesce((p_args->>'documento_conferido')::boolean, false),
                                 coalesce((p_args->>'alcool_na_conta')::boolean, false), null, v_quem);
  exception when others then
    return jsonb_build_object('status', 'erro', 'motivo', sqlerrm);
  end;
  select coalesce(jsonb_agg(jsonb_build_object('item', r.descricao, 'quantidade', r.quantidade, 'valor', r.valor) order by r.criado_em, r.descricao), '[]'::jsonb)
    into v_novos from vale_resgates r where r.codigo_id = (v_v->>'id')::uuid and r.criado_em = now() and r.desfeito_em is null;
  v_r := jsonb_build_object('codigo', v_v->>'codigo', 'produto', v_v->>'produto', 'titular', v_v->>'titular', 'baixado', v_novos,
           'taxa_10', (select coalesce(sum(r.taxa_servico_sugerida), 0) from vale_resgates r where r.codigo_id = (v_v->>'id')::uuid and r.criado_em = now()),
           'zig', 'Lance na ZIG no botão VALE PRÉ-PAGO e feche com a forma Voucher pré-pago.');
  insert into agente_gerente_log (equipe_id, pessoa_nome, operacao, args, resultado)
  values (p_pessoa, v_quem, 'vale_baixar', p_args - 'cpf', v_r);
  return jsonb_build_object('status', 'feito') || v_r;
end $$;

revoke all on function public.fn_agente_vale(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function public.fn_agente_vale(uuid, text, jsonb) to service_role;
