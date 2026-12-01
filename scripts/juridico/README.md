# Andar Jurídico — atualização diária (Kadu, 01/12/2026)

O 5º andar da "Central de agentes do Ditado" (artifact https://claude.ai/artifact/9reGQma3mboq6maWUcqhXt)
mostra os acordos trabalhistas, os honorários do Dr. Leonardo e a devolução ao Dr. Rodolpho. Até 01/12 esses
dados tinham sido lidos do financeiro uma vez só (04/11). Agora a rotina roda todo dia às 6h40 (Cuiabá).

Nada aqui altera o financeiro (CLAUDE.md, regra 7). Só a Central é escrita.

## Passo a passo

1. Rodar `snapshot.sql` no Supabase (projeto `nzdiojmrukdxavrdazot`) com `execute_sql` (somente leitura).
   Salvar o objeto da coluna `foto` em `foto.json`.
2. Baixar da Central, com `ArtifactData list` e `out_dir` numa pasta (ex.: `jur/`), as coleções
   `parcelas`, `comprovantes`, `honorarios`, `dividas` e `jur_meses` (use `query.limit: 1000`).
   Montar `jur/versoes.json` com a versão de cada documento lido (`{"parcelas/creosnaldo-05": 2, ...}`):
   a lista que o `ArtifactData` devolve traz a versão de cada um.
3. `python3 scripts/juridico/atualizar.py foto.json jur/ writes.json` — imprime o que mudou.
4. Gravar `writes.json` com `ArtifactData batch` (no máximo 50 por vez; cada entrada com `if_version`
   quando o documento já existe). Se der conflito de versão, baixar de novo e repetir.

## O que o script faz

- **Parcelas:** regrava só `fin` (situação e pagamentos no Contas a Pagar). A conta é achada pelo vencimento
  (e pelo título, se houver duas no mesmo dia) e fica guardada em `fin.conta_id`. Se o `fin` foi montado à mão
  juntando mais de uma conta (Arian 02, Alcenir 14), ele não mexe.
- **Dr. Leonardo e Dr. Rodolpho:** acrescenta os pagamentos novos (financeiro e Pix da Stone ainda sem baixa),
  sem mexer nos que já estão lá.
- **Resumo do mês (`jur_meses`):** refaz os meses de outubro/2026 em diante. Mês marcado com `manual: true`
  não é refeito. Inclui os Pix da Stone sem baixa, com "· Pix Stone sem baixa" no nome.
- **Comprovantes:** Pix da Stone para o advogado de um acordo, sem comprovante na Central, entra sozinho
  ("do extrato, sem arquivo", campo `banco_id`) na parcela mais antiga em aberto; a sobra vai para a seguinte
  (regra da skill `relatorio-acordo`). Pix do escritório do Dr. Alexandro só entra se a conciliação disser
  de qual acordo é; senão vira aviso.

## Acordo novo

Acrescentar o fornecedor em `snapshot.sql` (lista `forn`), o nome em `QUEM` e, se o advogado for novo,
em `PIX_ACORDO` (`atualizar.py`).
