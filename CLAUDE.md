# CLAUDE.md — Ditado Popular (Gestão Ditado / Gorjeta Pro)

Regras permanentes para qualquer agente que trabalhe neste repositório. A parte técnica
(arquitetura, regras do estoque, bugs já corrigidos) está em `CONTEXTO-PROJETO.md`: leia antes de mexer.

- Sistema do bar Ditado Popular, Cuiabá-MT (UTC-4). Dono: Kadu.
- Supabase: projeto `nzdiojmrukdxavrdazot`. Produção: Vercel, projeto `ditado-sistema` (app.ditadopopular.com.br e ditado-sistema.vercel.app); cada atualização da `main` publica sozinha. Desde 12/12/2026 o Bolt e o domínio ditado.org não são mais usados (o registro caiu).
- Responda sempre em **português**, direto e sem jargão.

## Como trabalhar com o Kadu

1. **Não construa nada sem antes falar o plano** e receber o "pode". Pergunta, consulta e análise
   (somente leitura) podem ser feitas direto.
2. **Financeiro só muda com OK explícito.** O valor do fluxo de caixa nunca pode mudar.
   Antes e depois de qualquer mudança em massa, confira os totais (fluxo, contas a pagar, pago,
   status). Se mudou, desfaça (rode dentro de um bloco que aborta se os totais mudarem).
3. **Limpeza de dados só depois de analisar junto com o Kadu.** Primeiro mostre a lista e o motivo,
   depois execute. Antes de apagar ou reduzir algo, faça backup em tabela `_backup_*` (RLS ligado,
   sem acesso de anon/authenticated).
4. **Dado sensível de colaborador fica fora de relatório, print e resposta:** CPF, RG, salário, férias,
   vale. Não repita CPF de ninguém, mesmo que apareça numa consulta.
5. **Senhas e tokens:** nunca pedir senha por escrito nem colocar em arquivo. O token da ZIG
   nunca é copiado nem exposto, e a edge function `zig-buscar-vendas` não é redeployada.
   Os segredos o Kadu configura sozinho.
6. **Contagem de estoque:** não concluir sem o "pode" do Kadu (ver skills `contagem-estoque` e
   `relatorio-contagem`).
7. **Jurídico não altera o financeiro.**
8. **Commits:** só no branch combinado, com mensagem clara em português. Não abrir PR nem publicar
   na `main` sem pedido. Sem identificador de modelo em commit, código ou PR.
9. Quando errar, diga que errou e corrija. Não afirme que algo está completo sem ter verificado.

## Estoque (onde estão as regras)

Não duplicar aqui: cada regra tem uma fonte só.
- **Regras invioláveis do estoque**: `CONTEXTO-PROJETO.md`, seções 2 a 4. O front nunca escreve
  saldo, só movimentação. A régua única de saldo é `fn_saldo_por_movimentacoes`. Produção só por
  `processar_producao`. Contagem é verdade absoluta, sem tolerância.
- **Medidas da casa** (fileira, prateleira, fundo, caixa, fardo, kg): skill `contagem-estoque`
  (`.claude/skills/contagem-estoque/SKILL.md`). A fonte original é `supabase/functions/agente-whatsapp/prompt.ts`,
  seção "Regras da casa". Não pergunte ao Kadu o que já está lá. Quando ele disser outro número, vale o dele.
- **Relatório de faltas e sobras**: skill `relatorio-contagem`, sempre no layout do modelo de 23/10.

## Regras de negócio combinadas

### Músicos (05/11/2026)
- Show novo exige **artista cadastrado** (fornecedor `tipo = 'musico'`). Projeto é opcional e vira
  "Projeto · Artista". Só gerente/admin cadastra artista novo (nome, chave PIX, aviso de parecido).
- **Opção C:** o "Informar" do gerente (`musicos_pagamentos`) é o controle dele. O financeiro fica no
  Contas a Pagar, e os dois são comparados lado a lado (`fn_musicos_situacao_financeiro`), sem um
  sobrescrever o outro.
- Antes de outubro/2026 não há dívida com músicos: as contas antigas foram limpas em 05/11.
- **10/11/2026:** o controle do Cristiano é a referência. O Contas a Pagar de músicos foi acertado para ficar
  igual ao controle, show por show (backup `_backup_contas_musicos_20261110`). Conta de músico só nasce do
  show no módulo (trava `trg_contas_pagar_trava_musico`): o financeiro paga a conta do show, nunca cria avulsa.
- **11/11/2026:** nomes de show padronizados no nome do cadastro do artista ("Projeto · Artista" quando há projeto) e
  shows passados para o cadastro certo (backups `_backup_musicos_unificar_20261111` e `_backup_contas_musicos_unificar_20261111`).
  Karanova ≠ Nobatuk. Faltam cadastros próprios para "Junior e Nando" (shows no Junior e Rangel) e "Rafa Santiago"
  (shows no Gabi Santin): são artistas diferentes, o Kadu cria com a chave PIX e depois os shows mudam de cadastro.
  Ao trocar nome ou cadastro de um show, o gatilho regrava a conta pelo show: conferir e restaurar valor e vencimento.
- O fornecedor genérico "MÚSICOS E ARTISTAS" está inativo e não deve ser usado.
- **23/11/2026:** aba **Artistas** no módulo de Músicos: cadastrar, editar (chave Pix, telefone, nome) e inativar artista,
  só gerente (admin/master), tudo por `fn_musicos_artista_salvar` / `fn_musicos_artista_ativo` (o "Novo artista" do show
  usa a mesma função). Trocar o nome do artista renomeia os shows dele e devolve valor, vencimento e status de cada conta
  (aborta se os totais mudarem).

### Extras / diaristas (05/11/2026)
- Fornecedor tem 4 tipos: `geral`, `musico`, `rh` (colaborador) e **`extra`** (diarista).
- Diária só com **pessoa do cadastro**. Pessoa nova só por `fn_extras_cadastrar_pessoa`: nome
  completo como no PIX, chave PIX obrigatória, aviso de nome parecido, e já ligada a quem recebe o
  PIX (`extras_pessoas.fornecedor_id`).
- Mesma pessoa com dois cadastros: juntar (`juntado_com`). Com o OK do Kadu, juntar também o
  fornecedor criado pelo módulo no fornecedor que recebe o PIX (`fn_fornecedor_unificar`).
- Colaborador da casa que faz extra continua como colaborador; o PIX dele pode ser salário ou vale.
- **10/11/2026:** igual aos músicos, o Contas a Pagar de extras foi acertado para ficar igual ao controle do
  Cristiano, diária por diária (backups `_backup_contas_extras_20261110` e `_backup_extras_freelancers_20261110`).
  Conta de extra só nasce da diária no módulo (trava `trg_contas_pagar_trava_extra`): o financeiro paga a
  conta da diária, nunca cria avulsa. A trava olha a **categoria** (categoria de extra, ou sem categoria em cadastro
  `extra`): salário, férias e vale de quem tem cadastro `extra` passam (corrigido em 11/11).

- **28/11/2026: ponto com GPS.** Diária a partir de 28/11 só vale com chegada (selfie + GPS a até 150 m do Ditado) e saída
  (GPS) pelo link pessoal da noite (`/ponto/<token>`, enviado pelo Portal do Gerente, vence às 6h) e confirmação do gerente ou
  do Cristiano (`fn_extra_confirmar`). Sem chegada e saída pelo link, **só o Kadu libera** (nível master, pelo login dele):
  gerente/Cristiano usam "Pedir liberação ao Kadu" (`fn_extra_pedir_liberacao`) e ele libera ou recusa (`fn_extra_liberar`). A conta a pagar nasce só na confirmação e o
  pagamento só entra em diária confirmada (gatilhos no banco). Tabelas `extras_ponto*` (sem acesso de visitante); a página
  do link fala só com a função do servidor `extra-ponto`. Valor da tabela; mudar exige motivo.
- **30/11/2026: ponto EM ESPERA (opção B).** A conta a pagar volta a nascer no lançamento da diária no controle, para
  todas as diárias. Baixa do controle (módulo) e baixa do financeiro (Contas a Pagar, pelo conciliador) continuam separadas.
  O ponto está desligado: `extras_ponto_config.inicio = 2099-12-31` no banco e `CORTE_PONTO` igual na tela
  (`src/components/extras/PontoDiaria.tsx`). Para religar, voltar as duas datas.

### Vale Ditado (25/11/2026)
- Venda online de vales pré-pagos em ditado.org/vale (Black Brasa 27–30/11, Vale de Natal 01–24/12). Base: `docs/PRD-vale-ditado.md`,
  `docs/layout-pagina.md`, `docs/copy-pagina.md`, `docs/textos.md`. Resgate em `/vales/resgate`, admin em `/vales` (só gerente).
- Tabelas `vale_*` (RLS, sem acesso direto); tudo por funções `fn_vale_*`. Lote e resgate só por função transacional.
- Pagamento: função `vale` (rotas criar-pedido, webhook, status, estornar) com a camada `paymentProvider`; gateway **Asaas**
  (conta da CEM; recebedor "C E M DE OLIVEIRA LTDA"). Secrets `ASAAS_API_KEY`, `ASAAS_WEBHOOK_TOKEN`, `ASAAS_AMBIENTE` (o Kadu configura).
- **Nota fiscal no resgate**, pela ZIG (botão VALE PRÉ-PAGO, forma "Voucher pré-pago"), em nome da K M. A venda online não emite nota.
- **Uso numa visita só** (Kadu, 25/11). **Baixa sempre total** (Kadu, 01/12): o vale inteiro sai numa baixa só (itens,
  brinde e o crédito do Vale 100/200); `fn_vale_resgatar` recusa baixa de parte. Sobra não volta.
- **Validade 3 meses** (Kadu, 25/11). **Vale no happy hour** e os Vales 100/200 **pagam garrafas**
  (Kadu, 25/11; trava de happy hour desligada em todos os produtos). Não junta com outras promoções.
- **Natal (01/12):** fase `natal`, limite **10 de cada produto por CPF** (a página lê do cadastro). Os vales da Black foram
  para 6 meses (prometido na Black); compra nova continua 3 meses (`validade_meses = 3`).
- **Achar o vale pelo CPF (01/12):** a equipe do resgate busca pelo CPF completo (`fn_vale_resgate_buscar_cpf`); o cliente,
  em `/vale/consultar`, por CPF completo + data de nascimento da compra (`fn_vale_consultar_cpf`, 5 erros por CPF por hora).
- **Vale de parceria (03/12):** Grupo Gazeta (rádio), 4 vales de **R$ 150 de crédito por semana**, cortesia, 30 dias, qualquer
  dia e hora, sem nome do ganhador ("Ouvinte Grupo Gazeta"), lançado na ZIG como vale, **sem os 10%** (só os R$ 150; Kadu, 03/12). O gerente gera o lote em `/vales`, aba
  **Parcerias** (`fn_vale_parceria_gerar`), e manda o link `/vale/p/<token>` (cada vale com botão de baixar a imagem). Baixa
  igual aos outros (total, numa visita só). Produto `parceria-gazeta` (categoria `parceria`, fora da vitrine e do painel de
  vendas); códigos sem pedido (`vale_codigos.lote_id` → `vale_parcerias_lotes`). Não entra em receita nem no financeiro.
- A página pública (`src/vale`) não carrega o sistema: `src/main.tsx` decide pela rota. Não citar Open de Chopp nem rodízio.
- Visual da página (25/11): cores do Manual da Marca, como o tema claro do sistema; foto só real, enviada pelo admin.
  Para mexer no visual, use as skills do projeto `design-taste-frontend-carregador` e `web-design-guidelines`.
- **Contador de acessos** (25/11): `/links` e `/vale` registram abertura e clique em `site_cliques` (sem dado pessoal,
  só origem, aparelho e código aleatório da aba) por `fn_site_registrar`; o admin lê na aba **Acessos** (`fn_site_acessos`).

### Agenda de pagamentos (22-23/11/2026)
- Tela `/agenda-pagamentos` (Financeiro): substitui a planilha diária "valores a pagar". Uma folha por dia, no jeito
  da planilha: fechamento de caixa (venda da ZIG, entradas digitadas dinheiro/cartão/Pix/bônus/desconto, pagamentos
  do caixa), valores a pagar nos grupos da planilha (+ Extras e Músicos como grupos próprios, vindos dos módulos) e
  pagamentos do dia (digitando ou pela seta). A "Fila de pagamentos" de 22/11 saiu (não gostou do formato).
- **Só o Kadu autoriza** (nível master). Cristiano e Beth colocam; o que o Kadu coloca já entra autorizado.
- **A agenda não dá baixa.** O "Paguei" registra quem pagou, quando e a forma, ligado à conta, diária ou show:
  serve de apoio para a conciliação. Enquanto a baixa não acontece, aparece "aguardando baixa".
- Grupo de cada categoria: tabela `agp_grupo_categoria` (o Kadu ajusta na própria tela). Extra e músico não entram
  como avulso. Tudo pelas funções `fn_agp_*` (migração `20261123120000_agenda_pagamentos.sql`); tabelas `agp_*` sem acesso direto.

### Reservas pelo link e Brasa (23/11/2026)
- Pré-reserva em ditado.org/reserva (`fn_reserva_publica`, até 18h para o mesmo dia) vai para a Brasa: gatilho
  `trg_reserva_brasa_enfileirar` põe na fila `reservas_brasa_envios` ("criada"; "confirmada" quando a equipe confirma
  em Eventos; "cancelada" quando recusa) e o robô `brasa-reservas-enviar` (pg_cron, 1 min) envia com a chave do Vault
  `brasa_reservas_segredo` (o Kadu cadastra). Só reserva que mandou "criada" manda os outros avisos.
- A aprovação que volta da Brasa (`receber-reserva-brasa`, com `source_channel: "link"` e `external_id`) confirma a
  pré-reserva existente; a etiqueta `brasa:<id>` impede o aviso "confirmada" de voltar para a Brasa.

### Agente do gerente (28/11/2026, etapa 1)
- O Gilberto (papel `gerente_noite` no agente do WhatsApp, mesmo número oficial do estoque) continua com o estoque e ganhou
  reservas (consultar, confirmar ou recusar pré-reserva, igual ao botão de Eventos, que avisa a Brasa) e o Livro da Noite
  (registrar ocorrência; livro fechado vira adendo). Ações `reservas` e `livro` em `agente_permissoes`; tudo por
  `fn_agente_gerente`, que grava em nome da pessoa em `agente_gerente_log`. Escrita só depois do "confirma?". Nada de financeiro.
- Resumo da noite às 16h (pg_cron `agente-gerente-resumo`, 20h UTC) para os papéis em `agente_config.resumo_gerente`:
  reservas confirmadas, pré-reservas esperando resposta, eventos, extras escalados e shows (`fn_agente_gerente_resumo_texto`).
  Fora da janela de 24 h vai o aviso `aviso_estoque` (no máximo 1 a cada 12 h) e a mensagem sai quando ele toca em "Ver".
- **03/12/2026, etapa 3 (vale):** Gilberto, gerente geral e dono (ação `vales`) consultam Vale Ditado pela foto, código ou
  CPF completo e dão a **baixa total** pelo WhatsApp: o robô mostra o que sai, pergunta do documento quando tem álcool e só
  baixa depois do "confirma?". Tudo por `fn_agente_vale` (só service_role), que usa as mesmas regras da tela
  (`fn_vale_resgatar_exec`), grava em nome da pessoa "(WhatsApp)" e registra em `agente_gerente_log`. Nada de financeiro.
- Etapa 2 (extras e ponto pelo WhatsApp) e o Clube do Whisky ainda vão ter plano próprio.

### Andar Operacional (prioridade de pagamento)
- Atualização diária às 6:32 (Cuiabá). Passo a passo em `scripts/operacional/README.md`.
- Prazo: extra da casa 7 dias, extra de fora 2 dias, músico 7 dias.
- A fila de pagar segue o **controle do Cristiano** (saldo nos módulos de Extras e Músicos), desde 10/11.
  A página tem o botão "Atualizar agora" (leva uma cópia de `snapshot.sql`) e gera ordens de pagamento
  para o financeiro (`op/ordens`). A auditoria pelos PIX continua: um PIX só paga diária do mesmo dia ou anterior.
- **Corte do financeiro:** até o dia anterior ao primeiro PIX da Stone sem baixa, controle e financeiro
  têm que bater; diferença ali é real. Depois do corte, o PIX do banco aparece "sem baixa, a
  confirmar" e não abate a dívida sozinho.
- O andar só lê. Nada no financeiro é alterado por ele.
