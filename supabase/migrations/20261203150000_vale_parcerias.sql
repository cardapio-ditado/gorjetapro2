-- Vale de parceria (03/12/2026): o Kadu fechou com o Grupo Gazeta 4 vales de R$ 150 por semana.
-- É o mesmo Vale Ditado de crédito (código DIT-XXXX-XXXX, QR, baixa total numa visita só na tela de resgate
-- e pelo robô), só que de cortesia: não tem pedido nem pagamento, nasce de um lote gerado pelo gerente no
-- admin (/vales, aba Parcerias). Sem titular: vale para quem levar o código. Validade de 30 dias,
-- qualquer dia e hora (sem trava de happy hour). Não entra em receita, venda nem financeiro.

-- ───────────── produto de parceria (fora da vitrine: ativo = false e categoria própria) ─────────────
alter table vale_produtos drop constraint vale_produtos_categoria_check;
alter table vale_produtos add constraint vale_produtos_categoria_check
  check (categoria = any (array['chopp', 'kits', 'drinks', 'familia', 'credito', 'parceria']));

insert into vale_produtos (slug, nome, composicao_texto, preco_de, preco_por, tipo, credito_valor, tem_alcool,
                           trava_happy_hour, lote_total, limite_por_cpf, ordem, categoria, ativo)
values ('parceria-gazeta', 'Vale Grupo Gazeta', 'R$ 150 para consumir no cardápio. Cortesia do Grupo Gazeta.',
        150, 150, 'credito', 150, false, false, 0, 1, 900, 'parceria', false)
on conflict (slug) do nothing;

-- ───────────── lotes ─────────────
create table if not exists vale_parcerias_lotes (
  id uuid primary key default gen_random_uuid(),
  produto_id uuid not null references vale_produtos(id),
  parceiro text not null,
  quantidade integer not null check (quantidade between 1 and 20),
  validade date not null,
  token_publico text not null unique,
  criado_por uuid,
  criado_por_nome text,
  criado_em timestamptz not null default now()
);
alter table vale_parcerias_lotes enable row level security;
revoke all on vale_parcerias_lotes from anon, authenticated;

alter table vale_codigos alter column pedido_id drop not null;
alter table vale_codigos alter column titular_cpf drop not null;
alter table vale_codigos add column if not exists lote_id uuid references vale_parcerias_lotes(id);
alter table vale_codigos add constraint vale_codigos_origem_check check (pedido_id is not null or lote_id is not null);
alter table vale_codigos add constraint vale_codigos_cpf_origem_check check (titular_cpf is not null or lote_id is not null);
create index if not exists vale_codigos_lote_idx on vale_codigos (lote_id) where lote_id is not null;

-- ───────────── titular: no vale de parceria aparece inteiro ("Ouvinte Grupo Gazeta") ─────────────
create or replace function public.fn_vale_codigo_json(p_codigo_id uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'codigo', k.codigo, 'produto', pr.nome, 'slug', pr.slug, 'tipo', pr.tipo,
    'titular', case when k.lote_id is not null then k.titular_nome else fn_vale_nome_curto(k.titular_nome) end,
    'validade', k.validade, 'status', case when k.status = 'parcial' and fn_vale_fechado(k.aberto_em) then 'resgatado' else fn_vale_status_exibido(k.status, k.validade) end,
    'credito_total', k.credito_total, 'saldo_credito', k.saldo_credito, 'trava_happy_hour', pr.trava_happy_hour,
    'aberto_em', k.aberto_em, 'parceria', k.lote_id is not null,
    'saldos', coalesce((select jsonb_agg(jsonb_build_object('descricao', s.descricao, 'total', s.quantidade_total,
               'usado', s.quantidade_usada, 'brinde', s.brinde) order by s.ordem) from vale_codigo_saldos s where s.codigo_id = k.id), '[]'::jsonb))
  from vale_codigos k join vale_produtos pr on pr.id = k.produto_id where k.id = p_codigo_id
$$;

create or replace function public.fn_vale_resgate_ler_exec(p_codigo text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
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
    'titular', case when k.lote_id is not null then k.titular_nome else fn_vale_nome_curto(k.titular_nome) end,
    'parceria', k.lote_id is not null, 'validade', k.validade,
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
end $$;
revoke all on function public.fn_vale_resgate_ler_exec(text) from public, anon, authenticated;

-- ───────────── produtos de parceria fora da vitrine e do cadastro de produtos ─────────────
create or replace function public.fn_vale_vitrine()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'agora', now(),
    'situacao', fn_vale_situacao_venda(),
    'campanha', (select jsonb_build_object(
        'fase', c.fase, 'modo_teste', c.modo_teste, 'venda_inicio', c.venda_inicio, 'venda_fim', c.venda_fim,
        'validade_meses', c.validade_meses, 'validade_ate', (fn_vale_hoje() + make_interval(months => c.validade_meses))::date,
        'happy_hour_fim', to_char(c.happy_hour_fim, 'HH24:MI'),
        'brinde_descricao', case when c.brinde_ate > now() then c.brinde_descricao end,
        'brinde_ate', case when c.brinde_ate > now() then c.brinde_ate end,
        'mostrar_contador', c.mostrar_contador, 'contador_fim', c.contador_fim,
        'mostrar_vendidos_a_partir', c.mostrar_vendidos_a_partir, 'hero_foto_url', c.hero_foto_url,
        'textos', c.textos, 'tem_regulamento', coalesce(c.regulamento_md, '') <> '', 'uso_unico', c.uso_unico,
        'fim_noite', to_char(c.fim_noite, 'HH24:MI'))
      from vale_campanha c where c.id = 1),
    'vendidos_total', (select coalesce(sum(lote_vendido), 0) from vale_produtos where ativo and categoria <> 'parceria'),
    'produtos', coalesce((select jsonb_agg(jsonb_build_object(
        'id', p.id, 'slug', p.slug, 'nome', p.nome, 'composicao', p.composicao_texto, 'selo', p.selo_tematico,
        'preco_de', p.preco_de, 'preco_por', p.preco_por, 'tipo', p.tipo, 'credito_valor', p.credito_valor,
        'tem_alcool', p.tem_alcool, 'trava_happy_hour', p.trava_happy_hour, 'lote_total', p.lote_total,
        'restam', p.lote_total - p.lote_vendido - p.lote_reservado, 'vendidos', p.lote_vendido,
        'limite_por_cpf', p.limite_por_cpf, 'foto_url', p.foto_url, 'categoria', p.categoria,
        'destaque_black', p.destaque_black, 'destaque_natal', p.destaque_natal,
        'itens', coalesce((select jsonb_agg(jsonb_build_object('descricao', i.descricao, 'quantidade', i.quantidade,
                   'tem_alcool', i.tem_alcool) order by i.ordem) from vale_produto_itens i where i.produto_id = p.id), '[]'::jsonb))
        order by p.ordem, p.nome) from vale_produtos p where p.ativo and p.categoria <> 'parceria'), '[]'::jsonb)
  )
$$;

create or replace function public.fn_vale_admin_dados()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not fn_vale_pode(true) then raise exception 'só gerente'; end if;
  return jsonb_build_object(
    'campanha', (select to_jsonb(c) from vale_campanha c where c.id = 1),
    'situacao', fn_vale_situacao_venda(),
    'produtos', coalesce((select jsonb_agg(to_jsonb(p) || jsonb_build_object('itens',
        coalesce((select jsonb_agg(to_jsonb(i) order by i.ordem) from vale_produto_itens i where i.produto_id = p.id), '[]'::jsonb))
        order by p.ordem) from vale_produtos p where p.categoria <> 'parceria'), '[]'::jsonb));
end $$;

-- O painel de vendas conta só vale vendido.
create or replace function public.fn_vale_admin_painel()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not fn_vale_pode(true) then raise exception 'só gerente'; end if;
  return jsonb_build_object(
    'pedidos_pagos', (select count(*) from vale_pedidos where status = 'pago'),
    'receita', (select coalesce(sum(valor_total), 0) from vale_pedidos where status = 'pago'),
    'estornado', (select coalesce(sum(valor), 0) from vale_estornos where status = 'concluido'),
    'pendentes', (select count(*) from vale_pedidos where status = 'pendente'),
    'pago_sem_lote', (select count(*) from vale_pedidos where status = 'pago_sem_lote'),
    'vales', (select count(*) from vale_codigos where status <> 'estornado' and lote_id is null),
    'por_produto', coalesce((select jsonb_agg(jsonb_build_object('nome', p.nome, 'vendidos', p.lote_vendido, 'reservados', p.lote_reservado,
        'lote', p.lote_total, 'receita', (select coalesce(sum(k.preco_pago), 0) from vale_codigos k where k.produto_id = p.id and k.status <> 'estornado'))
        order by p.ordem) from vale_produtos p where p.categoria <> 'parceria'), '[]'::jsonb),
    'resgate', (select jsonb_build_object(
        'pct_resgatado', round(100 * coalesce(sum(k.preco_pago - z.passivo), 0) / nullif(sum(k.preco_pago), 0), 1),
        'passivo', round(coalesce(sum(z.passivo), 0), 2))
      from vale_codigos k join vale_produtos p on p.id = k.produto_id
      cross join lateral (select case
          when p.tipo = 'credito' then k.saldo_credito * k.preco_pago / nullif(k.credito_total, 0)
          else k.preco_pago * coalesce((select sum((s.quantidade_total - s.quantidade_usada) * coalesce(s.valor_cardapio, 1))
                 / nullif(sum(s.quantidade_total * coalesce(s.valor_cardapio, 1)), 0)
                 from vale_codigo_saldos s where s.codigo_id = k.id and not s.brinde), 0) end passivo) z
      where k.lote_id is null and k.status not in ('estornado', 'resgatado') and k.validade >= fn_vale_hoje()
        and not (k.aberto_em is not null and fn_vale_fechado(k.aberto_em))),
    'compradores', (select jsonb_build_object(
        'total', count(*),
        'novos', count(*) filter (where f.cpf is null),
        'sumidos_60', count(*) filter (where f.ultima_visita < c.primeira_compra::date - 60),
        'ativos', count(*) filter (where f.ultima_visita >= c.primeira_compra::date - 60))
      from (select cpf, min(pago_em) primeira_compra from vale_pedidos where status = 'pago' group by cpf) c
      left join fidelidade_clientes f on f.cpf = c.cpf),
    'por_dia', coalesce((select jsonb_agg(jsonb_build_object('dia', dia, 'pedidos', n, 'receita', v) order by dia) from (
        select (pago_em at time zone 'America/Cuiaba')::date dia, count(*) n, sum(valor_total) v from vale_pedidos where status = 'pago' group by 1) t), '[]'::jsonb),
    'por_origem', coalesce((select jsonb_agg(jsonb_build_object('origem', o, 'pedidos', n, 'receita', v)) from (
        select coalesce(nullif(origem->>'utm_source', ''), nullif(origem->>'seg', ''), 'direto') o, count(*) n, sum(valor_total) v
          from vale_pedidos where status = 'pago' group by 1) t), '[]'::jsonb));
end $$;

-- ───────────── gerar o lote (só gerente) ─────────────
create or replace function public.fn_vale_parceria_gerar(p_produto uuid, p_quantidade integer, p_validade_dias integer default 30)
returns jsonb language plpgsql security definer set search_path = public as $$
declare pr vale_produtos%rowtype; v_lote uuid; v_parceiro text; v_validade date; v_n integer;
begin
  if not fn_vale_pode(true) then raise exception 'só gerente'; end if;
  select * into pr from vale_produtos where id = p_produto and categoria = 'parceria';
  if pr.id is null then raise exception 'parceria não encontrada'; end if;
  if coalesce(p_quantidade, 0) not between 1 and 20 then raise exception 'quantidade de 1 a 20'; end if;
  if coalesce(p_validade_dias, 0) not between 1 and 180 then raise exception 'validade de 1 a 180 dias'; end if;
  v_parceiro := regexp_replace(pr.nome, '^Vale\s+', '');
  v_validade := fn_vale_hoje() + p_validade_dias;

  insert into vale_parcerias_lotes (produto_id, parceiro, quantidade, validade, token_publico, criado_por, criado_por_nome)
  values (pr.id, v_parceiro, p_quantidade, v_validade, fn_vale_token(18), fn_usuario_sistema_id(), fn_vale_usuario_nome())
  returning id into v_lote;

  for v_n in 1..p_quantidade loop
    insert into vale_codigos (codigo, lote_id, produto_id, titular_nome, validade, preco_pago, credito_total, saldo_credito, com_brinde)
    values (fn_vale_novo_codigo(), v_lote, pr.id, 'Ouvinte ' || v_parceiro, v_validade, 0, pr.credito_valor, pr.credito_valor, false);
  end loop;
  return jsonb_build_object('ok', true, 'lote_id', v_lote,
    'token', (select token_publico from vale_parcerias_lotes where id = v_lote));
end $$;

-- ───────────── acompanhamento no admin (só gerente) ─────────────
create or replace function public.fn_vale_parceria_lista()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not fn_vale_pode(true) then raise exception 'só gerente'; end if;
  return jsonb_build_object(
    'parcerias', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'nome', p.nome, 'credito', p.credito_valor) order by p.ordem, p.nome)
                             from vale_produtos p where p.categoria = 'parceria'), '[]'::jsonb),
    'lotes', coalesce((select jsonb_agg(jsonb_build_object(
        'id', l.id, 'parceiro', l.parceiro, 'quantidade', l.quantidade, 'validade', l.validade, 'token', l.token_publico,
        'criado_em', l.criado_em, 'criado_por', l.criado_por_nome,
        'vales', (select jsonb_agg(jsonb_build_object(
                    'codigo', k.codigo, 'credito', k.credito_total,
                    'status', case when k.status = 'parcial' and fn_vale_fechado(k.aberto_em) then 'resgatado' else fn_vale_status_exibido(k.status, k.validade) end,
                    'usado_em', (select max(r.criado_em) from vale_resgates r where r.codigo_id = k.id and r.desfeito_em is null),
                    'usado_por', (select r.usuario_nome from vale_resgates r where r.codigo_id = k.id and r.desfeito_em is null order by r.criado_em desc limit 1),
                    'comanda', (select r.comanda_zig from vale_resgates r where r.codigo_id = k.id and r.desfeito_em is null order by r.criado_em desc limit 1))
                    order by k.codigo) from vale_codigos k where k.lote_id = l.id))
        order by l.criado_em desc) from vale_parcerias_lotes l), '[]'::jsonb));
end $$;

-- ───────────── link para mandar ao parceiro (sem login, pelo token do lote) ─────────────
create or replace function public.fn_vale_parceria_publico(p_token text)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('parceiro', l.parceiro, 'validade', l.validade, 'criado_em', l.criado_em,
           'vales', coalesce((select jsonb_agg(fn_vale_codigo_json(k.id) order by k.codigo) from vale_codigos k where k.lote_id = l.id), '[]'::jsonb))
    from vale_parcerias_lotes l where l.token_publico = p_token and length(coalesce(p_token, '')) >= 20
$$;

revoke all on function public.fn_vale_parceria_gerar(uuid, integer, integer) from public, anon;
revoke all on function public.fn_vale_parceria_lista() from public, anon;
grant execute on function public.fn_vale_parceria_gerar(uuid, integer, integer) to authenticated;
grant execute on function public.fn_vale_parceria_lista() to authenticated;
grant execute on function public.fn_vale_parceria_publico(text) to anon, authenticated;
