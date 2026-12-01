import { useEffect, useState } from 'react';
import { Link, useLocation } from 'react-router-dom';
import { carregarRegulamento, consultarPorCpf, consultarVale, ErroRede, type ValeCodigo } from './api';
import { CardVale, FaixaTeste, Logo, RodapeLegal } from './comum';

const mascaraCpf = (s: string) => {
  const d = s.replace(/\D/g, '').slice(0, 11);
  return d.replace(/^(\d{3})(\d)/, '$1.$2').replace(/^(\d{3})\.(\d{3})(\d)/, '$1.$2.$3').replace(/\.(\d{3})(\d{1,2})$/, '.$1-$2');
};
const mascaraData = (s: string) => {
  const d = s.replace(/\D/g, '').slice(0, 8);
  return d.replace(/^(\d{2})(\d)/, '$1/$2').replace(/^(\d{2})\/(\d{2})(\d)/, '$1/$2/$3');
};
/** "dd/mm/aaaa" → "aaaa-mm-dd" (ou null se a data não existe). */
const dataIso = (s: string) => {
  const m = /^(\d{2})\/(\d{2})\/(\d{4})$/.exec(s);
  if (!m) return null;
  const [, d, mes, a] = m;
  const dt = new Date(`${a}-${mes}-${d}T12:00:00`);
  return !Number.isNaN(dt.getTime()) && dt.getDate() === Number(d) && dt.getMonth() + 1 === Number(mes) ? `${a}-${mes}-${d}` : null;
};

/**
 * /vale/consultar — CPF completo + data de nascimento informada na compra → todos os vales que a pessoa comprou
 * (Kadu, 01/12). Quem ganhou de presente e tem o código usa "Tenho o código" (código + 3 primeiros números do CPF).
 */
export function Consultar() {
  const [modo, setModo] = useState<'cpf' | 'codigo'>('cpf');
  const [cpf, setCpf] = useState('');
  const [nascimento, setNascimento] = useState('');
  const [codigo, setCodigo] = useState('');
  const [cpf3, setCpf3] = useState('');
  const [vales, setVales] = useState<ValeCodigo[] | null>(null);
  const [erro, setErro] = useState<string | null>(null);
  const [buscando, setBuscando] = useState(false);
  useEffect(() => { document.title = 'Vale Ditado · Consultar meu vale'; }, []);

  const normalizar = (s: string) => {
    const x = s.toUpperCase().replace(/[^A-Z0-9]/g, '').replace(/^DIT/, '').slice(0, 8);
    return x.length > 4 ? `DIT-${x.slice(0, 4)}-${x.slice(4)}` : x ? `DIT-${x}` : '';
  };
  const trocar = (m: 'cpf' | 'codigo') => { setModo(m); setErro(null); setVales(null); };
  const cpfOk = cpf.replace(/\D/g, '').length === 11;
  const nascIso = dataIso(nascimento);

  async function buscar(e: React.FormEvent) {
    e.preventDefault();
    setErro(null); setVales(null); setBuscando(true);
    try {
      if (modo === 'cpf') {
        if (!nascIso) { setErro('Confira a data de nascimento (dia/mês/ano).'); setBuscando(false); return; }
        const r = await consultarPorCpf(cpf, nascIso);
        if (r?.ok && r.vales?.length) setVales(r.vales);
        else if (r?.motivo === 'bloqueado') setErro('Muitas tentativas com este CPF. Espere uma hora ou chame a gente no WhatsApp.');
        else setErro('Não achamos vale com esse CPF e essa data de nascimento. Use os dados de quem comprou. Ganhou de presente? Use "Tenho o código".');
      } else {
        const v = await consultarVale(codigo, cpf3);
        if (v) setVales([v]); else setErro('Código ou CPF não conferem. Confira e tente de novo.');
      }
    } catch (x) {
      setErro(x instanceof ErroRede ? 'Parece que a internet caiu. Confira e tente de novo.' : 'Deu ruim do nosso lado. Tente de novo em instantes.');
    }
    setBuscando(false);
  }

  return (
    <div className="v-fundo">
      <FaixaTeste />
      <div className="v-col" style={{ paddingTop: 24 }}>
        <Link to="/vale" className="v-link">← Voltar aos vales</Link>
        <Logo largura={84} />
        <h1 className="v-h2">Consultar meu vale</h1>
        {modo === 'cpf' ? (
          <form onSubmit={buscar} noValidate>
            <div className="v-campo">
              <label htmlFor="q-cpf-todo">Seu CPF</label>
              <input id="q-cpf-todo" value={cpf} onChange={(e) => setCpf(mascaraCpf(e.target.value))} placeholder="000.000.000-00" inputMode="numeric" autoComplete="off" />
            </div>
            <div className="v-campo">
              <label htmlFor="q-nasc">Data de nascimento (a mesma da compra)</label>
              <input id="q-nasc" value={nascimento} onChange={(e) => setNascimento(mascaraData(e.target.value))} placeholder="dd/mm/aaaa" inputMode="numeric" autoComplete="bday" />
            </div>
            <button type="submit" className="v-cta" disabled={buscando || !cpfOk || nascimento.length < 10}>{buscando ? 'Consultando…' : 'Ver meus vales'}</button>
            <p className="v-legenda" style={{ marginTop: 12 }}>
              Ganhou de presente? <button type="button" className="v-link" onClick={() => trocar('codigo')}>Tenho o código</button>
            </p>
          </form>
        ) : (
          <form onSubmit={buscar} noValidate>
            <div className="v-campo">
              <label htmlFor="q-cod">Código do vale</label>
              <input id="q-cod" value={codigo} onChange={(e) => setCodigo(normalizar(e.target.value))} placeholder="DIT-XXXX-XXXX" autoCapitalize="characters" autoComplete="off" />
            </div>
            <div className="v-campo">
              <label htmlFor="q-cpf">3 primeiros números do CPF do titular</label>
              <input id="q-cpf" value={cpf3} onChange={(e) => setCpf3(e.target.value.replace(/\D/g, '').slice(0, 3))} placeholder="000" inputMode="numeric" autoComplete="off" />
            </div>
            <button type="submit" className="v-cta" disabled={buscando || codigo.length < 13 || cpf3.length < 3}>{buscando ? 'Consultando…' : 'Consultar'}</button>
            <p className="v-legenda" style={{ marginTop: 12 }}>
              Foi você que comprou? <button type="button" className="v-link" onClick={() => trocar('cpf')}>Buscar pelo CPF</button>
            </p>
          </form>
        )}
        {erro && <div className="v-alerta" role="alert">{erro}</div>}
        {vales && (
          <div className="v-pilha" style={{ marginTop: 16 }}>
            {vales.length > 1 && <p className="v-legenda" style={{ margin: 0 }}>{vales.length} vales encontrados.</p>}
            {vales.map((v) => <CardVale key={v.codigo} v={v} />)}
          </div>
        )}
        <RodapeLegal />
      </div>
    </div>
  );
}

/** /vale/regulamento — texto do admin; enquanto não houver, a minuta de docs/textos.md. */
export function Regulamento() {
  const [md, setMd] = useState<string | null>(null);
  const loc = useLocation();
  useEffect(() => {
    document.title = 'Vale Ditado · Regulamento';
    (async () => {
      let texto: string | null = null;
      try { texto = await carregarRegulamento(); } catch { /* usa a minuta */ }
      if (!texto) {
        const bruto = (await import('../../docs/textos.md?raw')).default.replace(/\r\n/g, '\n');
        const ini = bruto.indexOf('### REGULAMENTO DA CAMPANHA');
        const fim = bruto.indexOf('*Beba com moderação', ini);
        texto = ini >= 0 ? bruto.slice(ini, fim > ini ? fim : undefined) : bruto;
      }
      setMd(texto);
    })();
  }, []);
  useEffect(() => {
    if (md && loc.hash) window.setTimeout(() => document.getElementById(loc.hash.slice(1))?.scrollIntoView(), 50);
  }, [md, loc.hash]);

  return (
    <div className="v-fundo">
      <div className="v-col" style={{ paddingTop: 24 }}>
        <Link to="/vale" className="v-link">← Voltar aos vales</Link>
        <div className="v-doc">{md ? <Markdown texto={md} /> : <p className="v-apoio">Carregando…</p>}</div>
        <p className="v-legal" style={{ marginTop: 24 }}>Beba com moderação. Proibido para menores de 18 anos.</p>
        <RodapeLegal />
      </div>
    </div>
  );
}

/** Markdown mínimo do regulamento: títulos, negrito, listas e tabelas. */
function Markdown({ texto }: { texto: string }) {
  const linhas = texto.split('\n');
  const blocos: JSX.Element[] = [];
  const inline = (s: string) => {
    const partes = s.replace(/`/g, '').split(/(\*\*[^*]+\*\*)/g);
    return partes.map((p, i) => (p.startsWith('**') && p.endsWith('**') ? <b key={i}>{p.slice(2, -2)}</b> : <span key={i}>{p.replace(/\*([^*]+)\*/g, '$1')}</span>));
  };
  for (let i = 0; i < linhas.length; i++) {
    const l = linhas[i].trim();
    if (!l) continue;
    if (l.startsWith('|')) {
      const tab: string[][] = [];
      while (i < linhas.length && linhas[i].trim().startsWith('|')) {
        const cel = linhas[i].trim().slice(1, -1).split('|').map((c) => c.trim());
        if (!cel.every((c) => /^-+$/.test(c))) tab.push(cel);
        i++;
      }
      i--;
      blocos.push(
        <table key={i}><tbody>{tab.map((r, k) => <tr key={k}>{r.map((c, j) => (k === 0 ? <th key={j}>{inline(c)}</th> : <td key={j}>{inline(c)}</td>))}</tr>)}</tbody></table>,
      );
    } else if (l.startsWith('### ')) {
      blocos.push(<h3 key={i}>{inline(l.slice(4))}</h3>);
    } else if (/^\*\*\d+\.\s/.test(l)) {
      const id = /privacidade/i.test(l) ? 'privacidade' : undefined;
      blocos.push(<h4 key={i} id={id}>{inline(l.replace(/\*\*/g, ''))}</h4>);
    } else if (l.startsWith('- ')) {
      const itens: string[] = [];
      while (i < linhas.length && linhas[i].trim().startsWith('- ')) { itens.push(linhas[i].trim().slice(2)); i++; }
      i--;
      blocos.push(<ul key={i}>{itens.map((t, k) => <li key={k}>{inline(t)}</li>)}</ul>);
    } else if (!l.startsWith('>') && l !== '---') {
      blocos.push(<p key={i}>{inline(l)}</p>);
    }
  }
  return <>{blocos}</>;
}

export function NaoAchou() {
  return (
    <div className="v-fundo"><div className="v-col" style={{ paddingTop: 48, textAlign: 'center' }}>
      <h1 className="v-h2">Página não encontrada.</h1>
      <Link to="/vale" className="v-cta">Ver os vales</Link>
    </div></div>
  );
}

