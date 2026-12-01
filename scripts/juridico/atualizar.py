#!/usr/bin/env python3
"""Andar Jurídico: junta a leitura do financeiro (snapshot.sql) com a Central sem apagar o que é manual.

Uso:  python3 atualizar.py FOTO.json PASTA_CENTRAL SAIDA_writes.json
  FOTO.json       resultado de snapshot.sql (o objeto da coluna "foto")
  PASTA_CENTRAL   pasta com as coleções baixadas da Central (ArtifactData list com out_dir):
                  parcelas/, comprovantes/, honorarios/, dividas/, jur_meses/, acordos/  (um .json por documento)
                  e um arquivo versoes.json {"colecao/doc": versão} com a versão de cada documento lido.
  SAIDA           lista de escritas para ArtifactData batch ({op, collection, doc_id, data, if_version}),
                  e imprime o resumo do que mudou.

O que ele faz (Kadu, 01/12/2026):
  1. Parcelas: regrava só "fin" (situação e pagamentos no Contas a Pagar), achando a conta pelo vencimento.
     Notas, comprovantes, multas pagas, "pago fora" e aditivos ficam como estão.
  2. Dr. Leonardo (honorarios/leonardo) e Dr. Rodolpho (dividas/rodolpho): acrescenta os pagamentos novos
     (do financeiro e os Pix da Stone ainda sem baixa), sem mexer nos que já estão lá.
  3. Resumo do mês (jur_meses): refaz os meses de outubro/2026 em diante, a não ser que alguém tenha mexido à mão.
  4. Pix da Stone para o advogado de um acordo, sem comprovante na Central: lança o comprovante "do extrato,
     sem arquivo" na parcela mais antiga em aberto (a sobra vai para a seguinte, como manda a skill relatorio-acordo).
Nada aqui altera o financeiro.
"""
import json, os, sys, glob, datetime as dt

QUEM = {
    'creosnaldo': 'Creosnaldo (acordo)', 'augusto': 'Augusto (acordo)', 'maria-sandra': 'Maria Sandra (acordo)',
    'arian': 'Arian (acordo)', 'eduardo': 'Eduardo (acordo, adv. Naiara)', 'thiago-batista': 'Thiago S. Batista (acordo)',
    'alcenir': 'Alcenir (acordo)', 'leonardo': 'Leonardo Augusto Antunes Nunes', 'rodolpho': 'Dr. Rodolpho (devolução)',
}
# Pix da Stone: de quem recebeu para qual acordo (o escritório do Dr. Alexandro atende vários: usa a conciliação)
PIX_ACORDO = [('saulo da cruz', 'creosnaldo'), ('naiara da silva', 'eduardo'), ('sidney antonio', 'thiago-batista'),
              ('lira e resende', 'thiago-batista')]
CONCILIADO = {'ARIAN': 'arian', 'AUGUSTO': 'augusto', 'MARIA SANDRA': 'maria-sandra', 'ALCENIR': 'alcenir',
              'CREOSNALDO': 'creosnaldo', 'THIAGO SANTOS': 'thiago-batista', 'NAIARA': 'eduardo'}
MES_INICIO = '2026-10'


def carregar(pasta, col):
    out = {}
    for f in glob.glob(os.path.join(pasta, col, '*.json')):
        out[os.path.basename(f)[:-5]] = json.load(open(f))
    return out


def brl(v):
    return ('R$ ' + f'{v:,.2f}').replace(',', 'X').replace('.', ',').replace('X', '.')


def br(d):
    return f'{d[8:10]}/{d[5:7]}'


def r2(x):
    return round(float(x) + 1e-9, 2)


def main(foto_p, pasta, saida_p):
    foto = json.load(open(foto_p))
    hoje = foto['hoje']
    versoes = json.load(open(os.path.join(pasta, 'versoes.json')))
    parcelas, comps = carregar(pasta, 'parcelas'), carregar(pasta, 'comprovantes')
    honor, dividas, meses = carregar(pasta, 'honorarios'), carregar(pasta, 'dividas'), carregar(pasta, 'jur_meses')
    writes, resumo = [], []

    def escrever(col, doc, data, novo=False):
        w = {'op': 'set', 'collection': col, 'doc_id': doc, 'data': data}
        if not novo:
            w['if_version'] = versoes[f'{col}/{doc}']
        writes.append(w)

    contas = foto['contas']
    por_id = {c['id']: c for c in contas}

    # 1. Parcelas: "fin" a partir do Contas a Pagar
    for pid, p in sorted(parcelas.items()):
        fin = p.get('fin')
        if not fin or not fin.get('venc') and not fin.get('conta_id'):
            continue
        conta = por_id.get(fin.get('conta_id'))
        if not conta:
            cands = [c for c in contas if c['chave'] == p['acordo'] and c['venc'] == fin.get('venc')]
            if len(cands) > 1 and fin.get('titulo'):
                t = fin['titulo'].strip().upper()
                cands = [c for c in cands if c['descricao'].upper().startswith(t)]
            if len(cands) != 1:
                continue
            conta = cands[0]
        novo_fin = dict(fin, conta_id=conta['id'], status=conta['status'],
                        pagamentos=[{'conta': x['conta'] or 'PIX', 'data': x['data'], 'valor': r2(x['valor'])} for x in conta['pagamentos']])
        antes = [(x['data'], r2(x['valor'])) for x in fin.get('pagamentos') or []]
        depois = [(x['data'], x['valor']) for x in novo_fin['pagamentos']]
        if any(x not in depois for x in antes):
            continue  # "fin" montado à mão juntando mais de uma conta: não mexe
        if antes == depois and fin.get('status') == novo_fin['status']:
            if 'conta_id' in fin:
                continue
            novo_fin['pagamentos'] = fin.get('pagamentos') or []  # só grava o vínculo, sem mexer nos nomes das contas
        elif antes != depois or fin.get('status') != novo_fin['status']:
            novos = [d for d in depois if d not in antes]
            resumo.append(f'{pid}: financeiro {fin.get("status")} → {novo_fin["status"]}'
                          + (f' (novos: {", ".join(br(d) + " " + brl(v) for d, v in novos)})' if novos else ''))
        escrever('parcelas', pid, dict(p, fin=novo_fin))

    # Pix da Stone por destino
    banco = foto['banco']

    def acordo_do_pix(b):
        n = b['nome'].lower()
        for chave_nome, acordo in PIX_ACORDO:
            if chave_nome in n:
                return acordo
        if 'alexandro souza' in n:
            f = (b.get('forn_conciliado') or '').upper()
            for k, a in CONCILIADO.items():
                if k in f:
                    return a
            return '?'
        return None

    def pag_fin(chave):
        return sorted([(x['data'], r2(x['valor']), x['conta'] or 'PIX') for c in contas if c['chave'] == chave for x in c['pagamentos']])

    def acrescentar(col, doc, chave, rotulo_fin, nomes_pix):
        d = dict((honor if col == 'honorarios' else dividas)[doc])
        lista = list(d.get('pagamentos') or [])
        tem = {(x['data'], r2(x['valor'])) for x in lista}
        ultima = max([x['data'] for x in lista] or ['0000'])
        novos = []
        for data, valor, conta in pag_fin(chave):
            if data > ultima and (data, valor) not in tem:
                item = {'data': data, 'valor': valor}
                item['conta' if col == 'honorarios' else 'descricao'] = f'{rotulo_fin} ({conta})'
                novos.append(item); tem.add((data, valor))
        for b in banco:
            if any(n in b['nome'].lower() for n in nomes_pix) and b['data'] > ultima and (b['data'], r2(b['valor'])) not in tem:
                item = {'data': b['data'], 'valor': r2(b['valor'])}
                item['conta' if col == 'honorarios' else 'descricao'] = 'Pix Stone (ainda sem baixa no financeiro)'
                novos.append(item); tem.add((b['data'], r2(b['valor'])))
        if novos:
            d['pagamentos'] = sorted(lista + novos, key=lambda x: x['data'])
            d['lido_em'] = hoje
            escrever(col, doc, d)
            resumo.append(f'{col}/{doc}: + ' + ', '.join(br(x['data']) + ' ' + brl(x['valor']) for x in novos))

    # 2. Dr. Leonardo e Dr. Rodolpho
    if 'leonardo' in honor:
        acrescentar('honorarios', 'leonardo', 'leonardo', 'Financeiro', ['leonardo augusto antunes'])
    if 'rodolpho' in dividas:
        acrescentar('dividas', 'rodolpho', 'rodolpho', 'Baixa no financeiro', ['rodolpho augusto', 'vasconcellos d'])

    # 3. Resumo do mês (outubro/2026 em diante)
    por_mes = {}
    for m in foto['meses']:
        quem = QUEM.get(m['chave']) or m['fornecedor'].title()
        por_mes.setdefault(m['data'][:7], []).append({'datas': [m['data']], 'n': 1, 'quem': quem, 'tipo': m['tipo'], 'valor': r2(m['valor'])})
    fin_por_dia = {(m['chave'], m['data'], r2(m['valor'])) for m in foto['meses']}
    for b in banco:
        if b['status'] != 'pendente':
            continue
        a = acordo_do_pix(b)
        nome = b['nome'].lower()
        chave = 'leonardo' if 'leonardo' in nome else 'rodolpho' if ('rodolpho' in nome or 'vasconcellos' in nome) else (a if a and a != '?' else None)
        if chave and (chave, b['data'], r2(b['valor'])) in fin_por_dia:
            continue
        tipo = 'honorario' if chave == 'leonardo' else 'divida' if chave == 'rodolpho' else 'acordo'
        quem = (QUEM.get(chave) or b['nome'].title()) + ' · Pix Stone sem baixa'
        por_mes.setdefault(b['data'][:7], []).append({'datas': [b['data']], 'n': 1, 'quem': quem, 'tipo': tipo, 'valor': r2(b['valor'])})
    for mes, itens in sorted(por_mes.items()):
        if mes < MES_INICIO:
            continue
        atual = meses.get(mes)
        if atual and atual.get('manual'):
            continue
        novo = {'fonte': 'financeiro (Contas a Pagar), só leitura, mais Pix da Stone sem baixa', 'lido_em': hoje, 'mes': mes,
                'itens': sorted(itens, key=lambda x: (x['datas'][0], x['quem']))}
        if atual:
            chave_item = lambda i: (i['datas'][0], r2(i['valor']), i['tipo'])
            if sorted(map(chave_item, atual.get('itens', []))) == sorted(map(chave_item, novo['itens'])):
                continue  # mesmos lançamentos: mantém os nomes como estão
            escrever('jur_meses', mes, novo)
        else:
            escrever('jur_meses', mes, novo, novo=True)
        resumo.append(f'jur_meses/{mes}: {len(itens)} lançamentos, {brl(sum(i["valor"] for i in itens))}')

    # 4. Comprovantes a partir dos Pix da Stone
    ids_usados = {c.get('banco_id') for c in comps.values() if c.get('banco_id')}
    seq = {}
    for cid in comps:
        base, _, n = cid.rpartition('-c')
        if n.isdigit():
            seq[base] = max(seq.get(base, 0), int(n))
    alertas = []
    for b in banco:
        a = acordo_do_pix(b)
        if a is None:
            continue
        if a == '?':
            alertas.append(f'Pix de {brl(r2(b["valor"]))} em {br(b["data"])} para {b["nome"]}: não dá para saber de qual acordo (conferir).')
            continue
        if b['id'] in ids_usados:
            continue
        v = r2(b['valor'])
        d0 = dt.date.fromisoformat(b['data'])
        if any(c.get('acordo') == a and not c.get('sobra_de') and abs(r2(c.get('valor_pix') or c['valor']) - v) < 0.01
               and abs((dt.date.fromisoformat(c['data']) - d0).days) <= 1 for c in comps.values()):
            continue
        # parcela mais antiga em aberto (não conta FGTS)
        def coberto(pid):
            cs = [c for c in comps.values() if c.get('parcela') == pid]
            if cs:
                return sum(float(c['valor']) for c in cs)
            p = parcelas[pid]
            fin = p.get('fin') or {}
            if fin.get('status') == 'pago':
                return sum(float(x['valor']) for x in fin.get('pagamentos') or [])
            if p.get('pago_fora'):
                return float(p['pago_fora']['valor'])
            return sum(float(x['valor']) for x in fin.get('pagamentos') or [])
        abertas = [pid for pid, p in sorted(parcelas.items(), key=lambda kv: kv[1]['n'])
                   if p['acordo'] == a and 'FGTS' not in (p.get('nota') or '') + (p.get('titulo') or '')
                   and coberto(pid) < float(p['valor']) - 0.01]
        if not abertas:
            alertas.append(f'Pix de {brl(v)} em {br(b["data"])} para {b["nome"]} ({a}): todas as parcelas já estão cobertas (conferir).')
            continue
        alvo = abertas[0]
        falta = float(parcelas[alvo]['valor']) - coberto(alvo)
        seq[a] = seq.get(a, 0) + 1
        novo_id = f'{a}-c{seq[a]:02d}'
        comp = {'acordo': a, 'parcela': alvo, 'ref': parcelas[alvo].get('ref'), 'data': b['data'], 'valor': v,
                'descricao': f'PIX PARA {b["nome"].upper()}', 'pago_por': 'Stone', 'criado': hoje, 'banco_id': b['id'],
                'arquivo': None, 'asset': None,
                'obs': f'Lançado automaticamente pelo extrato da Stone (Pix de {br(b["data"])} às {b["hora"]}). Arquivo do comprovante ainda não anexado.'
                       + (' No banco ainda está sem baixa no financeiro.' if b['status'] == 'pendente' else '')}
        escrever('comprovantes', novo_id, comp, novo=True)
        comps[novo_id] = comp
        resumo.append(f'comprovantes/{novo_id}: Pix {br(b["data"])} {brl(v)} na {alvo}')
        if v > falta + 0.01 and len(abertas) > 1:
            seq[a] += 1
            sid = f'{a}-c{seq[a]:02d}'
            sobra = {'acordo': a, 'parcela': abertas[1], 'ref': parcelas[abertas[1]].get('ref'), 'data': b['data'],
                     'valor': r2(v - falta), 'descricao': f'Sobra do Pix de {brl(v)} de {br(b["data"])}', 'sobra_de': novo_id,
                     'arquivo': None, 'asset': None, 'criado': hoje}
            escrever('comprovantes', sid, sobra, novo=True)
            comps[sid] = sobra
            resumo.append(f'comprovantes/{sid}: sobra {brl(sobra["valor"])} na {abertas[1]}')

    json.dump(writes, open(saida_p, 'w'), ensure_ascii=False, indent=1)
    print(f'{len(writes)} escritas')
    for r in resumo:
        print('•', r)
    for a in alertas:
        print('⚠', a)


if __name__ == '__main__':
    main(*sys.argv[1:4])
