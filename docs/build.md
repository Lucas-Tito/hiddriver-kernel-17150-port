# Como compilar

O `hiddriver.xex` compila no Linux, dentro do container do XDK (a imagem e o XDK vêm do projeto
CollectionUI; ver o cabeçalho de `tools/build.sh`). Há dois builds do mesmo código, escolhidos por
uma chave de compilação.

| Comando | Saída | Para quê |
|---|---|---|
| `./tools/build.sh` | `build/uso/bin/hiddriver.xex` | **uso**: sem log nem notificação |
| `./tools/build.sh DIAG=1` | `build/diag/bin/hiddriver.xex` | **diagnóstico**: log no HD, batimento, notificação, arquivo de etapa |
| `./tools/build.sh STAGE=3` | `build/uso/bin/hiddriver.xex` | uso, com o reinício geral do USB do original (derruba o Wi-Fi interno; ver abaixo) |
| `./tools/build.sh INPUTD=0` | `build/uso-xam/bin/hiddriver.xex` | uso, com o caminho de input antigo, da v0.5 (ver abaixo) |

Cada variante tem a sua pasta de objetos, então trocar de uma para a outra não mistura nada. Os
objetos dependem também dos headers e do `Makefile`: mudar o `Detours.h` ou uma chave recompila tudo.

## O build de uso (`DIAG=0`, padrão)

Faz só o que os controles precisam, como o upstream:

- confere o kernel (17559, 17489 ou 17150) e não inicia com a bandeja do disco aberta;
- no 17150, confere byte a byte os endereços antes de qualquer patch (`check17150`);
- instala os ganchos do original (`HidAddDevice`, `HidRemoveDevice`, o de input escolhido por
  `INPUTD` e os dois de input do xam que sobram) e os três que carregam a correção do 8BitDo: conclusão do GET_DESCRIPTOR de
  configuração (strings antes do SET_CONFIGURATION), conclusão do SET_CONFIGURATION (SET_IDLE e
  report descriptor) e descarte de dispositivo (limpa o estado dessas sequências).

O `DbgPrint` vira nada: o binário não tem mensagens de log, nem apelidos de disco, nem a thread de
notificação, nem leitura do `hiddriver_etapa.txt`.

### Etapa fixa (`STAGE`) e controles plugados no boot (`BOOTSCAN`)

- `STAGE=2` com `BOOTSCAN=2` (padrão desde a v0.7): sem o reinício geral do USB. Um segundo depois
  de carregar, e por uns 12 s, o driver percorre as portas USB pelas funções do kernel (ordinais
  758, 880, 881 e 886) e reinicia só a porta de um dispositivo que nenhum driver pegou. Um controle
  plugado desde o boot é reconhecido de novo, como num replug, e o Wi-Fi interno, o receptor dos
  controles sem fio e o pendrive nunca são tocados. A ideia vem do fork `lucasmaraia/hidforge360`.
  A regra do 17150, lida em cópias da memória (`port/logs/teste_varredura3.txt`), aceita uma porta
  sem dono que seja:
  - de uma interface só, sem driver; ou
  - de várias interfaces sem nenhuma interface registrada (o EasySMX no boot); ou
  - de várias interfaces só com interfaces do driver HID padrão (o receptor do 8BitDo 3C, cuja
    interface de teclado o console pega antes de o plugin carregar).
  Validado em 20/12/2026 (`port/logs/teste_reset_porta1.txt`, `teste_clones2.txt`).
- `BOOTSCAN=1`: só lê e registra as portas no log (útil no diagnóstico).
- `STAGE=3`: o reinício geral do USB do original. Ele roda de novo a `UsbdDriverEntry`, que esvazia
  a lista dinâmica de drivers, e o Wi-Fi interno (registrado ali pelo `nomni.xex`) fica sem driver;
  ver a issue #2.

### Controles XInput de terceiros (`WGC20`)

Com `WGC20=1` (padrão), no 17150, o driver aplica no driver de controles com fio do kernel:

- **autenticação** (ordinal 745 responde sempre "sim"), a mesma do UsbdSecPatch, que deixa de ser
  necessário;
- o **segundo patch do UsbdSecPatch** (a checagem de endpoint no `WgcAddDevice`), que a versão
  pública não aplica no 17150;
- **relatórios com mais de 20 bytes** (PR #123 do upstream), para controles como os Flydigi;
- **analógicos de quem se anuncia como 1.10** (8BitDo Ultimate, issue #4): o kernel pergunta a esses controles que comandos eles têm e, sem resposta,
  diz ao painel que ainda não sabe; o painel e a Aurora ignoram os analógicos e os gatilhos. O patch dá a todos, na entrada, o conjunto padrão que o
  kernel já dá aos 1.00. Quem responde continua valendo com a própria resposta. Validado no console com o Ultimate C (v0.8); no diagnóstico, a letra `k` desliga;
- **identidade única para clones**: o 8BitDo 2C e o 3C mandam o mesmo número de série, e o xam
  achava que o segundo era o primeiro voltando. Um gancho no `XamUserBindDeviceCallback` troca a
  identidade só quando outro controle com fio conectado já a usa, pela menor variação livre.

### Caminho do input (`INPUTD`)

- `INPUTD=1` (padrão): o controle chega ao sistema pelo `XInputdReadState` do kernel (exportado,
  ordinal 486; no 17150 fica em `0x800F7B88`), como na v0.6 em diante do upstream. Isso faz os
  **jogos do Xbox original** enxergarem o controle: o emulador deles não chama o `XamInputGetState`.
  Os trampolins do Detours ficam na `.text`, porque o emulador só executa código de uma seção que o
  hypervisor aceita. O gancho só responde pelos contextos que o próprio driver registrou
  (`0x10000005` a `0x10000008`); o resto vai para o kernel.
- `INPUTD=0`: o caminho da v0.5, pelo `XamInputGetState` do xam, com os ganchos de inatividade e do
  menu do sistema. Só jogos de 360 e dashboard.

## Mapeador automático

Vale nos dois builds. Um controle HID sem driver fixo (fora da `kRawLayouts` e dos Sony) é atendido
se o report descriptor dele declarar um gamepad ou joystick:

1. Na enumeração, logo depois do SET_CONFIGURATION, o driver manda SET_IDLE e lê o report
   descriptor da primeira interface 03/00/00, como o Linux faz (é o mesmo pedido que o 8BitDo
   precisa). Descritores de até 0xC4 bytes vão para o buffer do próprio nó; maiores, até 1 KB,
   para uma página física alocada no início.
2. O `HidAddDevice` só pega a interface se o descritor tiver uma coleção Generic Desktop
   Gamepad/Joystick; o resto (teclas de mídia de teclado, a interface de fábrica do receptor do
   8BitDo) fica com o driver original.
3. Uma thread de sistema, que não faz nada nos primeiros 30 s depois de o plugin carregar (ver
   [`threads-e-contextos.md`](threads-e-contextos.md), item 8), interpreta o descritor e aplica o mapeamento salvo em
   `Hdd:\hiddriver.json` (mesmo formato do upstream). Se não houver, abre o assistente: uma
   notificação por botão (A, B, X, Y, LB, RB, Back, Start, L3, R3, guia; LT/RT só se o controle
   não tiver gatilho analógico; direcional só se não tiver hat). Segurar um botão por 3 s pula o
   passo. No fim, o mapeamento é gravado no JSON.

Os eixos seguem o upstream: X/Y = analógico esquerdo, Z/Rz = direito, Rx/Ry = gatilhos. Sem Rx/Ry,
os gatilhos vêm do acelerador/freio (página Simulation), que é como o EasySMX e o 8BitDo mandam.
Para refazer um mapeamento, apague a entrada do controle (ou o arquivo) no `hiddriver.json`. Um
`hiddriver.json` que não pôde ser lido nunca é sobrescrito.

No 17150, as notificações do assistente usam o tipo 80 do upstream, que fica 1,5 s na tela (patch
em `0x816AAA0C`/`0x816AAA10` no xam, conferido byte a byte); a notificação do tipo 47 passa de 10 s
para 5 s, como no upstream.

## O build de diagnóstico (`DIAG=1`)

É o que foi usado em todos os testes. Grava `Hdd:\hiddriver_log.txt` (regras em
[`threads-e-contextos.md`](threads-e-contextos.md)), mostra a notificação "hiddriver: etapa N ativa",
lê a etapa e as letras de ganchos desligados de `Hdd:\hiddriver_etapa.txt` (sem o arquivo, etapa 1)
e instala os registros só de leitura da enumeração USB (escolha de driver, string `0xEE`, compat ID,
`UsbdAddDeviceComplete`).

Letras depois do número da etapa (por exemplo `3t`): `a`, `m`, `g`, `s`, `c`, `i` desligam ganchos
(ver o comentário de `g_skipHooks`); `t` ignora a tabela fixa, para o EasySMX e o 8BitDo passarem
pelo mapeador; `n` não aplica o patch do tempo das notificações; `p` não inicia a thread do
mapeador.

## Subir para o console

Pelo FTP, ver [`ftp-no-xbox.md`](ftp-no-xbox.md). O arquivo vai para `/Hdd1/hiddriver.xex`, e o
`launch.ini` aponta para `Hdd:\hiddriver.xex`.
