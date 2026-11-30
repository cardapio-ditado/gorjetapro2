-- Agente do gerente, etapa 2 (Kadu, 28/11/2026): extras e ponto pelo WhatsApp.
--   Gilberto (gerente_noite): lançar diária (pessoa do cadastro, valor da tabela), links do ponto, ver quem chegou,
--   confirmar presença (só com chegada e saída pelo link), marcar falta e pedir liberação ao Kadu.
--   Kadu (dono): recebe o pedido de liberação no WhatsApp e libera ou recusa por lá.
--   Lembrete às 2h com os extras da noite que ainda faltam confirmar.
-- As funções do ponto que já existem são usadas sem mudança: o agente age com o login do sistema ligado à pessoa
-- (agente_equipe.usuario_id), então permissão e nome gravado são os da própria pessoa. Pagamento fica de fora.

insert into agente_permissoes (papel, acao, modo) values
  ('gerente_noite', 'extras', 'direto'), ('dono', 'extras', 'direto'), ('dono', 'liberar', 'direto')
on conflict do nothing;

-- Gilberto: liga o cadastro do agente ao login dele no sistema
update agente_equipe set usuario_id = '157d9179-7ae4-4159-84be-8759c839a0d7'
 where id = '3b53d13e-1f17-4ed4-b586-73b5001dd242' and usuario_id is null;

insert into agente_config (chave, valor) values ('site_url', '"https://www.ditado.org"'::jsonb)
on conflict (chave) do nothing;

-- Mensagem do agente para uma pessoa da equipe (fora da janela de 24 h vira aviso "Ver").
create or replace function public.fn_agente_avisar(p_equipe uuid, p_texto text)
returns void language sql security definer set search_path = public as $$
  insert into agente_mensagens (equipe_id, telefone, jid, direcao, tipo, texto, status)
  select e.id, e.telefone,
         (select m.jid from agente_mensagens m where m.equipe_id = e.id and m.direcao = 'entrada' and m.jid is not null order by m.id desc limit 1),
         'saida', 'texto', p_texto, 'pendente_envio'
    from agente_equipe e where e.id = p_equipe and e.ativo and e.telefone is not null
$$;

-- Age com o login do sistema ligado à pessoa do agente (só dentro desta transação).
create or replace function public.fn_agente_como_usuario(p_equipe uuid)
returns boolean language plpgsql security definer set search_path = public as $$
declare v_auth uuid;
begin
  select u.auth_user_id into v_auth from agente_equipe e join usuarios_sistema u on u.id = e.usuario_id
   where e.id = p_equipe and e.ativo and u.ativo;
  if v_auth is null then return false; end if;
  perform set_config('request.jwt.claim.sub', v_auth::text, true);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_auth, 'role', 'authenticated')::text, true);
  return true;
end $$;

-- Diárias de uma noite com a situação do ponto
create or replace function public.fn_agente_extras_noite(p_data date)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'diaria_id', f.id, 'nome', coalesce(p.nome, f.nome), 'funcao', f.funcao_temporaria, 'setor', f.setor,
           'valor', f.valor_diaria, 'presenca', f.presenca, 'pago', coalesce(f.valor_pago, 0) > 0,
           'usa_ponto', f.data_trabalho >= c.inicio,
           'link_enviado', pt.link_enviado_em is not null,
           'chegada', to_char(pt.entrada_em at time zone 'America/Cuiaba', 'HH24:MI'),
           'saida', to_char(pt.saida_em at time zone 'America/Cuiaba', 'HH24:MI'),
           'outro_celular', coalesce(pt.dispositivo_alerta, false),
           'confirmado_por', pt.confirmado_por, 'liberacao', pt.liberacao_status)
           order by f.setor, coalesce(p.nome, f.nome)), '[]'::jsonb)
    from extras_freelancers f
    left join extras_pessoas p on p.id = f.pessoa_id
    left join extras_ponto pt on pt.diaria_id = f.id
    cross join extras_ponto_config c
   where f.data_trabalho = p_data and coalesce(f.status_pagamento, '') <> 'cancelado'
$$;

create or replace function public.fn_agente_extras(p_pessoa uuid, p_op text, p_args jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_e agente_equipe;
  v_acao text := case when p_op in ('liberacoes', 'decidir') then 'liberar' else 'extras' end;
  v_ensaio boolean := coalesce((fn_agente_cfg('modo_ensaio') #>> '{}')::boolean, true);
  v_hoje date := fn_livro_data_noite();
  v_data date;
  v_t extras_tipos;
  v_d extras_freelancers;
  v_pt extras_ponto;
  v_setor text; v_motivo text;
  v_id uuid; v_pid text;
  v_lista jsonb := '[]'::jsonb;
  v_links jsonb := '[]'::jsonb;
  v_r jsonb;
  v_q text;
  v_site text := coalesce(fn_agente_cfg('site_url') #>> '{}', 'https://www.ditado.org');
  p record;
begin
  select * into v_e from agente_equipe where id = p_pessoa and ativo;
  if not found then return jsonb_build_object('status', 'erro', 'motivo', 'Pessoa não cadastrada ou inativa.'); end if;
  if not exists (select 1 from agente_permissoes where papel = v_e.papel and acao = v_acao) then
    return jsonb_build_object('status', 'negado', 'motivo', 'O seu papel não permite esta ação.');
  end if;
  if not fn_agente_como_usuario(p_pessoa) then
    return jsonb_build_object('status', 'erro', 'motivo', 'O seu WhatsApp não está ligado a um login do sistema. Fale com o Kadu.');
  end if;
  begin
    v_data := coalesce(nullif(p_args->>'data', '')::date, v_hoje);
  exception when others then
    return jsonb_build_object('status', 'erro', 'motivo', 'Data inválida. Use AAAA-MM-DD.');
  end;

  -- Busca no cadastro: pessoas (pelo nome) e tipos de extra com o valor da tabela
  if p_op = 'cadastros' then
    v_q := btrim(coalesce(p_args->>'texto', ''));
    return jsonb_build_object(
      'pessoas', coalesce((
        select jsonb_agg(jsonb_build_object('pessoa_id', x.id, 'nome', x.nome, 'tipo_padrao', t.nome,
                 'valor', coalesce(nullif(x.valor_diaria, 0), t.valor_diaria)) order by x.nome)
          from (select * from extras_pessoas x where x.ativo and x.juntado_com is null and v_q <> ''
                   and (select bool_and(lower(unaccent(x.nome)) like '%' || w || '%')
                          from unnest(regexp_split_to_array(lower(unaccent(v_q)), '\s+')) w)
                 order by x.nome limit 8) x
          left join extras_tipos t on t.id = x.tipo_id), '[]'::jsonb),
      'tipos', coalesce((select jsonb_agg(jsonb_build_object('tipo_id', t.id, 'nome', t.nome, 'setor', t.setor, 'valor', t.valor_diaria)
                                  order by t.ordem, t.nome) from extras_tipos t where t.ativo), '[]'::jsonb),
      'setores', jsonb_build_array('Salão', 'Bar', 'Cozinha', 'Recepção', 'Segurança', 'Limpeza', 'Estoque', 'Eventos', 'Outros'),
      'motivos', jsonb_build_array('Movimento alto', 'Evento', 'Cobrir falta', 'Cobrir folga ou férias', 'Feijoada', 'Outro'));
  end if;

  if p_op = 'situacao' then
    return jsonb_build_object('data', v_data, 'diarias', fn_agente_extras_noite(v_data));
  end if;

  -- Lança uma diária por pessoa, com o valor da tabela (o da pessoa ou, sem ele, o do tipo)
  if p_op = 'lancar' then
    if v_data < v_hoje or v_data > v_hoje + 14 then
      return jsonb_build_object('status', 'erro', 'motivo', 'Pelo WhatsApp só dá para lançar de hoje até 14 dias à frente.');
    end if;
    select * into v_t from extras_tipos where id = nullif(p_args->>'tipo_id', '')::uuid and ativo;
    if not found then return jsonb_build_object('status', 'erro', 'motivo', 'Tipo de extra não encontrado.'); end if;
    v_setor := coalesce(nullif(p_args->>'setor', ''), v_t.setor);
    if v_setor is null or v_setor not in ('Salão', 'Bar', 'Cozinha', 'Recepção', 'Segurança', 'Limpeza', 'Estoque', 'Eventos', 'Outros') then
      return jsonb_build_object('status', 'erro', 'motivo', 'Setor inválido.');
    end if;
    v_motivo := p_args->>'motivo';
    if v_motivo is null or v_motivo not in ('Movimento alto', 'Evento', 'Cobrir falta', 'Cobrir folga ou férias', 'Feijoada', 'Outro') then
      return jsonb_build_object('status', 'erro', 'motivo', 'Diga o motivo do extra.');
    end if;
    if jsonb_typeof(p_args->'pessoas') is distinct from 'array' or jsonb_array_length(p_args->'pessoas') = 0 then
      return jsonb_build_object('status', 'erro', 'motivo', 'Falta a pessoa.');
    end if;
    for v_pid in select jsonb_array_elements_text(p_args->'pessoas') loop
      select x.*, coalesce(nullif(x.valor_diaria, 0), v_t.valor_diaria) as valor into p
        from extras_pessoas x where x.id = v_pid::uuid and x.ativo and x.juntado_com is null;
      if not found then return jsonb_build_object('status', 'erro', 'motivo', 'Pessoa não encontrada no cadastro de extras.'); end if;
      if coalesce(p.valor, 0) <= 0 then return jsonb_build_object('status', 'erro', 'motivo', 'Sem valor na tabela para ' || p.nome || '.'); end if;
      if not coalesce((p_args->>'dobrar')::boolean, false) and exists (
           select 1 from extras_freelancers f where f.pessoa_id = p.id and f.data_trabalho = v_data and coalesce(f.status_pagamento, '') <> 'cancelado') then
        return jsonb_build_object('status', 'ja_tem_diaria', 'nome', p.nome,
                                  'motivo', p.nome || ' já tem diária neste dia. Lançar de novo só se ele confirmar (dobrar).');
      end if;
      v_lista := v_lista || jsonb_build_object('pessoa_id', p.id, 'nome', p.nome, 'telefone', p.telefone, 'valor', p.valor);
    end loop;
    if v_ensaio then return jsonb_build_object('status', 'ensaio', 'diarias', v_lista); end if;

    for v_r in select * from jsonb_array_elements(v_lista) loop
      insert into extras_freelancers (nome, telefone, pessoa_id, tipo_id, funcao_temporaria, setor, valor_diaria, data_trabalho,
                                      horario_inicio, horario_fim, motivo_contratacao, pedido_por, observacoes, status_pagamento)
      values (v_r->>'nome', v_r->>'telefone', (v_r->>'pessoa_id')::uuid, v_t.id, v_t.nome, v_setor, (v_r->>'valor')::numeric, v_data,
              nullif(p_args->>'horario_inicio', '')::time, nullif(p_args->>'horario_fim', '')::time, v_motivo,
              coalesce(nullif(btrim(p_args->>'pedido_por'), ''), v_e.nome || ' (WhatsApp)'),
              nullif(btrim(coalesce(p_args->>'observacoes', '')), ''), 'pendente')
      returning id into v_id;
      if v_data >= (select inicio from extras_ponto_config) then
        v_links := v_links || (fn_extra_ponto_link(v_id) || jsonb_build_object('diaria_id', v_id));
      end if;
    end loop;
    insert into agente_gerente_log (equipe_id, pessoa_nome, operacao, args, resultado)
    values (p_pessoa, v_e.nome || ' (WhatsApp)', 'extras_lancar', p_args, jsonb_build_object('diarias', v_lista - 'telefone'));
    return jsonb_build_object('status', 'feito', 'data', v_data, 'tipo', v_t.nome, 'setor', v_setor,
                              'links', v_links, 'site', v_site);
  end if;

  -- Links do ponto das diárias previstas de uma noite (ou só das pedidas)
  if p_op = 'links' then
    for v_d in select f.* from extras_freelancers f
                where f.data_trabalho = v_data and f.presenca = 'prevista' and coalesce(f.status_pagamento, '') <> 'cancelado'
                  and f.data_trabalho >= (select inicio from extras_ponto_config)
                  and (jsonb_typeof(p_args->'diarias') is distinct from 'array'
                       or f.id::text in (select jsonb_array_elements_text(p_args->'diarias')))
    loop
      v_links := v_links || (fn_extra_ponto_link(v_d.id) || jsonb_build_object('diaria_id', v_d.id));
    end loop;
    return jsonb_build_object('status', 'feito', 'data', v_data, 'links', v_links, 'site', v_site);
  end if;

  if p_op in ('confirmar', 'faltou', 'pedir_liberacao', 'decidir') then
    select * into v_d from extras_freelancers where id = nullif(p_args->>'diaria_id', '')::uuid;
    if not found then return jsonb_build_object('status', 'erro', 'motivo', 'Diária não encontrada.'); end if;
    select * into v_pt from extras_ponto where diaria_id = v_d.id;
    v_r := jsonb_build_object('nome', coalesce((select nome from extras_pessoas where id = v_d.pessoa_id), v_d.nome),
                              'funcao', v_d.funcao_temporaria, 'data', to_char(v_d.data_trabalho, 'DD/MM'), 'valor', v_d.valor_diaria);
    if v_ensaio then return jsonb_build_object('status', 'ensaio') || v_r; end if;
    begin
      if p_op = 'confirmar' then
        perform fn_extra_confirmar(v_d.id, false, null, null);
      elsif p_op = 'faltou' then
        if v_d.presenca <> 'prevista' then raise exception 'Esta diária não está prevista (está %).', v_d.presenca; end if;
        if coalesce(v_d.valor_pago, 0) > 0 then raise exception 'Diária já tem pagamento.'; end if;
        if v_pt.entrada_em is not null then
          raise exception 'Este extra marcou chegada pelo link às %. Falta só pelo sistema.', to_char(v_pt.entrada_em at time zone 'America/Cuiaba', 'HH24:MI');
        end if;
        update extras_freelancers set presenca = 'faltou' where id = v_d.id;
      elsif p_op = 'pedir_liberacao' then
        if v_pt.entrada_em is not null and v_pt.saida_em is not null then
          raise exception 'Este extra já tem chegada e saída pelo link: é só confirmar.';
        end if;
        perform fn_extra_pedir_liberacao(v_d.id, p_args->>'motivo', null);
      else
        if jsonb_typeof(p_args->'liberar') is distinct from 'boolean' then raise exception 'Diga se é para liberar ou recusar.'; end if;
        perform fn_extra_liberar(v_d.id, (p_args->>'liberar')::boolean, nullif(btrim(coalesce(p_args->>'obs', '')), ''), null);
      end if;
    exception when others then
      return jsonb_build_object('status', 'erro', 'motivo', sqlerrm) || v_r;
    end;
    insert into agente_gerente_log (equipe_id, pessoa_nome, operacao, args, resultado)
    values (p_pessoa, v_e.nome || ' (WhatsApp)', 'extras_' || p_op, p_args, v_r);
    return jsonb_build_object('status', 'feito') || v_r;
  end if;

  if p_op = 'liberacoes' then
    return jsonb_build_object('pendentes', coalesce((
      select jsonb_agg(jsonb_build_object('diaria_id', f.id, 'nome', coalesce(x.nome, f.nome), 'funcao', f.funcao_temporaria,
               'data', to_char(f.data_trabalho, 'DD/MM'), 'valor', f.valor_diaria, 'pedido_por', pt.liberacao_pedida_por,
               'motivo', pt.liberacao_motivo,
               'chegada', to_char(pt.entrada_em at time zone 'America/Cuiaba', 'HH24:MI'),
               'saida', to_char(pt.saida_em at time zone 'America/Cuiaba', 'HH24:MI')) order by f.data_trabalho, f.nome)
        from extras_ponto pt join extras_freelancers f on f.id = pt.diaria_id left join extras_pessoas x on x.id = f.pessoa_id
       where pt.liberacao_status = 'pendente'), '[]'::jsonb));
  end if;

  return jsonb_build_object('status', 'erro', 'motivo', 'Operação desconhecida.');
end $$;

-- Pedido de liberação: avisa o Kadu (papel dono) no WhatsApp. Decisão: avisa quem pediu, se tiver WhatsApp no agente.
create or replace function public.fn_extras_ponto_liberacao_avisar()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_d extras_freelancers; v_nome text; v_txt text; e record;
begin
  if new.liberacao_status is not distinct from old.liberacao_status then return new; end if;
  select * into v_d from extras_freelancers where id = new.diaria_id;
  v_nome := coalesce((select nome from extras_pessoas where id = v_d.pessoa_id), v_d.nome);
  v_txt := v_nome || ' (' || coalesce(v_d.funcao_temporaria, 'extra') || ', ' || to_char(v_d.data_trabalho, 'DD/MM') || ', '
           || 'R$ ' || replace(to_char(v_d.valor_diaria, 'FM999G990D00'), '.', ',') || ')';
  if new.liberacao_status = 'pendente' then
    v_txt := '🔓 Pedido de liberação de extra sem o ponto' || E'\n'
          || coalesce(new.liberacao_pedida_por, 'Alguém') || ' pediu para liberar a diária de ' || v_txt || '.' || E'\n'
          || 'Chegada pelo link: ' || coalesce(to_char(new.entrada_em at time zone 'America/Cuiaba', 'HH24:MI'), 'não') || ' · '
          || 'Saída: ' || coalesce(to_char(new.saida_em at time zone 'America/Cuiaba', 'HH24:MI'), 'não') || E'\n'
          || 'Motivo: ' || coalesce(new.liberacao_motivo, '-') || E'\n'
          || 'Responda "libera" ou "recusa" (com o motivo, se quiser).';
    for e in select q.id from agente_equipe q join agente_permissoes pe on pe.papel = q.papel and pe.acao = 'liberar'
              where q.ativo and q.telefone is not null loop
      perform fn_agente_avisar(e.id, v_txt);
    end loop;
  elsif old.liberacao_status = 'pendente' and new.liberacao_status in ('liberada', 'recusada') then
    v_txt := case when new.liberacao_status = 'liberada' then '✅ O Kadu liberou a diária de ' else '❌ O Kadu recusou a diária de ' end
          || v_txt || '.' || coalesce(' Obs.: ' || nullif(new.liberacao_obs, ''), '');
    for e in select q.id from agente_equipe q join usuarios_sistema u on u.id = q.usuario_id
              where q.ativo and q.telefone is not null and u.nome_completo = new.liberacao_pedida_por
                and u.nome_completo is distinct from new.liberacao_decidida_por loop
      perform fn_agente_avisar(e.id, v_txt);
    end loop;
  end if;
  return new;
end $$;

drop trigger if exists trg_extras_ponto_liberacao_avisar on public.extras_ponto;
create trigger trg_extras_ponto_liberacao_avisar after update of liberacao_status on public.extras_ponto
  for each row execute function fn_extras_ponto_liberacao_avisar();

-- Lembrete das 2h: extras da noite que ainda faltam confirmar
create or replace function public.fn_agente_extras_lembrete_enviar()
returns integer language plpgsql security definer set search_path = public as $$
declare
  v_cfg jsonb := fn_agente_cfg('resumo_gerente');
  v_d date := fn_livro_data_noite();
  v_dia text := (array['domingo','segunda','terça','quarta','quinta','sexta','sábado'])[extract(dow from v_d)::int + 1];
  v_txt text; x jsonb; n int := 0; e record;
begin
  if not coalesce((v_cfg->>'ativo')::boolean, false) then return 0; end if;
  if v_d < (select inicio from extras_ponto_config) then return 0; end if;
  for x in select r from jsonb_array_elements(fn_agente_extras_noite(v_d)) r where r->>'presenca' = 'prevista' loop
    v_txt := coalesce(v_txt, 'Extras da noite de ' || v_dia || ' ' || to_char(v_d, 'DD/MM') || ' ainda sem confirmar' || E'\n')
          || E'\n• ' || (x->>'nome') || coalesce(' · ' || (x->>'funcao'), '') || ': '
          || case when x->>'liberacao' = 'pendente' then 'esperando o Kadu liberar'
                  when x->>'chegada' is not null and x->>'saida' is not null then 'chegou ' || (x->>'chegada') || ', saiu ' || (x->>'saida') || ' → pode confirmar'
                  when x->>'chegada' is not null then 'chegou ' || (x->>'chegada') || ', falta marcar a saída no link'
                  else 'sem chegada pelo link' end;
    n := n + 1;
  end loop;
  if n = 0 then return 0; end if;
  v_txt := v_txt || E'\n\nO link vence às 6h. Responda "confirma" com o nome, ou "faltou". Sem o ponto, peça a liberação ao Kadu.';
  n := 0;
  for e in select q.id from agente_equipe q
            where q.ativo and q.telefone is not null
              and q.papel in (select jsonb_array_elements_text(coalesce(v_cfg->'papeis', '[]'::jsonb))) loop
    perform fn_agente_avisar(e.id, v_txt);
    n := n + 1;
  end loop;
  return n;
end $$;

-- Resumo das 16h: oferece os links do ponto
create or replace function public.fn_agente_gerente_resumo_texto(p_data date default null)
returns text language plpgsql stable security definer set search_path = public as $$
declare
  v_d date := coalesce(p_data, fn_livro_data_noite());
  v jsonb := fn_agente_gerente_noite(v_d);
  v_dia text := (array['domingo','segunda','terça','quarta','quinta','sexta','sábado'])[extract(dow from v_d)::int + 1];
  t text; x jsonb; n_res int; n_pes int;
begin
  t := 'Resumo da noite de ' || v_dia || ' ' || to_char(v_d, 'DD/MM') || E'\n';
  select count(*), coalesce(sum((r->>'pessoas')::int), 0) into n_res, n_pes
    from jsonb_array_elements(v->'reservas') r where r->>'situacao' = 'confirmada';

  t := t || E'\n*Reservas confirmadas* (' || n_res || ', ' || n_pes || ' pessoas)';
  if n_res = 0 then t := t || E'\n• nenhuma'; end if;
  for x in select r from jsonb_array_elements(v->'reservas') r where r->>'situacao' = 'confirmada' loop
    t := t || E'\n• ' || coalesce(x->>'horario', '?') || ' ' || coalesce(x->>'nome', '?') || ', ' || coalesce(x->>'pessoas', '?') || ' pessoas'
           || coalesce(' · ' || nullif(x->>'local', ''), '') || coalesce(' · ' || (x->>'obs'), '');
  end loop;

  if jsonb_array_length(v->'pre_reservas_pendentes') > 0 then
    t := t || E'\n\n*Pré-reservas esperando resposta* (' || jsonb_array_length(v->'pre_reservas_pendentes') || ')';
    for x in select r from jsonb_array_elements(v->'pre_reservas_pendentes') r loop
      t := t || E'\n• ' || (x->>'dia') || ' ' || coalesce(x->>'horario', '?') || ' ' || coalesce(x->>'nome', '?') || ', '
             || coalesce(x->>'pessoas', '?') || ' pessoas';
    end loop;
    t := t || E'\nResponda "confirmar" ou "recusar" com o nome que eu faço.';
  end if;

  if jsonb_array_length(v->'eventos') > 0 then
    t := t || E'\n\n*Eventos*';
    for x in select r from jsonb_array_elements(v->'eventos') r loop
      t := t || E'\n• ' || coalesce(x->>'hora' || ' ', '') || coalesce(x->>'nome', '?') || coalesce(', ' || (x->>'pessoas') || ' pessoas', '');
    end loop;
  end if;

  t := t || E'\n\n*Extras escalados* (' || jsonb_array_length(v->'extras') || ')';
  if jsonb_array_length(v->'extras') = 0 then t := t || E'\n• nenhum'; end if;
  for x in select r from jsonb_array_elements(v->'extras') r loop
    t := t || E'\n• ' || coalesce(x->>'nome', '?') || coalesce(' · ' || nullif(x->>'funcao', ''), '');
  end loop;
  if jsonb_array_length(v->'extras') > 0 and v_d >= (select inicio from extras_ponto_config) then
    t := t || E'\nQuer os links do ponto? Responda "links" que eu mando o de cada um.';
  end if;

  t := t || E'\n\n*Shows*';
  if jsonb_array_length(v->'shows') = 0 then t := t || E'\n• nenhum'; end if;
  for x in select r from jsonb_array_elements(v->'shows') r loop
    t := t || E'\n• ' || coalesce(x->>'inicio', '?') || coalesce(' às ' || (x->>'fim'), '') || ' ' || coalesce(x->>'nome', '?');
  end loop;
  return t;
end $$;

revoke execute on function public.fn_agente_avisar(uuid, text), public.fn_agente_como_usuario(uuid),
  public.fn_agente_extras_noite(date), public.fn_agente_extras(uuid, text, jsonb), public.fn_agente_extras_lembrete_enviar(),
  public.fn_extras_ponto_liberacao_avisar() from public, anon, authenticated;
grant execute on function public.fn_agente_avisar(uuid, text), public.fn_agente_como_usuario(uuid),
  public.fn_agente_extras_noite(date), public.fn_agente_extras(uuid, text, jsonb), public.fn_agente_extras_lembrete_enviar()
  to service_role;

-- 2h em Cuiabá = 6h UTC
select cron.schedule('agente-extras-lembrete', '0 6 * * *', $$select public.fn_agente_extras_lembrete_enviar()$$);
