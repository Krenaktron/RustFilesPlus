# RustFilesPlus (português)

Um gerenciador de arquivos para macOS com **busca instantânea em discos NTFS** no estilo do
*Everything*: em vez de percorrer as pastas, ele lê a **MFT** (a tabela de arquivos do NTFS). Todo o
conceito vem da experiência com o *Everything* (voidtools) no Windows, onde dois HDs, um SSD
e dois NVMe são indexados em cerca de um minuto. O motor é em **Rust**, por universalidade (o mesmo
código compila para macOS, Windows e Linux) e desempenho (velocidade de código nativo, com segurança
de memória).

O RustFilesPlus 1.3.0 é um **fork do [rustyfiles](https://github.com/gelenmedya/rustyfiles) 1.2.1**
(commit `0b490c3`, 13/12/2026), de Özer Güzel (gelenmedya), licença MIT. Tudo do rustyfiles continua;
a lista completa do que foi acrescentado está em [FEATURES.md](FEATURES.md) (em inglês).

**Leia a [isenção de responsabilidade](../DISCLAIMER.md) antes de usar.** O software é fornecido no
estado em que se encontra, sem garantia de qualquer tipo.

## Principais novidades

- **Busca instantânea NTFS** (botão raio): todos os discos NTFS ligados, só leitura. Medido num Mac mini
  (Apple M6, 32 GB, macOS 27.2.1) com um HD externo de 6 TB por USB (1.868.346 arquivos, 227.083
  pastas; a MFT, a tabela que lista todos eles, ocupa 2 GB dos 6 TB): varrer as pastas, como o rustyfiles 1.2.1 faz no Mac, passou de 7 min 27 s
  sem terminar (1.063.995 itens, cerca de metade); ler a MFT e montar o índice leva
  ~16 s; com o índice guardado no Mac, a busca fica pronta em ~0,1 s ao ligar o disco; cada busca
  leva de 5 a 70 ms.
- **Busca instantânea nos discos de um PC com Windows** (novo na 1.2.0): o **RustFilesPlus Server**, um programa pequeno para Windows
  10/11, lê as tabelas de arquivos no próprio PC e responde ao Mac pela rede local. Os discos do PC entram na mesma busca dos do
  Mac, e cada resultado abre pelo compartilhamento. Passo a passo em [Busca em um PC com Windows](#busca-em-um-pc-com-windows).
- **Pastas da rede abrem na hora** quando o PC tem o servidor: uma pasta de cerca de 2.500 itens foi de 10,4 s para 37 ms (a lista).
  Clicar e abrir não prende mais a janela.
- **Os lugares do Finder na barra lateral**: **Recentes** (o último aberto primeiro) e **AirDrop** (soltar arquivos nele envia), abaixo do Home;
  a **Lixeira** sempre à vista, acima dos Ajustes, com menu próprio (clique direito: esvaziar, Lixeira de cada disco conectado); e as
  **etiquetas** que os seus arquivos têm de verdade, na língua em que foram criadas. No menu Go: Recents (⇧⌘F), AirDrop (⇧⌘R), iCloud Drive
  (⇧⌘I), Utilities (⇧⌘U); em File: Empty Trash… (⇧⌘⌫).
- **Celular Android no cabo USB** (o Finder não mostra; **só Android: iPhone e iPad ainda não aparecem**): desbloqueie o celular, escolha **Transferência de arquivos** na notificação de USB e
  ele aparece em Drives e no Home. Copiar, colar e arrastar nos dois sentidos, criar pasta, renomear e apagar (o celular não tem Lixeira:
  o app pergunta antes). A prévia lateral e a lupa também funcionam nele. Se o app disser que o celular **parou de responder**, tire o
  cabo, ponha de novo e escolha Transferência de arquivos. Nada é substituído. Motor: [mtp-rs](https://github.com/vdavid/mtp-rs) (MIT/Apache-2.0).
- **Rede na barra lateral**: os computadores que compartilham arquivos e seus compartilhamentos; um clique conecta e abre. Ejetar leva uma
  fração de segundo, e se algum programa estiver usando um arquivo, o aviso diz qual.
- **Tudo em sincronia com o que está conectado**: ejetou, sai da busca, da lista de discos e da contagem na mesma hora.
- **Endereço e busca em duas caixas**: o caminho fica sempre à vista, inclusive o do resultado selecionado.
- **Cada aba com seu layout**, e cada pasta lembra o dela, como no Finder. Toda aba acompanha uma edição feita em outra.
- **Teste de velocidade da busca instantânea** em Ajustes › Teste de velocidade.
- **HD NTFS religado ao Mac**: só o que mudou é lido, pelo diário de mudanças do disco (USN). Reinstale o serviço de leitura
  (Extras) para ter isso.
- **Manter discos acordados** (Ajustes › Discos, e Extras): os HDs externos não dormem. O app lê um
  pedacinho (4 KB) de cada disco escolhido na lista, de 15 s a 10 min (padrão 1 min): nos discos NTFS,
  um bloco da MFT pelo serviço de leitura (direto do disco, sem cache, sem depender de arquivos); nos
  outros, um pedaço de um arquivo. Só lê, nada é gravado; o Mac continua dormindo quando fica parado.
- **Busca com Enter ou botão Buscar** por padrão. Buscar enquanto digita é opcional, com espera de 4 s.
- **Acessos do sistema**: janela passo a passo para as permissões do macOS. Dadas uma vez, valem
  para updates e novos builds.
- **Barra de comandos**: copiar caminho, etiquetas, nova pasta com a seleção, renomear em lote,
  compactar, **extrair** (com submenu), **desagrupar pasta** e scripts.
- **Barra de comandos sob medida**: clique direito › Personalizar a barra de comandos… Cada botão ganha um
  ×; uma paleta flutuante (redimensionável, no tema e nos ícones do app) lista todos os botões e os
  espaçadores fixo (uma linha fina) e flexível, para arrastar para a barra. + e − no canto da última
  linha criam ou tiram linhas; tirar a única linha esconde a barra (com aviso) e guarda tudo. Na edição, a borda
  de baixo muda a altura e os botões crescem junto. O que não cabe desce para outra linha, com uma
  divisória sutil; só numa janela muito estreita aparecem as setas (ou um menu », à escolha nos Ajustes).
- **Desagrupar pasta**: o conteúdo sai para a pasta aberta e **a pasta fica**, vazia, no lugar (nada vai
  para o Lixo); subpastas inteiras, nada é substituído;
  tudo ou nada (se um item não puder sair, tudo volta); ⌘Z desfaz. O botão (e o item do clique direito)
  fica **esmaecido** quando não há o que tirar (pasta vazia, link para pasta), sem janela de aviso; acende
  ou apaga ao mudar a seleção e quando algo entra ou sai da pasta.
- **Registro das operações** (Extras › Mostrar registro de operações, abre no Console): cada operação,
  desfazer e refazer, com horário e caminhos, em `~/Library/Logs/RustFilesPlus/operations.log`. Só no Mac.
  **Desfazer nunca manda para o Lixo uma pasta com conteúdo**: se algo entrou nela, nada é desfeito e um aviso diz.
- **O que o ⌘Z fez**: depois de desfazer ou refazer, um aviso curto embaixo da janela diz o quê (por exemplo
  "Desfeito: Nova pasta") e some em 2 s. Desfazer "Nova pasta" manda a pasta para o Lixo (como no Finder e
  no rustyfiles original); sem o aviso, parecia que as pastas sumiam sozinhas.
- **Scripts** numa pasta compartilhada, com exemplos (estruturas de projeto de design, fotografia e
  motion design para After Effects).
- **Pré-visualização com altura ajustável**: uma alça embaixo da imagem muda a altura (para fotos em
  retrato); clique duplo deixa a imagem no maior tamanho que a largura do painel permite.
- **Pré-visualização com zoom, arrastar e encaixar**, em qualquer tipo (imagens, PDF, Illustrator,
  Word, texto, vídeo, som), centralizada: pinça ou ⌘/⌥ + roda amplia, arrastar move, clique duplo
  amplia ou encaixa (em texto e Word arrastar seleciona; Option + arrastar ou o botão do meio move), botão de encaixar, botões de página para PDF e Word. O Word aparece em páginas A4
  inteiras, com cabeçalho e fontes, e o texto pode ser selecionado e copiado. Markdown aparece
  formatado, sem as marcas. Vídeos e sons têm player embaixo da imagem com switch de Reprodução
  automática. Mão aberta onde dá para arrastar, mão fechada enquanto arrasta.
- **Onde cada busca procura**, no botão ao lado da lupa, na caixa de busca. As duas têm os mesmos três lugares:

  | | Raio (busca instantânea) | Lupa |
  | --- | --- | --- |
  | Como | lê a tabela de arquivos dos discos: na hora | abre uma pasta depois da outra: acha tudo, demora em lugares grandes |
  | **Esta pasta** | sim | sim |
  | **Esta pasta + subpastas** | sim | sim, no Mac ou numa pasta de rede |
  | Tudo | **Discos NTFS + rede** (computadores com o RustFilesPlus Server) | **Este Mac + rede** (qualquer disco e pasta de rede conectada) |

- **Maiúsculas e acentos não contam**: `criacao` acha "Criação", e vice-versa.
- O **×** da caixa sai da busca e volta à pasta; trocar entre o raio e a lupa mantém o texto digitado.
- **Colunas: onde você clica é para onde vai.** A pasta clicada é a pasta de trabalho, como no Finder: *New folder* e *Paste* vão para dentro
  dela. Clicar no vazio de uma coluna vai para a pasta dela, e o botão direito ali tem *New folder* e *Paste*. Um traço fino no alto
  mostra qual coluna está valendo.
- **Digitar seleciona o item, como no Finder, nas cinco vistas** (antes só em Detalhes e Colunas): "a" vai ao
  primeiro nome que começa com a, as letras seguintes vão afinando, e cerca de 1,1 s depois da última a próxima
  letra começa de novo. Maiúsculas e acentos não contam. Ajustes › Arquivos e pastas › **Typing in a folder**
  escolhe entre isso (padrão) e filtrar a pasta.
- **F2 renomeia** o item selecionado, nos modos Windows e Mac e nas cinco vistas; com vários, abre o renomear em lote. É o comando
  Edit › Rename e dá para trocar em Settings › Keyboard shortcuts. Se o F2 do seu teclado muda o brilho, aperte Fn+F2 ou trave as
  teclas de função (Fn+Esc em muitos teclados): sem isso o Mac não recebe o F2.
- **⇧⌘A desmarca tudo** (Edit › Deselect All), como no Illustrator e no InDesign. O Go › Applications, que usava essas teclas, foi
  para ⌥⌘A.
- **Recortar aqui e colar no Finder move**: com o ajuste *Colar no Finder move o que foi recortado aqui* (Ajustes › Arquivos e pastas, vem
  desligado), o ⌘V do Finder move em vez de copiar. Quem move é o Finder, e o ⌘Z dele desfaz. O macOS pede uma vez a permissão de Acessibilidade.
- **Renomear como no Windows e no Finder**: dois cliques lentos no nome renomeiam em todas as vistas
  (antes só em Detalhes); com vários itens selecionados, abrem o **renomear em lote** com todos. Durante a
  edição, **Tab** guarda o nome e passa para o item seguinte, **Shift+Tab** para o anterior; com o ajuste
  "Tocar em Option para ir ao item seguinte" (Arquivos e pastas, desligado por padrão), um toque só no
  **Option** faz o mesmo (**Shift+Option** volta) e, fora da edição, move a seleção.
- **Arrastar como no Finder**: o item arrastado fica no lugar, esmaecido; a imagem do arrasto tem o
  tamanho do quadro (sem salto); soltar no vazio faz a imagem deslizar de volta em 0,2 s e mantém toda a
  seleção; a pasta que vai receber ganha contorno, e só a pasta de fato sob o cursor recebe (antes, soltar
  abaixo da lista mandava para a última pasta); soltar sobre o ícone de uma pasta volta a funcionar; a
  árvore Pastas da barra lateral acompanha as mudanças.
- **Número de itens embaixo das pastas** (Arquivos e pastas, desligado por padrão), como as informações
  do item no Finder: "3 itens" em letra bem pequena embaixo do nome.
- **Fixados com seções**, cores das etiquetas do Finder (em todas as vistas e nas páginas das etiquetas), truncamento de nomes mantendo a extensão,
  contador em letras no renomear em lote, seleção estilo Windows, ⌘+roda passo a passo, backup
  completo dos ajustes, desinstalação pelo menu Extras.

## Onde fica cada coisa: menus e Ajustes

**Menus**

| Menu | O que o RustFilesPlus acrescenta |
| --- | --- |
| **Extras** (novo, depois de Ir) | Truncamento de nomes (no fim, no meio, mantendo a extensão; "Manter pelo menos N caracteres"), Mostrar cores das etiquetas, Manter discos acordados, Acessos do sistema…, Instalar o serviço de leitura NTFS…, Ler os discos NTFS de novo, Remover o serviço de leitura NTFS…, Mostrar registro de operações, Desinstalar o RustFilesPlus… |
| **Ajuda** | Guia do RustFilesPlus, O que o RustFilesPlus acrescenta, Versões do RustFilesPlus (abre a página de versões; nada é baixado sozinho) |
| **Clique direito** nos arquivos e no fundo da pasta | Scripts (a árvore da pasta de scripts), Desagrupar pasta, e as cores, seções e espaçadores dos Fixados |
| **Painel de pré-visualização** | Alça embaixo da imagem: arrastar muda a altura, clique duplo deixa a imagem na largura do painel. Zoom (pinça, ⌘/⌥ + roda, clique duplo), arrastar para mover, botão de encaixar, botões de página, player com switch de Reprodução automática |
| **Clique direito num compartilhamento de rede** | Incluir na busca instantânea |
| **Rede** na barra lateral (seção nova) | Os computadores da rede local e seus compartilhamentos: Conectar, Copiar caminho, Atualizar |
| **Fixados** na barra lateral | Menus no título "Fixados", em cada seção, espaçador e item: nome na barra lateral, cor, espaçamento, recolher, desafixar. Espaçadores aparecem como uma linha fina |
| **Barra de comandos** (clique direito nela) | Personalizar a barra de comandos… / Concluído, Padrão, Esconder a barra de comandos. Com a barra escondida, todo menu de clique direito termina com "Mostrar a barra de comandos" |
| **Menu do app** | Sobre, Ocultar e Encerrar dizem RustFilesPlus |

**Ajustes**

| Página | O que o RustFilesPlus acrescenta |
| --- | --- |
| **Busca instantânea** (página nova) | Caixa de busca sempre aberta, A lupa procura em (esta pasta, com subpastas ou este Mac + rede), A busca instantânea procura em (esta pasta, com subpastas ou discos NTFS + rede), computadores da rede (um switch por compartilhamento), buscar enquanto digita (desligado: Enter ou botão Buscar), espera depois de digitar, buscas recentes, discos pesquisados, arquivos de sistema e ocultos, exclusões, serviço de leitura |
| **Teste de velocidade** | A busca instantânea contra a busca padrão, em cada disco NTFS conectado |
| **Discos** (página nova) | Manter discos acordados (desligado por padrão), ler a cada 15 s … 10 min (padrão 1 min) e a lista dos discos conectados, cada um com seu switch e a hora da última leitura |
| **Arquivos e pastas** | Seleção com o mouse (Windows ou Mac), Renomear com F2 (o que apertar quando o F2 muda o brilho), Truncamento de nomes e Manter pelo menos N caracteres, Mostrar o número de itens das pastas (desligado por padrão), Tocar em Option para ir ao item seguinte (desligado por padrão) |
| **Layout** | Sensibilidade do ⌘+roda |
| **Aparência** | Reproduzir vídeos e sons no painel de prévia na hora (reprodução automática). Personalizar a barra de comandos… (Personalizar…, Padrão). Quando a janela fica estreita demais para a barra: rolar de lado ou o resto num menu. Botões da barra de comandos: copiar caminho, etiquetas, nova pasta com a seleção, renomear em lote, compactar, extrair, desagrupar pasta, scripts (a rolagem automática é um botão da barra superior) |
| **Atalhos de teclado** | Cartão "Atalhos repetidos" no topo |
| **Avançado** | Acessos do sistema, pasta de scripts, Exportar/Importar que também leva a barra de favoritos, o ícone do Dock e os scripts |
| **Sobre** | A versão do RustFilesPlus e a versão do rustyfiles em que ele se baseia. Krenaktron: GitHub e Patreon, relatar um erro, notas das versões. rustyfiles, o original: estrela, café para o desenvolvedor |

## Miniaturas

O macOS as gera (Quick Look). O app pede poucas por vez, **primeiro as que estão na tela**; o que você já passou é cancelado, e arquivos
pesados deixados para trás não atrasam a próxima pasta ou busca.

**EPS, InDesign, PSB e CorelDRAW**: o macOS não faz miniatura deles. O programa que gravou o arquivo quase sempre deixou uma prévia dentro;
o app a lê e mostra na miniatura e no painel lateral (o PSB, com a imagem inteira). Arquivo gravado sem prévia fica com o ícone, assim como
projetos do After Effects, ZIP, RAR e MKV.

## Rolagem automática: miniaturas sem invadir a segurança da Apple

Em discos externos grandes, as miniaturas só existem depois que o macOS as gera, e ele as gera quando
os arquivos aparecem na tela. A rolagem automática **rola a lista por você**, na velocidade que você
escolher, para que cada arquivo passe pela tela e o **próprio macOS gere a miniatura pelo Quick Look,
do jeito de sempre**. O RustFilesPlus não lê nem grava o cache de miniaturas do sistema, não pede
permissões extras e não contorna nenhuma das proteções de privacidade e segurança impostas pela Apple:
só automatiza a rolagem que você faria à mão. As miniaturas ficam no cache do macOS (testado: continuam
lá depois de reiniciar o Mac).

## Instalar

1. Baixe o `RustFilesPlus-1.3.0.dmg` na [página de versões](https://github.com/Krenaktron/RustFilesPlus/releases/latest)
   (o SHA-256 de cada versão fica na pasta [releases/](../releases/), com o relatório do VirusTotal quando houver).
2. Abra o DMG e arraste o RustFilesPlus para Aplicativos.
3. O app **não é notarizado pela Apple**. Na primeira vez, clique com o botão direito nele em
   Aplicativos e escolha **Abrir**, ou libere em Ajustes do Sistema › Privacidade e Segurança.
4. Siga **Extras › Acessos do sistema…**.

Requisitos: macOS 26 ou mais novo, Apple Silicon.

## Busca em um PC com Windows

1. **No PC:** baixe o `RustFilesPlus-Server-1.3.0-windows-x64.exe` na
   [página de versões](https://github.com/Krenaktron/RustFilesPlus/releases/latest), abra e escolha **Instalar**. Ele vira um serviço que
   inicia com o Windows. O programa não tem assinatura paga: se o SmartScreen aparecer, Mais informações › Executar assim mesmo.
2. **No PC:** compartilhe os discos que quer abrir no Mac (clique direito no disco › Propriedades › Compartilhamento ›
   Compartilhamento Avançado).
3. **No Mac:** conecte um desses compartilhamentos (seção **Rede** da barra lateral, ou Finder › Ir › Conectar ao Servidor).
4. **No RustFilesPlus:** clique direito no compartilhamento › **Incluir na busca instantânea**. Nenhum código para digitar.

O servidor **nunca grava nos seus discos, nunca se conecta à internet e nunca envia um arquivo que o Mac consegue abrir sozinho**.
A exceção: arquivos com o acento gravado separado da letra (vindos de um Mac antigo) aparecem no Mac, mas o macOS não os abre pela rede. Só
esses ele envia ao Mac pareado, de qualquer tamanho, para a miniatura e a prévia. Responde só na rede
local, com conexão criptografada, e cada computador tem a própria chave, que você desliga quando quiser na janela dele. Detalhes em
[SECURITY.md](../SECURITY.md#rustfilesplus-server-windows) (em inglês).

Ele guarda o índice na memória do PC: cerca de 1 GB para 10 milhões de arquivos e pastas.

## Compilar

Precisa das Command Line Tools do Xcode (Swift 6) e do Rust (`rustup`). Não precisa do Xcode.

```bash
git clone https://github.com/Krenaktron/RustFilesPlus.git
cd RustFilesPlus
bash macos/build.sh release
bash macos/install.sh
```

Para não pedir as permissões de novo a cada build, crie uma vez nas Chaves (login) um certificado de
assinatura de código chamado `rustyfiles local signing` (Acesso às Chaves › Assistente de Certificado ›
Criar um Certificado…, tipo *Assinatura de Código*). O `build.sh` usa esse certificado quando existe.

## Tecnologias e design system

Swift 6 / AppKit nativo, núcleo em Rust ligado ao Swift por UniFFI, leitor de MFT em Rust puro
(portado do leitor do rustyfiles para Windows), serviço LaunchDaemon só para a leitura bruta do disco,
Quick Look para miniaturas. O design system é o do rustyfiles: a paleta do app de Windows (temas
claro, escuro e preto, cor de destaque sua), ícones **Lucide** (nunca emoji), cartões com borda de
1 px e cantos pequenos.

## De onde vem o motor

O leitor de MFT não foi escrito do zero. Ele é do Özer Güzel, do rustyfiles original, e o
RustFilesPlus o adaptou para o Mac. Conferido no código do **rustyfiles 1.2.1, commit `0b490c3`**:

- **No original (código para Windows, `crates/rf-win`):** o `mft.rs`, com 846 linhas, interpreta a MFT;
  o índice de nomes da busca e o mapa de uso do disco são montados a partir dela; o diário USN
  atualiza o índice. Ler o disco exige administrador, e o próprio comentário do código diz que isso é
  feito por um "ajudante opcional de índice rápido", que **não está no código público** neste commit.
  Não foi conferido se o app publicado para Windows busca pela MFT hoje. **No Mac, o rustyfiles 1.2.1
  percorre as pastas.**
- **No RustFilesPlus (macOS, `crates/rf-mac`):** a interpretação da MFT foi **mantida como está**; o que
  mudou é a leitura em volta dela. Novos: o **serviço só de leitura** (`rf-mft-helper`, aceita só
  `/dev/rdiskNsM`, confere a assinatura NTFS, entrega só os bytes da MFT por um canal que só a sua
  conta usa), o `ntfsindex.rs` (um índice por disco, busca em todos os discos NTFS de uma vez, guardado
  no Mac e reaberto em 0,1 s) e a interface (botão raio, campo de busca instantânea, menu de discos,
  janela Acessos do sistema). Desde a 1.2.0, o diário USN atualiza o índice (no servidor, com base no `usn.rs` do rustyfiles; no Mac, lido do disco bruto).

Em resumo: **o conhecimento do formato é dele. Tornar isso real no Mac foi o que o RustFilesPlus
fez**: chegar ao disco bruto com segurança e sem privilégios no app, funcionar com o NTFS da própria
Apple e com as regras de privacidade do macOS, buscar em todos os discos NTFS de uma vez, guardar um
índice por disco que abre em 0,1 s, e medir tudo em hardware real: de uma varredura que não tinha
terminado em 7 min 27 s a um índice completo em 16 s e buscas em milissegundos. O crédito pela base é
do Özer Güzel.

## Próximos passos: Linux e Windows

O motor é em Rust, então o mapa pode viajar. O plano, degrau por degrau, com o que já existe e o que
não existe: **[LINUX-WINDOWS.md](LINUX-WINDOWS.md)** (em inglês e português). O serviço para Windows já existe (é o RustFilesPlus Server); a janela de busca no Windows e o Linux ainda não começaram.

## Apoie e construa junto

O RustFilesPlus é gratuito e MIT, e continua assim. Se ele devolve tempo para você, dá para devolver
parte desse tempo para a próxima ferramenta: **[patreon.com/krenaktron](https://www.patreon.com/krenaktron)**,
qualquer valor, uma vez ou todo mês. Por quê, e no que isso se transforma: [SUPPORT.md](../SUPPORT.md).

- Problema ou ideia: [abra uma issue](https://github.com/Krenaktron/RustFilesPlus/issues/new/choose).
- Quer mudar o código ou derivar sua própria ferramenta: é MIT, faça um fork; veja
  [CONTRIBUTING.md](../CONTRIBUTING.md).

## Licença

[MIT](../LICENSE). © 2026 Özer Güzel (gelenmedya) pelo rustyfiles; © 2026 Krenaktron pelas mudanças
do RustFilesPlus. Sem garantia: veja [DISCLAIMER.md](../DISCLAIMER.md). O manifesto está no
[README](../README.md#manifest).
