-- Extras (Kadu, 30/11/2026, opção B): a conta a pagar volta a nascer quando a diária é lançada no controle,
-- como era antes de 28/11. Baixa do controle (módulo) e baixa do financeiro (Contas a Pagar) continuam separadas.
-- O ponto com GPS fica EM ESPERA: extras_ponto_config.inicio vai para 31/12/2099 (era 28/11/2026). Com isso
-- deixam de valer a trava de presença, a trava de pagamento só com diária confirmada e o link do ponto.
-- Para religar o ponto: voltar o inicio para a data desejada (a conta continua nascendo no lançamento).
-- As 10 diárias de 28 e 29/11 que ficaram sem conta (R$ 2.470) ganham a conta agora.
-- Conferência: fluxo de caixa e total pago não mudam; contas a pagar sobem exatamente o valor dessas diárias.

create or replace function public.fn_extra_conta_pagar()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_forn uuid;
  v_cat uuid;
  v_nome text;
  v_desc text;
begin
  if not new.gera_conta or coalesce(new.valor_diaria, 0) <= 0 then return new; end if;

  if new.status_pagamento = 'cancelado' then
    if new.conta_pagar_id is not null then
      delete from contas_pagar where id = new.conta_pagar_id and coalesce(valor_pago, 0) = 0;
      if not found then return new; end if;
      new.conta_pagar_id := null;
    end if;
    return new;
  end if;

  if new.pessoa_id is not null then
    select fornecedor_id, nome into v_forn, v_nome from extras_pessoas where id = new.pessoa_id;
  end if;
  v_nome := coalesce(v_nome, new.nome);
  if v_forn is null then
    select id into v_forn from fornecedores
     where lower(unaccent(btrim(nome))) = lower(unaccent(btrim(v_nome))) and tipo in ('extra', 'rh') and status = 'ativo' limit 1;
    if v_forn is null then
      insert into fornecedores (nome, telefone, status, tipo, observacoes)
      values (v_nome, new.telefone, 'ativo', 'extra', 'Extra (diarista), cadastrado pelo modulo Extras')
      returning id into v_forn;
    end if;
    if new.pessoa_id is not null then update extras_pessoas set fornecedor_id = v_forn where id = new.pessoa_id; end if;
  end if;

  select categoria_financeira_id into v_cat from extras_tipos where id = new.tipo_id;
  v_cat := coalesce(v_cat, '6f030239-f3df-4ecd-a5c6-2aaa3992669b');
  v_desc := 'Extra: ' || v_nome || ' - ' || coalesce(new.funcao_temporaria, '') || ' - ' || to_char(new.data_trabalho, 'DD/MM/YYYY');

  if new.conta_pagar_id is null then
    insert into contas_pagar (fornecedor_id, descricao, categoria_id, valor_total, valor_original, valor_final, valor_pago,
                              data_vencimento, data_emissao, status, tipo_pagamento, origem_modulo, origem_id)
    values (v_forn, v_desc, v_cat, new.valor_diaria, new.valor_diaria, new.valor_diaria, 0,
            new.data_trabalho, current_date, 'em_aberto', 'unica', 'outros', new.id)
    returning id into new.conta_pagar_id;
  else
    update contas_pagar
       set fornecedor_id = v_forn, descricao = v_desc, categoria_id = v_cat,
           valor_total = new.valor_diaria, valor_original = new.valor_diaria, valor_final = new.valor_diaria,
           data_vencimento = new.data_trabalho, atualizado_em = now()
     where id = new.conta_pagar_id;
  end if;
  return new;
end $$;

do $$
declare
  a_fluxo numeric; a_cp numeric; a_pago numeric; a_n int;
  d_fluxo numeric; d_cp numeric; d_pago numeric; d_n int;
  v_esperado numeric;
  v_ids uuid[];
begin
  select array_agg(id), coalesce(sum(valor_diaria), 0) into v_ids, v_esperado
    from extras_freelancers
   where data_trabalho >= '2026-11-28' and conta_pagar_id is null and gera_conta
     and coalesce(valor_diaria, 0) > 0 and status_pagamento <> 'cancelado' and coalesce(presenca, '') <> 'faltou';

  select coalesce(sum(valor), 0) into a_fluxo from fluxo_caixa;
  select coalesce(sum(valor_total), 0), coalesce(sum(valor_pago), 0), count(*) into a_cp, a_pago, a_n from contas_pagar;

  update extras_ponto_config set inicio = '2099-12-31';
  update extras_freelancers set valor_diaria = valor_diaria where id = any (coalesce(v_ids, '{}'));

  select coalesce(sum(valor), 0) into d_fluxo from fluxo_caixa;
  select coalesce(sum(valor_total), 0), coalesce(sum(valor_pago), 0), count(*) into d_cp, d_pago, d_n from contas_pagar;

  if d_fluxo <> a_fluxo then raise exception 'Fluxo de caixa mudou (% -> %). Nada foi feito.', a_fluxo, d_fluxo; end if;
  if d_pago <> a_pago then raise exception 'Total pago mudou (% -> %). Nada foi feito.', a_pago, d_pago; end if;
  if d_cp - a_cp <> v_esperado or d_n - a_n <> coalesce(array_length(v_ids, 1), 0) then
    raise exception 'Contas a pagar mudaram diferente do esperado (+% em % contas; esperado +% em %). Nada foi feito.',
      d_cp - a_cp, d_n - a_n, v_esperado, coalesce(array_length(v_ids, 1), 0);
  end if;
  if exists (select 1 from extras_freelancers where id = any (coalesce(v_ids, '{}')) and conta_pagar_id is null) then
    raise exception 'Alguma diária ficou sem conta. Nada foi feito.';
  end if;
  raise notice 'OK: % contas criadas, R$ %', coalesce(array_length(v_ids, 1), 0), v_esperado;
end $$;
