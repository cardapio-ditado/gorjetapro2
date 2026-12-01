-- Andar Jurídico (Central de agentes do Ditado): leitura diária do financeiro. SOMENTE LEITURA.
-- (Kadu, 01/12/2026) Junta, num JSON só (coluna "foto"):
--   contas: as contas de cada acordo, dos honorários do Dr. Leonardo e da devolução ao Dr. Rodolpho,
--           com cada pagamento (fluxo de caixa). Só categorias do Jurídico: salário, vale e extra ficam de fora.
--   meses:  tudo o que saiu no Jurídico (categorias "acordos trabalhistas..." e "Serviços Jurídicos",
--           mais os fornecedores do Jurídico em qualquer categoria) desde 01/10/2026, linha por linha.
--   banco:  Pix da Stone para os advogados dos acordos e do escritório, desde 30/10/2026 (início do extrato).
-- O script atualizar.py junta isto com a Central sem apagar o que é manual. Nada aqui altera o financeiro.
with
forn as (
  select * from (values
    ('creosnaldo',     'c2aa3902-e8c7-4843-9c38-e4ba8abd5b9a'::uuid, 'acordo'),
    ('augusto',        '1252aee3-1111-4b93-a03b-460e909fbadc'::uuid, 'acordo'),
    ('maria-sandra',   'bce17cd1-47de-415c-a7fc-919b9b06af4a'::uuid, 'acordo'),
    ('arian',          '3f7f169b-13bb-4b9e-a18a-b6c6f11ac072'::uuid, 'acordo'),
    ('eduardo',        'b3c573b8-3ae7-41a0-8123-a2d08cc7cb23'::uuid, 'acordo'),
    ('thiago-batista', '07270de3-4f2f-4591-9e56-f2d66d2dbfae'::uuid, 'acordo'),
    ('alcenir',        '896f61e2-f80e-4545-8572-55f7db59bb1a'::uuid, 'acordo'),
    ('leonardo',       'c4abe65e-5f04-4176-b5c8-3f6700fbde3f'::uuid, 'honorario'),
    ('rodolpho',       '940302f7-2105-462a-8a4d-de919497c2b7'::uuid, 'divida')
  ) v(chave, fid, tipo)),
cat_jur as (select unnest(array['a84924ba-cae0-4b23-a467-c8d132cecb5b', '978cd73d-277f-4538-a1fc-da867078bb1f']::uuid[]) id),
pag as (
  select f.conta_pagar_id cid, f.data, f.valor, coalesce(cb.banco, fp.nome, '') conta
    from fluxo_caixa f
    left join contas_bancarias cb on cb.id = f.conta_bancaria_id
    left join formas_pagamento fp on fp.id = f.forma_pagamento_id
   where f.tipo = 'saida' and f.conta_pagar_id is not null),
contas as (
  select fo.chave, c.id, btrim(c.descricao) descricao, c.data_vencimento venc, c.valor_total valor,
         coalesce(c.valor_pago, 0) pago, c.saldo_restante saldo, c.status,
         coalesce((select json_agg(json_build_object('data', p.data, 'valor', p.valor, 'conta', p.conta) order by p.data)
                     from pag p where p.cid = c.id), '[]'::json) pagamentos
    from contas_pagar c join forn fo on fo.fid = c.fornecedor_id
   where fo.tipo <> 'acordo' or c.categoria_id in (select id from cat_jur)),
meses as (
  select f.data, f.valor, coalesce(fo.chave, '') chave,
         case when fo.tipo is not null then fo.tipo
              when unaccent(coalesce(fn.nome, '')) ~* 'tribunal|custas|guia' then 'custas'
              when f.categoria_id = 'a84924ba-cae0-4b23-a467-c8d132cecb5b' then 'acordo'
              else 'honorario' end tipo,
         btrim(coalesce(fn.nome, f.descricao, '')) fornecedor
    from fluxo_caixa f
    left join contas_pagar c on c.id = f.conta_pagar_id
    left join fornecedores fn on fn.id = c.fornecedor_id
    left join forn fo on fo.fid = c.fornecedor_id
   where f.tipo = 'saida' and f.data >= '2026-10-01'
     and (f.categoria_id in (select id from cat_jur)
          or (fo.fid is not null and (fo.tipo <> 'acordo' or f.categoria_id in (select id from cat_jur))))),
banco as (
  select b.id, b.data, to_char(b.data_hora at time zone 'America/Cuiaba', 'HH24:MI') hora, abs(b.valor) valor,
         btrim(b.contraparte_nome) nome, b.status, (select nome from fornecedores where id = b.fornecedor_id) forn_conciliado
    from banco_extrato b
   where b.sentido = 'debito'
     and unaccent(coalesce(b.contraparte_nome, '')) ~* '(saulo da cruz|alexandro souza|naiara da silva|sidney antonio|lira e resende|leonardo augusto antunes|rodolpho augusto|vasconcellos d)')
select json_build_object(
  'gerado', to_char(now() at time zone 'America/Cuiaba', 'YYYY-MM-DD"T"HH24:MI'),
  'hoje', (now() at time zone 'America/Cuiaba')::date,
  'contas', (select coalesce(json_agg(c order by c.chave, c.venc, c.descricao), '[]'::json) from contas c),
  'meses', (select coalesce(json_agg(m order by m.data, m.fornecedor), '[]'::json) from meses m),
  'banco', (select coalesce(json_agg(b order by b.data, b.hora), '[]'::json) from banco b)
) foto;
