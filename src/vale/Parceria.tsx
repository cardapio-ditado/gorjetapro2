import { lazy, Suspense, useEffect, useRef, useState } from 'react';
import { useParams } from 'react-router-dom';
import { carregarParceria, ErroRede, type LoteParceria, type ValeCodigo } from './api';
import { Carregando, Logo, RodapeLegal } from './comum';
import { dataBR, reais } from './util';

const QR = lazy(() => import('qrcode.react').then((x) => ({ default: x.QRCodeSVG })));

/**
 * /vale/p/:token — vales de cortesia de um parceiro (ex.: Grupo Gazeta, 4 de R$ 150 por semana).
 * O gerente gera o lote no admin (/vales, aba Parcerias) e manda este link ao parceiro. Cada vale tem o
 * botão "Baixar imagem" para o parceiro mandar ao ganhador. Fora do Pixel (link secreto, ver pixel.ts).
 */
export default function Parceria() {
  const { token = '' } = useParams();
  const [lote, setLote] = useState<LoteParceria | null | undefined>(undefined);
  const [erro, setErro] = useState('');
  useEffect(() => {
    document.title = 'Vale Ditado · Parceria';
    carregarParceria(token).then(setLote).catch((x) => {
      setErro(x instanceof ErroRede ? 'Parece que a internet caiu. Confira e tente de novo.' : 'Deu ruim do nosso lado. Tente de novo em instantes.');
    });
  }, [token]);

  if (erro) return <Fundo><div className="v-alerta" role="alert">{erro}</div></Fundo>;
  if (lote === undefined) return <Fundo><Carregando /></Fundo>;
  if (!lote) return <Fundo><h1 className="v-h2">Link não encontrado.</h1><p className="v-apoio">Confira o link que você recebeu.</p></Fundo>;

  const livres = lote.vales.filter((v) => v.status === 'ativo').length;
  return (
    <Fundo>
      <h1 className="v-h2" style={{ marginBottom: 4 }}>Vales {lote.parceiro}</h1>
      <p className="v-apoio" style={{ margin: 0 }}>
        {lote.vales.length} vales de R$ {reais(lote.vales[0]?.credito_total ?? 0)} para consumir no Ditado, válidos até <b>{dataBR(lote.validade)}</b>.
        {' '}{livres === lote.vales.length ? 'Nenhum usado ainda.' : `${livres} ainda sem uso.`}
      </p>
      <p className="v-legenda" style={{ margin: '4px 0 0' }}>Baixe a imagem de cada vale e mande para quem ganhou. Cada código vale uma vez só.</p>
      <div className="v-pilha" style={{ marginTop: 16 }}>
        {lote.vales.map((v, i) => <CartaoParceria key={v.codigo} v={v} numero={i + 1} parceiro={lote.parceiro} />)}
      </div>
      <RodapeLegal />
    </Fundo>
  );
}

function Fundo({ children }: { children: React.ReactNode }) {
  return <div className="v-fundo"><div className="v-col" style={{ paddingTop: 24 }}><Logo largura={84} />{children}</div></div>;
}

const STATUS: Record<ValeCodigo['status'], string> = {
  ativo: 'Disponível', parcial: 'Em uso', resgatado: 'Usado', vencido: 'Vencido', estornado: 'Cancelado',
};

/** Um vale pronto para virar imagem: logo, valor, QR, código, validade e as regras curtas. */
function CartaoParceria({ v, numero, parceiro }: { v: ValeCodigo; numero: number; parceiro: string }) {
  const area = useRef<HTMLDivElement>(null);
  const [baixando, setBaixando] = useState(false);
  const livre = v.status === 'ativo';

  const baixar = async () => {
    if (!area.current) return;
    setBaixando(true);
    try {
      const html2canvas = (await import('html2canvas')).default;
      const canvas = await html2canvas(area.current, { backgroundColor: '#f5efe6', scale: 2 });
      const a = document.createElement('a');
      a.download = `vale-ditado-${v.codigo}.png`;
      a.href = canvas.toDataURL('image/png');
      a.click();
    } catch { /* aparelho sem suporte */ }
    setBaixando(false);
  };

  return (
    <div className="v-pilha" style={{ gap: 8 }}>
      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
        <b>Vale {numero}</b>
        <span className={`v-status${livre ? '' : ' v-usado'}`}>{STATUS[v.status] ?? 'Disponível'}</span>
      </div>
      <div ref={area} style={{ padding: 4 }}>
        <article className="v-card v-pilha" aria-label={`Vale ${numero}`} style={{ textAlign: 'center' }}>
          <Logo largura={84} />
          <p className="v-legenda" style={{ margin: 0 }}>Cortesia {parceiro}</p>
          <p className="v-h1" style={{ margin: 0 }}>R$ {reais(v.credito_total ?? 0).replace(/,00$/, '')}</p>
          <p style={{ margin: 0, fontWeight: 700 }}>para consumir no Ditado Brasa & Bar</p>
          {livre && (
            <div className="v-qr"><Suspense fallback={<div style={{ width: 180, height: 180 }} />}><QR value={v.codigo} size={180} marginSize={1} /></Suspense></div>
          )}
          <div className="v-codigo">{v.codigo}</div>
          <p className="v-legenda" style={{ margin: 0 }}>Válido até <b>{dataBR(v.validade)}</b> · qualquer dia e horário</p>
          <ul className="v-regras" style={{ margin: 0, textAlign: 'left' }}>
            <li>Mostre este código ao garçom ou no caixa.</li>
            <li>Vale numa visita só: o que sobrar não fica para outro dia.</li>
            <li>Bebida alcoólica só para maiores de 18, com documento com foto.</li>
            <li>Não junta com outras promoções.</li>
          </ul>
        </article>
      </div>
      {livre && <button type="button" className="v-btn" onClick={baixar} disabled={baixando}>{baixando ? 'Gerando imagem…' : `Baixar imagem do vale ${numero}`}</button>}
    </div>
  );
}
