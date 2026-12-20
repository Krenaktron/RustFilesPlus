# RustFilesPlus beyond the Mac: Linux and Windows

### Same map, other machines.

[Português abaixo](#português)

**Status (1.2.0, 2026-12-20): the first piece runs on Windows.** The file manager runs only on macOS. But its engine now runs on
Windows too, in **RustFilesPlus Server**: a read-only Windows service that reads the disks of a PC and answers the Mac's instant
search over the local network (64-bit Windows 10/11; see [FEATURES](FEATURES.md#instant-search-of-the-disks-of-a-windows-pc)). That is
most of step 2 below, for Windows. Not started: searching on the PC itself (steps 1 and 3), and anything for Linux. This page says
what it would take, in what order, and how you can help it happen sooner.

## Why it is possible

RustFilesPlus has two halves. The interface is Swift and AppKit, and it only exists on the Mac. The
engine that reads the NTFS **Master File Table** and turns it into an index is **Rust**, chosen for
universality and performance: about 1,500 lines (`crates/rf-mac/src/mft.rs` and `ntfsindex.rs`) that
use only the standard library and `rayon`, with nothing specific to the Mac in them. On the test
Mac, that engine turns the MFT of a 6 TB drive (a 2 GB table) into an index of more than two million entries in 0.36 s.

The hard part, reading the disk's map fast and correctly, can travel. What has to be rebuilt is
everything around it.

## Two different starting points

**Linux** starts almost from zero for this project: the engine carries over, everything else is new.
NTFS drives are common there on machines that share disks with Windows.

**Windows** is where the idea came from. Everything (voidtools) already searches NTFS instantly
there, and the original rustyfiles already has an MFT reader in its Windows code: ours was ported from it.
The piece that opens the disk with administrator rights is not in its public code at the version we
forked (details: [README](../README.md#where-the-engine-comes-from)).
So on Windows the question is not the engine. It is what RustFilesPlus adds on top: the search
window described below, and the conveniences of the Mac version.

## What changes, layer by layer

| Layer | Mac today | Linux | Windows |
| --- | --- | --- | --- |
| **Engine** (MFT → index) | Pure Rust, std + rayon | Should compile almost as is. Not verified | **Runs** (RustFilesPlus Server, x86-64). rustyfiles' own Windows reader is the original |
| **Disk access** | Read-only LaunchDaemon, accepts only `/dev/rdiskNsM` | Read-only systemd service, accepts only `/dev/sdXN` and `/dev/nvmeXnYpZ` | Reading a volume needs administrator rights: **done**, a read-only Windows service, for `\\.\X:` volumes |
| **Finding NTFS disks** | DiskArbitration and `statfs` | `/proc/self/mountinfo` (`ntfs3`, `ntfs`, `fuseblk`) or `lsblk` | The drive list and `GetVolumeInformation` |
| **Interface** | Swift / AppKit, about 34,000 lines, Mac only | New | New, or contributed to rustyfiles |
| **Packaging** | Signed DMG | AppImage or `.deb` (Flatpak's sandbox blocks raw disks) | Installer or portable `.zip`; unsigned at first, so SmartScreen will warn |
| **Testing** | Real NTFS drives on a Mac | A Linux machine or a free VM (UTM, arm64) with the USB drive passed through | A real Windows PC with NTFS drives |

## The steps

Same rule as the Mac version: measure first, build after, never write to the disks.

**Step 1. A command line that proves it, on Linux and Windows.**
`rfp index <disk>` reads the MFT and keeps the index; `rfp search .psd` answers from it. One
program, built for Linux (x86-64, arm64) and Windows (x86-64, arm64).
Done when: the index matches what the Mac version finds on the same drive, and the times are
measured and published next to the Mac ones, with the hardware stated. Estimate: days.

**Step 2. A service, so no one types `sudo` or accepts an administrator prompt every time.**
Read-only, with the same rules as the Mac one: only NTFS partitions, only reading, only for the user
who installed it, no network. systemd on Linux, a Windows service on Windows. The index is kept on
disk and opens in a fraction of a second when a drive comes back.
Done when: install and remove are one step each, and a reconnected drive is searchable at once.

**Step 3. One window for all three systems.**
A lean search app in the spirit of Everything: one box, results as you type, open the file or its
folder. Written in Rust (egui or Slint), so the same window runs on Linux, Windows and the Mac.
On Windows it complements Everything: same idea, plus the indexes kept for drives that are
unplugged.

**Step 4, Windows. The conveniences of the Mac version.**
Pinned items with sections, Unpack folder, scripts from your own folder, auto scroll for thumbnails,
the command bar buttons. On Windows, the right home for them may be rustyfiles itself: they would be
offered to its author as pull requests, following its rules, and it is his call. Whatever does not
fit there can live in the Step 3 app.

A full file manager on Linux, like RustFilesPlus on the Mac, would be a separate and much longer
project, decided later.

**Not planned:** writing to NTFS, reading BitLocker volumes, replacing the system's file manager.

## How to help

- **Use Linux or Windows with NTFS drives?** Tell me your system, your drives and how you search them
  today: [open an issue](https://github.com/Krenaktron/RustFilesPlus/issues/new/choose).
- **Write Rust?** Step 1 is a good place to start: see [CONTRIBUTING.md](../CONTRIBUTING.md).
- **Want it sooner?** Every step is time, and the AI models I build with are paid every month.
  Support buys both: [patreon.com/krenaktron](https://www.patreon.com/krenaktron) ·
  [SUPPORT.md](../SUPPORT.md).

---

## Português

### O mesmo mapa, outras máquinas.

**Situação (1.2.0, 20/12/2026): a primeira peça roda no Windows.** O gerenciador de arquivos só roda no macOS. Mas o motor dele agora
roda também no Windows, no **RustFilesPlus Server**: um serviço só de leitura que lê os discos de um PC e responde à busca instantânea
do Mac pela rede local (Windows 10/11 de 64 bits). É a maior parte do degrau 2 abaixo, para Windows. Não começaram: buscar no
próprio PC (degraus 1 e 3) e tudo do Linux. Esta página diz o que seria preciso, em que ordem, e como você pode ajudar a fazer
acontecer mais cedo.

### Por que é possível

O RustFilesPlus tem duas metades. A interface é em Swift e AppKit, e só existe no Mac. O motor que lê
a **Master File Table** do NTFS e a transforma num índice é em **Rust**, escolhido por universalidade
e desempenho: cerca de 1.500 linhas (`crates/rf-mac/src/mft.rs` e `ntfsindex.rs`) que usam só a
biblioteca padrão e o `rayon`, sem nada específico do Mac. No Mac de teste, esse motor transforma uma
MFT de um disco de 6 TB (uma tabela de 2 GB) num índice com mais de dois milhões de entradas em 0,36 s.

A parte difícil, ler o mapa do disco rápido e certo, pode viajar. O que precisa ser refeito é tudo em
volta dela.

### Dois pontos de partida diferentes

**O Linux** começa quase do zero para este projeto: o motor vai junto, todo o resto é novo. Discos
NTFS são comuns lá, em máquinas que dividem discos com o Windows.

**O Windows** é de onde a ideia veio. Lá o Everything (voidtools) já busca em NTFS na hora, e o
rustyfiles original já tem um leitor de MFT no código para Windows: o nosso foi portado dele. A peça
que abre o disco com direitos de administrador não está no código público da versão que usamos
(detalhes: [LEIA-ME](LEIA-ME.pt-BR.md#de-onde-vem-o-motor)). Então, no
Windows, a questão não é o motor. É o que o RustFilesPlus acrescenta: a janela de busca descrita
abaixo e as conveniências da versão para Mac.

### O que muda, camada por camada

| Camada | Mac hoje | Linux | Windows |
| --- | --- | --- | --- |
| **Motor** (MFT → índice) | Rust puro, std + rayon | Deve compilar quase como está. Não conferido | **Roda** (RustFilesPlus Server, x86-64). O leitor do rustyfiles para Windows é o original |
| **Acesso ao disco** | LaunchDaemon só de leitura, aceita só `/dev/rdiskNsM` | Serviço systemd só de leitura, aceita só `/dev/sdXN` e `/dev/nvmeXnYpZ` | Ler um volume exige direitos de administrador: **feito**, um serviço do Windows só de leitura, para volumes `\\.\X:` |
| **Achar os discos NTFS** | DiskArbitration e `statfs` | `/proc/self/mountinfo` (`ntfs3`, `ntfs`, `fuseblk`) ou `lsblk` | A lista de unidades e `GetVolumeInformation` |
| **Interface** | Swift / AppKit, cerca de 34 mil linhas, só Mac | Nova | Nova, ou contribuída ao rustyfiles |
| **Distribuição** | DMG assinado | AppImage ou `.deb` (o isolamento do Flatpak bloqueia o disco bruto) | Instalador ou `.zip` portátil; sem assinatura no começo, então o SmartScreen vai avisar |
| **Teste** | HDs NTFS reais num Mac | Uma máquina Linux ou uma VM gratuita (UTM, arm64) com o HD USB repassado | Um PC com Windows e discos NTFS reais |

### Os degraus

A mesma regra da versão para Mac: medir primeiro, construir depois, nunca gravar nos discos.

**Degrau 1. Uma linha de comando que prova a ideia, no Linux e no Windows.**
`rfp index <disco>` lê a MFT e guarda o índice; `rfp search .psd` responde a partir dele. Um programa
só, compilado para Linux (x86-64, arm64) e Windows (x86-64, arm64).
Pronto quando: o índice bate com o que a versão do Mac acha no mesmo disco, e os tempos são medidos e
publicados ao lado dos do Mac, com o hardware informado. Estimativa: dias.

**Degrau 2. Um serviço, para ninguém digitar `sudo` ou aceitar um pedido de administrador toda vez.**
Só de leitura, com as mesmas regras do Mac: só partições NTFS, só leitura, só para quem instalou, sem
rede. systemd no Linux, um serviço do Windows no Windows. O índice fica guardado e abre numa fração de
segundo quando um disco volta.
Pronto quando: instalar e remover são um passo cada, e um disco religado já está pesquisável.

**Degrau 3. Uma janela para os três sistemas.**
Um app de busca enxuto, no espírito do Everything: uma caixa, resultados enquanto digita, abrir o
arquivo ou a pasta dele. Em Rust (egui ou Slint), para que a mesma janela rode no Linux, no Windows e
no Mac. No Windows, ele complementa o Everything: a mesma ideia, mais os índices guardados para discos
desligados.

**Degrau 4, Windows. As conveniências da versão para Mac.**
Fixados com seções, Desagrupar pasta, scripts da sua própria pasta, rolagem automática para
miniaturas, os botões da barra de comandos. No Windows, o lugar certo para eles pode ser o próprio
rustyfiles: seriam oferecidos ao autor como pull requests, seguindo as regras do projeto, e a decisão
é dele. O que não couber lá pode viver no app do degrau 3.

Um gerenciador de arquivos completo no Linux, como o RustFilesPlus no Mac, seria um projeto à parte,
bem mais longo, decidido depois.

**Fora do plano:** gravar em NTFS, ler volumes com BitLocker, substituir o gerenciador de arquivos do
sistema.

### Como ajudar

- **Usa Linux ou Windows com discos NTFS?** Conte seu sistema, seus discos e como você busca neles
  hoje: [abra uma issue](https://github.com/Krenaktron/RustFilesPlus/issues/new/choose).
- **Escreve Rust?** O degrau 1 é um bom começo: veja o [CONTRIBUTING.md](../CONTRIBUTING.md).
- **Quer mais cedo?** Cada degrau é tempo, e os modelos de IA com que eu construo são pagos todo mês.
  O apoio paga os dois: [patreon.com/krenaktron](https://www.patreon.com/krenaktron) ·
  [SUPPORT.md](../SUPPORT.md).
