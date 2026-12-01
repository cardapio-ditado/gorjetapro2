-- Vale Ditado (Kadu, 01/12/2026)
-- 1. Baixa sempre total: o vale é usado inteiro numa baixa só (itens, brinde e crédito). Não existe baixa parcial.
--    A função continua com a mesma assinatura (a tela antiga do resgate segue funcionando até publicar a nova):
--    ela só aceita a baixa se o que veio cobre tudo o que falta; a tela nova manda tudo.
-- 2. Busca por CPF:
--    - equipe do resgate: CPF completo lista os vales daquela pessoa (fn_vale_resgate_buscar_cpf);
--    - cliente em /vale/consultar: CPF completo + data de nascimento da compra lista os vales que ele comprou
--      (fn_vale_consultar_cpf), com no máximo 5 erros por CPF por hora (vale_consulta_falhas, só o resumo do CPF).

-- ───────────── 1. baixa total ─────────────
create or replace function public.fn_vale_resgatar(p_codigo text, p_itens jsonb, p_valor numeric, p_comanda text,
  p_documento boolean, p_credito_alcool boolean default false)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare
  k vale_codigos%rowtype; pr vale_produtos%rowtype; s record;
  v_uid uuid := fn_usuario_sistema_id(); v_nome text := fn_vale_usuario_nome(); v_taxa numeric; v_n integer := 0;
  v_fator numeric; v_resta integer; v_pedido integer; v_comanda text := nullif(btrim(coalesce(p_comanda, '')), '');
begin
  if not fn_vale_pode(false) then raise exception 'sem acesso ao resgate de vales'; end if;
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
      values (k.id, 'Crédito', round(k.saldo_credito, 2), v_taxa, v_uid, v_nome, v_comanda, coalesce(p_documento, false));
      v_n := 1;
    end if;
  else
    -- baixa total (Kadu, 01/12): se a tela mandou itens, eles têm que cobrir tudo o que falta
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
    values (k.id, s.id, s.descricao, v_resta, v_taxa, v_uid, v_nome, v_comanda, coalesce(p_documento, false));
    v_n := v_n + 1;
  end loop;

  if v_n = 0 then raise exception 'este vale não tem mais nada para usar'; end if;
  update vale_codigos set atualizado_em = now(), aberto_em = coalesce(aberto_em, now()), status = 'resgatado',
         saldo_credito = case when pr.tipo = 'credito' then 0 else saldo_credito end
   where id = k.id;
  return fn_vale_resgate_ler(k.codigo);
end $function$;

-- ───────────── 2a. equipe: busca pelo CPF completo ─────────────
create or replace function public.fn_vale_resgate_buscar_cpf(p_cpf text)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
declare v_cpf text := regexp_replace(coalesce(p_cpf, ''), '\D', '', 'g');
begin
  if not fn_vale_pode(false) then raise exception 'sem acesso ao resgate de vales'; end if;
  if length(v_cpf) <> 11 then raise exception 'digite o CPF completo (11 números)'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('codigo', k.codigo, 'produto', pr.nome, 'titular', fn_vale_nome_curto(k.titular_nome),
             'validade', k.validade, 'status', case when k.status = 'parcial' and fn_vale_fechado(k.aberto_em) then 'resgatado'
                                                    else fn_vale_status_exibido(k.status, k.validade) end)
             order by (k.status in ('ativo', 'parcial') and k.validade >= fn_vale_hoje()) desc, k.validade, k.codigo)
      from vale_codigos k join vale_produtos pr on pr.id = k.produto_id join vale_pedidos p on p.id = k.pedido_id
     where (k.titular_cpf = v_cpf or p.cpf = v_cpf) and p.status = 'pago'), '[]'::jsonb);
end $function$;
revoke all on function public.fn_vale_resgate_buscar_cpf(text) from public, anon;
grant execute on function public.fn_vale_resgate_buscar_cpf(text) to authenticated;

-- ───────────── 2b. cliente: CPF completo + data de nascimento ─────────────
create table if not exists public.vale_consulta_falhas (
  id bigint generated always as identity primary key,
  chave text not null,              -- resumo (sha256) do CPF, nunca o CPF
  criado_em timestamptz not null default now()
);
create index if not exists vale_consulta_falhas_chave on public.vale_consulta_falhas (chave, criado_em);
alter table public.vale_consulta_falhas enable row level security;
revoke all on public.vale_consulta_falhas from anon, authenticated;

create or replace function public.fn_vale_consultar_cpf(p_cpf text, p_nascimento date)
returns jsonb language plpgsql volatile security definer set search_path to 'public', 'extensions' as $function$
declare
  v_cpf text := regexp_replace(coalesce(p_cpf, ''), '\D', '', 'g');
  v_chave text; v_vales jsonb;
begin
  if length(v_cpf) <> 11 or p_nascimento is null then return jsonb_build_object('ok', false, 'motivo', 'dados'); end if;
  v_chave := encode(digest('vale-consulta:' || v_cpf, 'sha256'), 'hex');
  delete from vale_consulta_falhas where criado_em < now() - interval '1 day';
  if (select count(*) from vale_consulta_falhas where chave = v_chave and criado_em > now() - interval '1 hour') >= 5 then
    return jsonb_build_object('ok', false, 'motivo', 'bloqueado');
  end if;
  select jsonb_agg(fn_vale_codigo_json(k.id) order by p.pago_em desc, k.codigo) into v_vales
    from vale_pedidos p join vale_codigos k on k.pedido_id = p.id
   where p.cpf = v_cpf and p.data_nascimento = p_nascimento and p.status = 'pago';
  if v_vales is null then
    insert into vale_consulta_falhas (chave) values (v_chave);
    return jsonb_build_object('ok', false, 'motivo', 'nao_achou');
  end if;
  return jsonb_build_object('ok', true, 'vales', v_vales);
end $function$;
revoke all on function public.fn_vale_consultar_cpf(text, date) from public;
grant execute on function public.fn_vale_consultar_cpf(text, date) to anon, authenticated;
