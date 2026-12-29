# BaroSlope iOS v1.1

Navegador offline-first de eficiência preditiva (lógica Volvo I-See) para iOS usando barômetro (`CMAltimeter`) + GPS (`CoreLocation`) + MapKit com cache offline de OpenStreetMap.

## Novidades da v1.1
- **Escala 1:1 corrigida:** removido o fator de atenuação `0,28` da v1.0, mantendo rejeição de golpes de pressão e congelamento + settle de 4,5 s em paradas.
- **Compensação de lag de 4,5 s:** buffer circular de GPS emparelha cada variação barométrica com a coordenada exata onde o veículo estava 4,5 s antes ($r = 0{,}95$ ida × volta).
- **Lookahead e aprendizado bidirecionais:** leitura e fusão automática nos dois sentidos ($180^\circ \pm 45^\circ$) com inversão de sinal.
- **Alertas I-See calibrados para o VW Polo 1.0 TSI Manual:** Cristas, Descida Roda-Livre (`-3,0%`), Descida 5ª Cut-Off (`-4,0%`), Vales/Embalo e Aclives Fortes (`+3,5%`), com bipes sintetizados + voz PT-BR e antecedência dinâmica por velocidade (`18 s`, 300–600 m).
- **Rota Ipiaú ↔ Salvador pré-calibrada embutida (`seed_segments.json`):** 11.076 segmentos (10.677 fundidos ida + volta com `samples = 2`, picos espúrios limpos).
- **Usabilidade e desempenho:** botão Centralizar de 1 toque, badge de precisão GPS, salvamento em lote a cada 30 s em background e renderização agrupada de polilinhas.

## Como compilar o `.ipa` no GitHub Actions (sem Mac)
1. Suba o conteúdo desta pasta para o seu repositório `natanrmiranda/BaroSlope` na branch `main`.
2. Acesse a aba **Actions** no GitHub e aguarde o workflow **Build Unsigned iOS IPA (BaroSlope v1.1)** terminar (~1 a 2 minutos).
3. Baixe o artefato **`BaroSlope-v1.1-IPA`**, extraia o `BaroSlope-v1.1.ipa` e instale no iPhone via **Sideloadly** ou **SideStore**.
