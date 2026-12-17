# BaroSlope (iOS)

Aplicativo nativo iOS (SwiftUI) com mapa base **OpenStreetMap**, leitura contínua do **barômetro do iPhone (`CoreMotion`)** e **GPS em segundo plano (`CoreLocation`)** que aprende o perfil de elevação das vias que você dirige e emite alertas visuais e por voz (PT-BR) sempre que houver um desnível **≥ 3% a 500 metros** no sentido da sua direção.

## O que está pronto no projeto

* **Mapa OpenStreetMap com cache offline (`OSMMapView.swift`):** Tiles oficiais do OSM com header `User-Agent` próprio, cache local em disco e linhas coloridas pelos trechos aprendidos (verde: plano, laranja: moderado, vermelho: aclive ≥ 3%, azul: declive ≤ -3%).
* **Fusão de Sensores + Filtro de Cabine (`SensorFusionManager.swift`):**
  * Congela a leitura barométrica quando o carro está parado (< 5,4 km/h), evitando falsos desníveis ao abrir portas ou ligar o ar-condicionado.
  * Rejeita picos instantâneos de pressão na cabine (como abrir o vidro em velocidade) usando limite físico proporcional à velocidade do GPS + filtro passa-baixa.
* **Aprendizado Direcional com Média Móvel Exponencial (`ElevationLearningEngine.swift`):**
  * Grava micro-segmentos a cada ~25 metros separando o sentido da pista (±35°).
  * A cada nova passagem pela mesma estrada, refina o `Δh` via EMA, convergindo para o desnível real.
  * Faz *lookahead* direcional encadeado acompanhando curvas até 500m à frente (com janela deslizante para não anular descidas seguidas de subidas).
* **Alertas de Voz em Segundo Plano (`VoiceAlertManager.swift`):** Reduz temporariamente o volume do áudio/música (`duckOthers`), fala o alerta em português e volta ao normal.
* **Modo Simulação Integrado:** Toque no botão azul **Play** na tela do mapa para simular uma estrada com aclive de +4,6% e declive de -3,8% a 500m e testar tudo mesmo parado em casa.
* **Exportação CSV:** Exporte todos os trechos barométricos aprendidos direto pelas Configurações.

## Como compilar o `.ipa` SEM Mac (GitHub Actions + SideStore)

1. Crie um repositório no **GitHub** (pode ser privado) e suba todos os arquivos desta pasta mantendo a estrutura (inclusive `.github/workflows/build-ipa.yml`).
2. Abra a aba **Actions** do repositório no GitHub.
3. Clique em **Build iOS IPA (Unsigned for SideStore/Sideloadly)** e aguarde ~2 minutos (ou clique em **Run workflow**).
4. Ao finalizar, baixe o artefato **`BaroSlope-unsigned-ipa`** e descompacte para obter o arquivo `BaroSlope-unsigned.ipa`.
5. Instale o `.ipa` no seu iPhone usando **SideStore** (renovação semanal via Wi-Fi direto no iPhone) ou **Sideloadly**.
6. Ao abrir o app pela primeira vez, conceda permissão de **Localização ("Sempre")** e **Movimento e Preparo Físico** para ativar o barômetro e os alertas com a tela bloqueada.
