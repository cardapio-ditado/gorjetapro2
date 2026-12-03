/**
 * Ferramentas do agente.
 *
 * Cada ferramenta só aparece para quem tem a ação correspondente. A trava de
 * verdade é no banco (fn_agente_executar confere papel e escopo), então mesmo
 * que o modelo chame algo que não devia, a escrita é recusada lá.
 */

import type Anthropic from "npm:@anthropic-ai/sdk@0.127.0";
import type { SupabaseClient } from "npm:@supabase/supabase-js@2";
import type { Pessoa } from "./prompt.ts";

export const ESTOQUES: Record<string, string> = {
  central: "ea043464-d54e-4f42-8e40-4edddc5b4b51",
  bar: "10b3aacf-61b1-4add-91ac-0949d3e7f3a3",
  cozinha: "1da77d06-f428-49b4-afa7-9ffaa90b8557",
};

/** Mensagem que sai pelo WhatsApp para outra pessoa (ex.: aviso de pendência). */
export interface Aviso {
  equipeId: string;
  texto: string;
}

export interface Contexto {
  db: SupabaseClient;
  pessoa: Pessoa;
  avisos: Aviso[];
  /** Bancada: ver_foto_original só enxerga estas mensagens. */
  mensagens?: number[];
}

type Definicao = Anthropic.Tool & { acoes: string[] };

const DEFINICOES: Definicao[] = [
  {
    name: "buscar_itens",
    acoes: ["consultar", "lancar_nota", "transferir", "compras", "emprestimo", "perda", "contagem"],
    description:
      "Procura itens do estoque pelo nome (palavras ou nome parecido). Devolve nome, unidade, custo médio, saldo nos estoques que a pessoa pode ver e a última compra (data, fornecedor, quantidade, custo). Estoque zerado não aparece em saldos: saldos vazio é zerado em todos. Use para achar o item de cada linha da nota, de cada transferência e para consultar saldo.",
    input_schema: {
      type: "object",
      properties: {
        texto: { type: "string", description: "Nome ou parte do nome, ex.: 'agua sem gas', 'corona 600', 'red bull tradicional'." },
        limite: { type: "integer", description: "Máximo de resultados (padrão 5)." },
      },
      required: ["texto"],
    },
  },
  {
    name: "buscar_fornecedor",
    acoes: ["lancar_nota"],
    description: "Procura fornecedor pelo nome ou pelo CNPJ (pode mandar com pontuação).",
    input_schema: {
      type: "object",
      properties: { texto: { type: "string" } },
      required: ["texto"],
    },
  },
  {
    name: "notas_recentes",
    acoes: ["lancar_nota", "consultar"],
    description:
      "Notas de compra lançadas (número, data, valor, quantos itens). Com fornecedor_id, traz só as daquele fornecedor nos últimos 15 dias: use assim antes de lançar, para não duplicar. Sem fornecedor_id, traz todas dos últimos dias.",
    input_schema: {
      type: "object",
      properties: {
        fornecedor_id: { type: "string" },
        dias: { type: "integer", description: "Sem fornecedor: padrão 3, máximo 15. Com fornecedor: padrão 15, máximo 60." },
      },
    },
  },
  {
    name: "salvar_rascunho_nota",
    acoes: ["lancar_nota"],
    description:
      "Guarda a nota montada para a pessoa conferir. Não lança nada. Devolve o número do rascunho e a soma das linhas, que precisa bater com o total da nota.",
    input_schema: {
      type: "object",
      properties: {
        fornecedor_id: { type: "string" },
        numero_documento: { type: "string", description: "Número da nota. Vazio se não houver." },
        data_compra: { type: "string", description: "AAAA-MM-DD" },
        total_nota: { type: "number", description: "Valor total pago, já com descontos." },
        observacoes: { type: "string" },
        itens: {
          type: "array",
          items: {
            type: "object",
            properties: {
              item_id: { type: "string" },
              nome: { type: "string", description: "Nome do item no sistema." },
              quantidade: { type: "number", description: "Na unidade do sistema." },
              custo_unitario: { type: "number", description: "Já com o desconto rateado." },
            },
            required: ["item_id", "nome", "quantidade", "custo_unitario"],
          },
        },
        resumo: { type: "string", description: "Uma linha: fornecedor, número e total. Ex.: 'De Ville 97380 · R$ 839,00'." },
      },
      required: ["fornecedor_id", "data_compra", "total_nota", "itens", "resumo"],
    },
  },
  {
    name: "lancar_nota",
    acoes: ["lancar_nota"],
    description:
      "Lança no estoque Central a nota de um rascunho. Só use depois que a pessoa confirmou o resumo na mensagem mais recente. Conforme o papel, a nota pode ficar pendente de aprovação.",
    input_schema: {
      type: "object",
      properties: {
        rascunho_id: { type: "integer" },
        forcar: { type: "boolean", description: "Lança mesmo parecendo duplicada (mesmo fornecedor, data e valor). Só com confirmação explícita." },
      },
      required: ["rascunho_id"],
    },
  },
  {
    name: "transferir",
    acoes: ["transferir"],
    description: "Registra transferência entre estoques. Limita ao saldo da origem e avisa o que faltou.",
    input_schema: {
      type: "object",
      properties: {
        de: { type: "string", enum: ["central", "bar", "cozinha"] },
        para: { type: "string", enum: ["central", "bar", "cozinha"] },
        itens: {
          type: "array",
          items: {
            type: "object",
            properties: {
              item_id: { type: "string" },
              quantidade: { type: "number", description: "Na unidade do sistema (fardo de 12 = 12)." },
            },
            required: ["item_id", "quantidade"],
          },
        },
        data: { type: "string", description: "AAAA-MM-DD. Omitir para hoje. Até 3 dias para trás." },
        motivo: { type: "string" },
      },
      required: ["de", "para", "itens"],
    },
  },
  {
    name: "movimentos_item",
    acoes: ["consultar"],
    description: "Linha do tempo de um item: compras, transferências, vendas da Zig, contagens e ajustes.",
    input_schema: {
      type: "object",
      properties: {
        item_id: { type: "string" },
        dias: { type: "integer", description: "Padrão 3, máximo 15." },
      },
      required: ["item_id"],
    },
  },
  {
    name: "vendas_zig",
    acoes: ["consultar"],
    description: "Vendas da Zig de um dia, por produto (as que já foram baixadas no estoque, normalmente até o dia anterior).",
    input_schema: {
      type: "object",
      properties: {
        data: { type: "string", description: "AAAA-MM-DD" },
        texto: { type: "string", description: "Filtra produtos pelo nome." },
      },
      required: ["data"],
    },
  },
  {
    name: "relatorio_do_dia",
    acoes: ["relatorio"],
    description:
      "Relatório de um dia: vendas e baixa da Zig, furos no Bar e na Cozinha, notas, transferências, empréstimos, perdas, contagens, caderno de bordo, pendências e zerados no Central. O relatório vai sozinho numa mensagem separada, logo depois da sua resposta: não repita o conteúdo.",
    input_schema: {
      type: "object",
      properties: {
        data: { type: "string", description: "AAAA-MM-DD. Omitir para ontem, o último dia fechado (\"relatório\" sem data é o de ontem)." },
      },
    },
  },
  {
    name: "abrir_contagem",
    acoes: ["contagem"],
    description:
      "Abre a contagem de um setor, ou continua a que já está aberta nele (da tela ou do WhatsApp). Auditoria por padrão: diferença passa por aprovação. Diária só se a pessoa pedir.",
    input_schema: {
      type: "object",
      properties: {
        estoque: { type: "string", enum: ["central", "bar", "cozinha"] },
        modo: { type: "string", enum: ["auditoria", "diaria"] },
      },
      required: ["estoque"],
    },
  },
  {
    name: "anotar_contagem",
    acoes: ["contagem"],
    description:
      "Anota o que foi contado num local (freezer, prateleira, depósito). Por padrão soma ao que já tinha naquele local; o total do item é a soma dos locais. Para corrigir um local, modo substituir. Devolve, lido do banco depois de gravar, o total do item somando todas as folhas abertas do estoque (itens[].total_contado e partes), os itens fora do setor e os itens em confirmar_antes, que NÃO foram gravados (zerar ou reduzir com saída de R$ 300 ou mais).",
    input_schema: {
      type: "object",
      properties: {
        estoque: { type: "string", enum: ["central", "bar", "cozinha"] },
        local: { type: "string", description: "Onde foi contado, como a pessoa disse. Ex.: 'Freezer 1', 'Fardos fechados'." },
        itens: {
          type: "array",
          items: {
            type: "object",
            properties: {
              item_id: { type: "string" },
              quantidade: { type: "number", description: "Na unidade do sistema, já convertida (prateleira, fileira, fardo)." },
            },
            required: ["item_id", "quantidade"],
          },
        },
        modo: { type: "string", enum: ["somar", "substituir"], description: "Padrão somar." },
        apagar_parte: { type: "boolean", description: "Com substituir e quantidade 0: tira o local da conta do item (foi anotado por engano)." },
        incluir_fora_do_setor: { type: "boolean", description: "Só depois que a pessoa confirmar que o item está mesmo nesse setor." },
        confirmado: { type: "boolean", description: "Só para os itens que voltaram em confirmar_antes, depois que a pessoa confirmou o nome exato e a quantidade na mensagem mais recente." },
      },
      required: ["estoque", "local", "itens"],
    },
  },
  {
    name: "situacao_contagem",
    acoes: ["contagem"],
    description:
      "Como está a contagem aberta: cada item contado (partes por local, total, sistema, diferença em quantidade e R$, da maior para a menor) e os itens do setor ainda não contados.",
    input_schema: {
      type: "object",
      properties: { estoque: { type: "string", enum: ["central", "bar", "cozinha"] } },
      required: ["estoque"],
    },
  },
  {
    name: "concluir_contagem",
    acoes: ["contagem"],
    description:
      "Fecha a contagem. Só use depois que a pessoa confirmou o resumo na mensagem mais recente. Item não contado não muda. Com o Bar e o Central abertos, recusa (status cruzar_antes, nada fechado) até o cruzamento ter sido mostrado, e devolve o cruzamento. Auditoria com diferença: se a pessoa pode aprovar, o saldo é acertado na hora; se não, fica aguardando aprovação e quem aprova é avisado. Devolve valor_faltas, valor_sobras e valor_liquido por item.",
    input_schema: {
      type: "object",
      properties: { estoque: { type: "string", enum: ["central", "bar", "cozinha"] } },
      required: ["estoque"],
    },
  },
  {
    name: "cruzar_bar_central",
    acoes: ["contagem"],
    description:
      "Com as contagens do Bar e do Central abertas: o mesmo item faltando num e sobrando no outro (provável transferência não lançada, com quantidade, de onde e para onde) e os itens com diferença no Bar que não foram contados no Central. Não mexe em saldo: só marca nas folhas que o cruzamento foi feito, o que libera o fechamento.",
    input_schema: { type: "object", properties: {} },
  },
  {
    name: "transferencia_da_contagem",
    acoes: ["transferir"],
    description:
      "Lança uma transferência não lançada achada no cruzamento e corrige a folha das contagens abertas, para a diferença não contar duas vezes. Use em vez de transferir durante a contagem, só depois que a pessoa confirmar.",
    input_schema: {
      type: "object",
      properties: {
        item_id: { type: "string" },
        quantidade: { type: "number" },
        de: { type: "string", enum: ["central", "bar"] },
        para: { type: "string", enum: ["central", "bar"] },
      },
      required: ["item_id", "quantidade", "de", "para"],
    },
  },
  {
    name: "cancelar_contagem",
    acoes: ["contagem"],
    description: "Cancela a contagem aberta do setor, sem mexer em saldo. Só se a pessoa pedir.",
    input_schema: {
      type: "object",
      properties: { estoque: { type: "string", enum: ["central", "bar", "cozinha"] } },
      required: ["estoque"],
    },
  },
  {
    name: "lista_compras",
    acoes: ["compras"],
    description: "Itens abaixo do ponto de pedido no Central, com quanto comprar.",
    input_schema: { type: "object", properties: {} },
  },
  {
    name: "buscar_vizinho",
    acoes: ["emprestimo"],
    description: "Procura vizinho (bar ou restaurante com quem trocamos mercadoria) pelo nome. Vazio lista todos.",
    input_schema: {
      type: "object",
      properties: { texto: { type: "string" } },
    },
  },
  {
    name: "emprestimos_abertos",
    acoes: ["emprestimo"],
    description: "Empréstimos em aberto com vizinhos, dos dois lados: o que pegamos (devemos) e o que emprestamos (nos devem), com quanto falta devolver.",
    input_schema: { type: "object", properties: {} },
  },
  {
    name: "registrar_emprestimo",
    acoes: ["emprestimo"],
    description:
      "Registra empréstimo com um vizinho. 'pegamos': a mercadoria entra no estoque e ficamos devendo. 'emprestamos': sai do estoque e o vizinho fica devendo. Conforme o papel, fica pendente de aprovação.",
    input_schema: {
      type: "object",
      properties: {
        vizinho_id: { type: "string" },
        sentido: { type: "string", enum: ["pegamos", "emprestamos"] },
        estoque: { type: "string", enum: ["central", "bar", "cozinha"], description: "De onde a mercadoria saiu ou para onde entrou." },
        itens: {
          type: "array",
          items: {
            type: "object",
            properties: {
              item_id: { type: "string" },
              quantidade: { type: "number", description: "Na unidade do sistema." },
            },
            required: ["item_id", "quantidade"],
          },
        },
        observacoes: { type: "string" },
        resumo: { type: "string", description: "Uma linha. Ex.: 'Pegamos 50 L de chopp com o Choppão'." },
      },
      required: ["vizinho_id", "sentido", "estoque", "itens", "resumo"],
    },
  },
  {
    name: "devolver_emprestimo",
    acoes: ["emprestimo"],
    description:
      "Dá baixa (total ou parcial) num empréstimo em aberto: quando nós devolvemos o que pegamos ou quando o vizinho devolve o que emprestamos. Pegue o emprestimo_id em emprestimos_abertos.",
    input_schema: {
      type: "object",
      properties: {
        emprestimo_id: { type: "string" },
        quantidade: { type: "number", description: "Omitir para devolver tudo o que falta." },
        estoque: { type: "string", enum: ["central", "bar", "cozinha"], description: "Só se a devolução sair ou entrar num estoque diferente do empréstimo." },
        resumo: { type: "string", description: "Uma linha. Ex.: 'Devolvemos 24 Original 600 ao Original'." },
      },
      required: ["emprestimo_id", "resumo"],
    },
  },
  {
    name: "registrar_perda",
    acoes: ["perda"],
    description:
      "Baixa mercadoria perdida: cerveja choca, produto vencido, garrafa quebrada, comida estragada, bebida derramada. Sai do estoque como perda, separada de venda e de ajuste de contagem. Grava na hora.",
    input_schema: {
      type: "object",
      properties: {
        estoque: { type: "string", enum: ["central", "bar", "cozinha"], description: "Onde a mercadoria estava." },
        motivo: { type: "string", enum: ["choca/vencida", "quebrou", "estragou", "derramou", "outro"] },
        itens: {
          type: "array",
          items: {
            type: "object",
            properties: {
              item_id: { type: "string" },
              quantidade: { type: "number", description: "Na unidade do sistema." },
            },
            required: ["item_id", "quantidade"],
          },
        },
        detalhe: { type: "string", description: "O que aconteceu, nas palavras da pessoa. Ex.: '2 garrafas chocas no fundo do freezer'." },
        data: { type: "string", description: "AAAA-MM-DD. Omitir para hoje. Até 3 dias para trás." },
      },
      required: ["estoque", "motivo", "itens"],
    },
  },
  {
    name: "perdas_periodo",
    acoes: ["perda", "consultar"],
    description: "Perdas registradas nos últimos dias: total em R$, total por motivo e cada lançamento.",
    input_schema: {
      type: "object",
      properties: { dias: { type: "integer", description: "Padrão 7, máximo 60." } },
    },
  },
  {
    name: "ver_foto_original",
    acoes: ["lancar_nota", "consultar"],
    description:
      "Mostra as fotos (ou PDFs) que a pessoa mandou nas últimas 3 horas, a imagem em si. Use só quando a transcrição automática tiver aviso, faltar algo, ou a pessoa disser que não bate com a foto.",
    input_schema: {
      type: "object",
      properties: { quantas: { type: "integer", description: "Quantas fotos, das mais recentes (padrão 1, máximo 3)." } },
    },
  },
  {
    name: "pendencias_abertas",
    acoes: ["aprovar"],
    description: "Pendências aguardando aprovação.",
    input_schema: { type: "object", properties: {} },
  },
  {
    name: "decidir_pendencia",
    acoes: ["aprovar"],
    description: "Aprova ou recusa uma pendência. Quem pediu é avisado.",
    input_schema: {
      type: "object",
      properties: {
        pendencia_id: { type: "integer" },
        aprovar: { type: "boolean" },
        motivo: { type: "string" },
      },
      required: ["pendencia_id", "aprovar"],
    },
  },

  // Gerente da noite (etapa 1, 28/11/2026): reservas e Livro da Noite. Nada de financeiro.
  {
    name: "reservas_da_noite",
    acoes: ["reservas"],
    description: "Reservas de uma noite (confirmadas e pré-reservas do link), pré-reservas de hoje em diante esperando resposta, eventos, extras escalados e shows. Sem data, é a noite de hoje (a noite vai até 6h).",
    input_schema: {
      type: "object",
      properties: { data: { type: "string", description: "AAAA-MM-DD. Omita para a noite de hoje." } },
    },
  },
  {
    name: "resumo_da_noite",
    acoes: ["reservas"],
    description: "O mesmo resumo que sai às 16h (reservas, pré-reservas, eventos, extras e shows), pronto para mandar. Use quando a pessoa pedir o resumo.",
    input_schema: {
      type: "object",
      properties: { data: { type: "string", description: "AAAA-MM-DD. Omita para a noite de hoje." } },
    },
  },
  {
    name: "responder_pre_reserva",
    acoes: ["reservas"],
    description: "Confirma ou recusa uma pré-reserva (o reserva_id vem de reservas_da_noite). Igual ao botão da tela de Eventos: a do link também avisa a Brasa. Só chame depois do sim da pessoa na mensagem mais recente. Devolve o link para avisar o cliente no WhatsApp.",
    input_schema: {
      type: "object",
      properties: {
        reserva_id: { type: "string" },
        confirmar: { type: "boolean", description: "true confirma, false recusa." },
      },
      required: ["reserva_id", "confirmar"],
    },
  },
  {
    name: "livro_da_noite",
    acoes: ["livro"],
    description: "O que já foi registrado no Livro da Noite de uma data (ocorrências e adendos) e quantas pendências de noites anteriores estão abertas.",
    input_schema: {
      type: "object",
      properties: { data: { type: "string", description: "AAAA-MM-DD. Omita para a noite de hoje." } },
    },
  },
  {
    name: "registrar_ocorrencia",
    acoes: ["livro"],
    description: "Registra uma ocorrência no Livro da Noite, em nome de quem está falando. Se o livro daquela noite já estiver fechado, entra como adendo. Só chame depois do sim da pessoa na mensagem mais recente.",
    input_schema: {
      type: "object",
      properties: {
        data: { type: "string", description: "AAAA-MM-DD da noite (a noite vai até 6h). Omita para a noite de hoje. Só as últimas 7 noites." },
        setor: { type: "string", enum: ["salao", "bar", "cozinha", "caixa", "seguranca", "limpeza", "estoque", "manutencao", "geral"] },
        tipo: { type: "string", enum: ["pessoal", "cliente", "falta_produto", "equipamento", "seguranca", "elogio", "outro"] },
        gravidade: { type: "string", enum: ["info", "atencao", "grave"] },
        texto: { type: "string", description: "O que aconteceu, com as palavras da pessoa, corrigindo só erro de transcrição." },
        envolvidos: { type: "string", description: "Nomes de quem estava envolvido, se a pessoa disser." },
        precisa_providencia: { type: "boolean", description: "true quando alguém precisa resolver algo depois (conserto, compra, conversa)." },
        responsavel: { type: "string", description: "Quem deve resolver, se a pessoa disser." },
      },
      required: ["setor", "tipo", "gravidade", "texto"],
    },
  },

  // Vale Ditado (etapa 3, 03/12/2026): consultar e dar baixa total, com as travas da tela de resgate.
  {
    name: "ler_vale",
    acoes: ["vales"],
    description: "Consulta um Vale Ditado pelo código (DIT-XXXX-XXXX, da foto ou digitado) ou lista os vales de um cliente pelo CPF completo. Devolve o produto, o titular (nome curto), a validade, a situação, o que sai na baixa (sai_na_baixa; no Vale 100/200, credito_a_abater), se tem bebida alcoólica e se pode dar baixa (pode_baixar e motivo).",
    input_schema: {
      type: "object",
      properties: {
        codigo: { type: "string", description: "Código do vale, como está no vale ou na foto." },
        cpf: { type: "string", description: "CPF completo do cliente (11 números), só quando não houver código." },
      },
    },
  },
  {
    name: "baixar_vale",
    acoes: ["vales"],
    description: "Dá baixa no vale inteiro de uma vez (todos os itens, o brinde e, no Vale 100/200, o crédito todo), em nome de quem está falando. Só chame depois do sim da pessoa na mensagem mais recente, para este código. Com bebida alcoólica, só com o documento com foto do titular conferido.",
    input_schema: {
      type: "object",
      properties: {
        codigo: { type: "string" },
        documento_conferido: { type: "boolean", description: "true se a pessoa disse que conferiu o documento com foto do titular." },
        alcool_na_conta: { type: "boolean", description: "Só no Vale 100/200: true se a conta tem bebida alcoólica." },
        comanda: { type: "string", description: "Mesa ou comanda da ZIG, se a pessoa disser." },
      },
      required: ["codigo"],
    },
  },
];

export function ferramentasPara(p: Pessoa): Anthropic.Tool[] {
  const acoes = new Set(p.permissoes.map((x) => x.acao));
  return DEFINICOES
    .filter((d) => d.acoes.some((a) => acoes.has(a)))
    .map(({ acoes: _a, ...tool }) => tool);
}

function base64(bytes: Uint8Array): string {
  let bin = "";
  for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(bin);
}

/** Fotos recentes da pessoa, para o agente olhar a imagem quando a transcrição não basta. */
async function fotosRecentes(ctx: Contexto, quantas: number) {
  const desde = new Date(Date.now() - 3 * 3600 * 1000).toISOString();
  let busca = ctx.db
    .from("agente_mensagens")
    .select("midia_path, criado_em")
    .eq("equipe_id", ctx.pessoa.id)
    .eq("direcao", "entrada")
    .not("midia_path", "is", null)
    .neq("tipo", "audio")
    .gte("criado_em", desde);
  busca = ctx.mensagens ? busca.in("id", ctx.mensagens) : busca.neq("status", "ignorada");
  const { data } = await busca.order("id", { ascending: false }).limit(Math.min(Math.max(quantas, 1), 3));
  const imagens: { mime: string; b64: string }[] = [];
  for (const m of (data ?? []).reverse()) {
    const { data: arq } = await ctx.db.storage.from("agente-whatsapp").download(m.midia_path);
    if (!arq) continue;
    const mime = arq.type === "image/jpg" ? "image/jpeg" : arq.type;
    imagens.push({ mime, b64: base64(new Uint8Array(await arq.arrayBuffer())) });
  }
  if (!imagens.length) return { status: "vazio", motivo: "Nenhuma foto desta pessoa nas últimas 3 horas." };
  return { __imagens: imagens, texto: `${imagens.length} foto(s) mais recente(s), da mais antiga para a mais nova:` };
}

/** Tira do resultado da busca o que só gasta token: estoque zerado e espaço sobrando nos nomes. */
function enxugarItens(lista: any) {
  if (!Array.isArray(lista)) return lista;
  return lista.map((i) => ({
    ...i,
    saldos: Object.fromEntries(Object.entries(i.saldos ?? {}).filter(([, v]) => Number(v) !== 0)),
    ...(i.ultima_compra ? { ultima_compra: { ...i.ultima_compra, fornecedor: String(i.ultima_compra.fornecedor ?? "").trim() } } : {}),
  }));
}

/**
 * Número da nota só com dígitos e sem zero à esquerda ("000.102.460" vira
 * "102460"), que é como as notas já estão no sistema. A trava de duplicada
 * compara o número exato. Número com letra fica como veio.
 */
function normalizarNumero(n: unknown): string {
  const s = String(n ?? "").trim();
  if (!/^[\d.\-\s\/]+$/.test(s)) return s;
  return s.replace(/\D/g, "").replace(/^0+(?=\d)/, "");
}

async function rpc(db: SupabaseClient, nome: string, args: Record<string, unknown>) {
  const { data, error } = await db.rpc(nome, args);
  if (error) throw new Error(error.message);
  return data;
}

const ROTULOS_PENDENCIA: Record<string, string> = {
  lancar_nota: "🧾 nota",
  transferir: "🔁 transferência",
  emprestimo: "🤝 empréstimo",
  perda: "🗑️ perda",
};

/** Se a ação virou pendência, avisa quem aprova. Vale para qualquer ação. */
async function sePendente(ctx: Contexto, acao: string, r: any) {
  if (r?.status !== "pendente") return r;
  const { data: pend } = await ctx.db.from("agente_pendencias").select("id, resumo").eq("id", r.pendencia_id).single();
  const [icone, nome] = (ROTULOS_PENDENCIA[acao] ?? `📌 ${acao}`).split(" ");
  await avisarAprovadores(ctx,
    `${icone} *Pendência ${pend?.id}*: ${nome} de ${ctx.pessoa.nome}\n${pend?.resumo ?? ""}\n\nResponda *aprovar ${pend?.id}* ou *recusar ${pend?.id} motivo*.`);
  return r;
}

/** Avisa quem pode aprovar (menos quem pediu). */
async function avisarAprovadores(ctx: Contexto, texto: string) {
  const { data: perms } = await ctx.db.from("agente_permissoes").select("papel").eq("acao", "aprovar");
  const papeis = (perms ?? []).map((p) => p.papel);
  if (!papeis.length) return;
  const { data: gente } = await ctx.db
    .from("agente_equipe").select("id")
    .in("papel", papeis).eq("ativo", true).not("telefone", "is", null);
  for (const g of gente ?? []) {
    if (g.id !== ctx.pessoa.id) ctx.avisos.push({ equipeId: g.id, texto });
  }
}

/**
 * Ferramentas de contagem rodam uma de cada vez: o modelo pede várias em paralelo e duas
 * anotações do mesmo item ao mesmo tempo perdiam uma das partes (e abriam folha duplicada em 06/11).
 */
let filaContagem: Promise<unknown> = Promise.resolve();
function emFila<T>(f: () => Promise<T>): Promise<T> {
  const p = filaContagem.then(f, f);
  filaContagem = p.catch(() => {});
  return p;
}

export async function executarFerramenta(
  nome: string,
  entrada: Record<string, any>,
  ctx: Contexto,
): Promise<unknown> {
  const { db, pessoa } = ctx;
  const permitidas = new Set(ferramentasPara(pessoa).map((t) => t.name));
  if (!permitidas.has(nome)) return { status: "negado", motivo: "Ferramenta fora do papel desta pessoa." };

  switch (nome) {
    case "buscar_itens":
      return enxugarItens(await rpc(db, "fn_agente_buscar_itens", { p_equipe: pessoa.id, p_texto: String(entrada.texto ?? ""), p_limite: entrada.limite ?? 5 }));

    case "buscar_fornecedor":
      return rpc(db, "fn_agente_buscar_fornecedor", { p_texto: String(entrada.texto ?? "") });

    case "notas_recentes":
      if (entrada.fornecedor_id) {
        return rpc(db, "fn_agente_notas_fornecedor", { p_fornecedor: entrada.fornecedor_id, p_dias: entrada.dias ?? 15 });
      }
      return rpc(db, "fn_agente_notas_recentes", { p_dias: entrada.dias ?? 3 });

    case "salvar_rascunho_nota": {
      const itens = Array.isArray(entrada.itens) ? entrada.itens : [];
      if (!itens.length) return { status: "erro", motivo: "Nota sem itens." };
      const soma = itens.reduce((s: number, i: any) => s + Number(i.quantidade) * Number(i.custo_unitario), 0);
      const args = {
        fornecedor_id: entrada.fornecedor_id,
        numero_documento: normalizarNumero(entrada.numero_documento),
        data_compra: entrada.data_compra,
        observacoes: entrada.observacoes ?? "",
        itens: itens.map((i: any) => ({ item_id: i.item_id, nome: i.nome, quantidade: Number(i.quantidade), custo_unitario: Number(i.custo_unitario) })),
      };
      const id = await rpc(db, "fn_agente_rascunho_salvar", {
        p_equipe: pessoa.id, p_acao: "lancar_nota", p_args: args, p_resumo: String(entrada.resumo ?? ""),
      });
      const total = Number(entrada.total_nota ?? 0);
      return {
        rascunho_id: id,
        soma_das_linhas: Number(soma.toFixed(2)),
        total_nota: total,
        diferenca: Number((soma - total).toFixed(2)),
        confere: Math.abs(soma - total) < 0.05,
      };
    }

    case "lancar_nota": {
      const r = await rpc(db, "fn_agente_executar", {
        p_pessoa: pessoa.id, p_acao: "lancar_nota",
        p_args: { rascunho_id: entrada.rascunho_id, ...(entrada.forcar ? { forcar: true } : {}) },
      });
      return sePendente(ctx, "lancar_nota", r);
    }

    case "transferir": {
      const de = ESTOQUES[String(entrada.de)];
      const para = ESTOQUES[String(entrada.para)];
      if (!de || !para || de === para) return { status: "erro", motivo: "Origem ou destino inválido." };
      const r = await rpc(db, "fn_agente_executar", {
        p_pessoa: pessoa.id, p_acao: "transferir",
        p_args: {
          de, para, itens: entrada.itens ?? [],
          ...(entrada.data ? { data: entrada.data } : {}),
          ...(entrada.motivo ? { motivo: entrada.motivo } : {}),
        },
      });
      return sePendente(ctx, "transferir", r);
    }

    case "buscar_vizinho":
      return rpc(db, "fn_agente_buscar_vizinho", { p_texto: String(entrada.texto ?? "") });

    case "emprestimos_abertos":
      return rpc(db, "fn_agente_emprestimos_abertos", {});

    case "registrar_emprestimo": {
      const r = await rpc(db, "fn_agente_executar", {
        p_pessoa: pessoa.id, p_acao: "emprestimo",
        p_args: {
          operacao: "registrar", vizinho_id: entrada.vizinho_id, sentido: entrada.sentido,
          estoque_id: ESTOQUES[String(entrada.estoque ?? "central")] ?? ESTOQUES.central,
          itens: entrada.itens ?? [], observacoes: entrada.observacoes ?? "", resumo: entrada.resumo ?? "",
        },
      });
      return sePendente(ctx, "emprestimo", r);
    }

    case "devolver_emprestimo": {
      const r = await rpc(db, "fn_agente_executar", {
        p_pessoa: pessoa.id, p_acao: "emprestimo",
        p_args: {
          operacao: "devolver", emprestimo_id: entrada.emprestimo_id,
          ...(entrada.quantidade != null ? { quantidade: entrada.quantidade } : {}),
          ...(ESTOQUES[String(entrada.estoque)] ? { estoque_id: ESTOQUES[String(entrada.estoque)] } : {}),
          resumo: entrada.resumo ?? "",
        },
      });
      return sePendente(ctx, "emprestimo", r);
    }

    case "registrar_perda": {
      const estoque = ESTOQUES[String(entrada.estoque)];
      if (!estoque) return { status: "erro", motivo: "Estoque inválido." };
      const r = await rpc(db, "fn_agente_executar", {
        p_pessoa: pessoa.id, p_acao: "perda",
        p_args: {
          estoque_id: estoque, motivo: entrada.motivo ?? "outro", itens: entrada.itens ?? [],
          ...(entrada.detalhe ? { detalhe: entrada.detalhe } : {}),
          ...(entrada.data ? { data: entrada.data } : {}),
        },
      });
      return sePendente(ctx, "perda", r);
    }

    case "ver_foto_original":
      return fotosRecentes(ctx, Number(entrada.quantas) || 1);

    case "perdas_periodo":
      return rpc(db, "fn_agente_perdas", { p_equipe: pessoa.id, p_dias: entrada.dias ?? 7 });

    case "movimentos_item":
      return rpc(db, "fn_agente_movimentos", { p_equipe: pessoa.id, p_item: entrada.item_id, p_dias: entrada.dias ?? 3 });

    case "vendas_zig":
      return rpc(db, "fn_agente_vendas_zig", { p_data: entrada.data, p_texto: entrada.texto ?? null });

    case "relatorio_do_dia": {
      // O texto já vem pronto do banco: vai direto como mensagem, sem passar
      // pelo modelo (são uns 3 mil caracteres que ele só copiaria).
      const r = await rpc(db, "fn_relatorio_dia", { p_data: entrada.data || null }) as { data: string; texto: string };
      ctx.avisos.push({ equipeId: pessoa.id, texto: r.texto });
      return { status: "enviado", data: r.data, instrucao: "O relatório sai numa mensagem logo depois da sua. Responda só uma linha curta." };
    }

    case "abrir_contagem":
    case "anotar_contagem":
    case "situacao_contagem":
    case "concluir_contagem":
    case "cancelar_contagem": {
      const estoque = ESTOQUES[String(entrada.estoque)];
      if (!estoque) return { status: "erro", motivo: "Estoque inválido." };
      const op = nome.replace("_contagem", "");
      const { estoque: _e, ...resto } = entrada;
      const r = await emFila(() => rpc(db, "fn_agente_contagem", { p_pessoa: pessoa.id, p_op: op, p_args: { ...resto, estoque_id: estoque } })) as any;
      if (op === "concluir" && r?.status === "aguardando_aprovacao") {
        const valor = Number(r.valor ?? 0).toLocaleString("pt-BR", { style: "currency", currency: "BRL" });
        await avisarAprovadores(ctx,
          `📋 *Contagem do ${String(r.estoque ?? entrada.estoque).replace("Estoque ", "")}* de ${pessoa.nome} aguardando aprovação: ${r.diferencas} diferença(s), ${valor}.\nAprove no sistema em Estoque → ${r.onde_aprovar ?? "Aprovar diferenças"}.`);
      }
      return r;
    }

    case "cruzar_bar_central":
      return emFila(() => rpc(db, "fn_agente_contagem_cruzar", { p_pessoa: pessoa.id }));

    case "transferencia_da_contagem": {
      const de = ESTOQUES[String(entrada.de)];
      const para = ESTOQUES[String(entrada.para)];
      if (!de || !para || de === para) return { status: "erro", motivo: "Origem ou destino inválido." };
      const r = await emFila(() => rpc(db, "fn_agente_contagem_transferir", {
        p_pessoa: pessoa.id, p_item: entrada.item_id, p_qtd: entrada.quantidade, p_de: de, p_para: para,
      }));
      return sePendente(ctx, "transferir", r);
    }

    case "lista_compras": {
      const lista = await rpc(db, "fn_agente_lista_compras", {}) as unknown[];
      return { total: lista.length, itens: lista.slice(0, 60) };
    }

    case "pendencias_abertas":
      return rpc(db, "fn_agente_pendencias_abertas", {});

    case "reservas_da_noite":
      return rpc(db, "fn_agente_gerente", { p_pessoa: pessoa.id, p_op: "noite", p_args: { data: entrada.data ?? null } });

    case "resumo_da_noite":
      return rpc(db, "fn_agente_gerente", { p_pessoa: pessoa.id, p_op: "resumo", p_args: { data: entrada.data ?? null } });

    case "livro_da_noite":
      return rpc(db, "fn_agente_gerente", { p_pessoa: pessoa.id, p_op: "livro", p_args: { data: entrada.data ?? null } });

    case "registrar_ocorrencia":
      return rpc(db, "fn_agente_gerente", { p_pessoa: pessoa.id, p_op: "registrar_ocorrencia", p_args: entrada });

    case "ler_vale":
      return rpc(db, "fn_agente_vale", {
        p_pessoa: pessoa.id, p_op: "ler", p_args: { codigo: entrada.codigo ?? null, cpf: entrada.cpf ?? null },
      });

    case "baixar_vale":
      return rpc(db, "fn_agente_vale", {
        p_pessoa: pessoa.id, p_op: "baixar",
        p_args: {
          codigo: entrada.codigo, documento_conferido: entrada.documento_conferido === true,
          alcool_na_conta: entrada.alcool_na_conta === true, comanda: entrada.comanda ?? null,
        },
      });

    case "responder_pre_reserva": {
      const r = await rpc(db, "fn_agente_gerente", {
        p_pessoa: pessoa.id, p_op: "responder_reserva",
        p_args: { reserva_id: entrada.reserva_id, confirmar: entrada.confirmar },
      }) as Record<string, unknown> | null;
      // O telefone do cliente não vai para o modelo: vira só o link pronto para avisar.
      if (r && typeof r.whats_cliente === "string") {
        r.avisar_cliente = `https://wa.me/${r.whats_cliente}?text=${encodeURIComponent(String(r.mensagem_cliente ?? ""))}`;
      }
      if (r) delete r.whats_cliente;
      return r;
    }

    case "decidir_pendencia": {
      const r = await rpc(db, "fn_agente_decidir", {
        p_pessoa: pessoa.id, p_pendencia: entrada.pendencia_id,
        p_aprovar: Boolean(entrada.aprovar), p_motivo: entrada.motivo ?? null,
      }) as any;
      if (r?.solicitante_id && r.solicitante_id !== pessoa.id) {
        const msg = r.status === "aprovada"
          ? `✅ A pendência ${entrada.pendencia_id} foi *aprovada* por ${pessoa.nome} e já está registrada no sistema.`
          : r.status === "recusada"
          ? `❌ A pendência ${entrada.pendencia_id} foi *recusada* por ${pessoa.nome}${entrada.motivo ? `: ${entrada.motivo}` : "."}`
          : r.status === "duplicada"
          ? `ℹ️ A pendência ${entrada.pendencia_id} não foi lançada porque a nota já estava no sistema.`
          : null;
        if (msg) ctx.avisos.push({ equipeId: r.solicitante_id, texto: msg });
      }
      return r;
    }
  }
  return { status: "erro", motivo: `Ferramenta desconhecida: ${nome}` };
}
