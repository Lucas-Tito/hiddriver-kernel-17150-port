# Threads e contextos de execução no hiddriver

O que foi aprendido portando a v0.5 para o kernel retail 17150, e as regras que valem para
qualquer código novo no plugin. Cada regra aponta o teste ou a evidência que a sustenta.

## Onde o código do plugin roda

| Contexto | Quem chama | O que pode fazer |
|---|---|---|
| `DllMain` | o loader, quando o DashLaunch carrega o plugin no boot | arquivo no HD, patches, instalar ganchos; é onde o upstream faz tudo |
| threads criadas pelo plugin (`MakeThread`) | nós: `EX_CREATE_FLAG_SYSTEM`, núcleo 4 | arquivo, `Sleep`, `XNotifyQueueUI` (com o patch abaixo), CRT |
| ganchos no **kernel** ligados ao USB (`HidAddDevice`, `HidRemoveDevice`, escolha de driver, `UsbdAddDeviceComplete`) | a enumeração USB, **com o spinlock do nó do dispositivo pego** | só trabalho curto: ler memória, contar, gravar números num buffer |
| ganchos no **xam** (`XamInputGetState`, `SetState`, `GetCapabilitiesEx`, `XamInactivityDetectRecentActivity`) | threads de título e de sistema, várias vezes por quadro | trabalho curto; nada que bloqueie o quadro |

## Regras

### 1. Nada da biblioteca C dentro dos ganchos do USB

`_vsnprintf`, `fopen`, `malloc` e parecidos não entram em gancho chamado pela enumeração USB.
Foi o `_vsnprintf` do nosso log que travou o console a cada dispositivo plugado.

O upstream não tinha o problema porque o `DbgPrint` dele é o do kernel. Ele só passou a existir
quando o `DbgPrint` foi redirecionado para o log em arquivo (`#define DbgPrint DiagLog`).

**Como o log faz agora:** o `DiagLog` guarda no anel só o ponteiro do formato e as palavras cruas
dos argumentos. Quem formata é a `FlushThread`, num contexto normal. Por isso, **todo argumento
`%s`/`%S` precisa apontar para dado estático**: literal ou variável global, nunca buffer local.

Bisseção que isolou a causa (etapa 2, pendrive plugado com o console ligado):

| Ganchos ligados (`hiddriver_etapa.txt`) | Resultado |
|---|---|
| nenhum (etapa `1`) | ok |
| só os do xam (`2am`) | ok |
| só `HidAddDevice`/`HidRemoveDevice` (`2mgsci`); o pendrive não é HID e não passa por eles | ok |
| todos (`2`), com os registros de USB (`m`) logando pelo `_vsnprintf` | **trava** |

O primeiro build da etapa 2, que não tinha os registros `m`, travava com o EasySMX, que é HID e
passa pelo `HidAddDevice`. Esse gancho também logava pelo `_vsnprintf`.

**Validado em 30/09/2026:** com a formatação adiada, a etapa `2` completa não trava nem com o
pendrive nem com o EasySMX plugados com o console ligado, e o log mostra o caminho de cada
dispositivo (`port/logs/teste_correcao.txt`):

| Dispositivo | Escolha de driver | Resultado |
|---|---|---|
| pendrive `058F:6387` | classe 08, mass storage | aceito |
| EasySMX em XInput `045E:028E` | classe FF/5D, XInput | rejeitado `C0051012` (autenticação; é o que o UsbdSecPatch remove) |
| EasySMX em DInput `2345:E037`, interfaces 0 e 1 | classe 03, `HidAddDevice` | passa pelo nosso gancho; fora da tabela, vai ao original e é rejeitado `C0000001` |

**Memória dos controles (`hiddriver/usb_slots.h`).** Até a v0.7 o próprio `HidAddDevice` quebrava esta regra: `new` e `malloc` ao conectar, `free` ao
desconectar. O receptor do 8BitDo sai e volta do barramento quando o controle liga, desliga ou dorme, então isso rodava também sem ninguém mexer. Agora
são 32 lugares fixos de 256 bytes (8 KB, que couberam na sobra da imagem carregada), e o que descansou mais tempo é o primeiro a ser usado. Sai junto um
segundo defeito: o `HidRemoveDevice` não limpava o `deviceHandle` guardado, e o kernel reaproveita esse endereço. A saída de outro aparelho HID que o
recebesse (um teclado) era tomada pela do controle, o driver dele não era chamado e a memória era devolvida duas vezes.

- Pacote de entrada maior que 64 bytes (só em USB de alta velocidade) não é mais aceito: o aparelho segue para o driver original.
- Os canais USB continuam abertos no kernel a cada saída; isso não mudou.
- `tools/testar_slots.sh` testa os lugares no PC, e falha com `SABOTA=primeiro` e `SABOTA=ocupado`.
- No console (teste da v0.8, `port/logs/teste_v08.txt`) o código carregou e nada travou, mas todos os controles estavam em XInput, que o driver do próprio kernel atende: nenhum passou pelos lugares fixos, e as cinco saídas HID eram de aparelhos que não são nossos. **Falta conectar e desconectar um controle em DInput** (EasySMX, 8BitDo em DInput). Que a versão antiga causasse as travas da FreeStyle parada é hipótese.

### 2. Não esperar dentro de gancho do USB

Uma espera limitada (100 ms, `GetTickCount` + `YieldProcessor`) dentro dos ganchos, para dar tempo
de o log ir ao disco, **gira segurando o spinlock do nó**. Se o gancho rodar no núcleo 4, o mesmo da
thread de gravação, ela nem roda. Isso muda o tempo exatamente onde o bug está e foi descartado
(revisão do crítico, `800D80BC`/`800D8168`/`800D7D1C` pegam o lock em `bl 0x800DA170`).

### 3. Arquivo a partir do plugin: links em `\System??\`

Código no processo de sistema resolve apelidos de drive em `\System??\`. O `\??\` é o namespace dos
títulos (apps), e um link criado ali é invisível para o `fopen` da thread do plugin. Esse erro
deixou dois builds sem log nenhum.

O `MountDiagDrives` cria `\System??\hidlogh:` para `\Device\Harddisk0\Partition1`. Se ele falhar,
usa o `hdd:` que o próprio DashLaunch já cria. Não conte com os apelidos da FreeStyle (`Hdd1:` é
nome dela, não do sistema).

### 4. Log só no HD, e aberto e fechado a cada linha

- **Só no HD:** o pendrive some durante o reinício do USB (etapa 3).
- **Abrir, gravar e fechar em cada linha:** um travamento não leva junto o que já foi gravado.
- **Batimento a cada 5 s** (`alive ... hits ...`). Ressalva: um contador incrementado
  imediatamente antes de um travamento **não aparece**, porque o batimento seguinte nunca sai.
  Zero no último batimento não prova que o gancho não rodou.

### 5. Notificação a partir do plugin

- O `XNotifyQueueUI` chamado do processo de sistema é descartado em silêncio, a não ser que o
  desvio do `xam` no ordinal 1183 + 48 vire incondicional (`0x409A` → `0x4800`). Esse é o commit
  `3049f04` do upstream, e o JRPC2 faz o mesmo. No 17150 a instrução é a mesma (`816A2480`).
- A chamada **retorna normalmente**: o log mostra "XNotifyQueueUI returned". Mesmo assim, ela roda
  na sua própria thread (`NotifyThread`), separada da de gravação.

### 6. Carregar DLL de sistema só de thread de sistema

`XexLoadImage` de um plugin de sistema chamado da thread principal de um título dá `0xC0000022`
(acesso negado). Os carregadores de plugin fazem isso de dentro de uma thread criada com
`EX_CREATE_FLAG_SYSTEM`.

### 7. Código escrito em tempo de execução

O `Detours` do iMoD1998 escrevia o salto com `memcpy`, sem sincronizar cache. Agora
`FlushCodeRange` (`Detours.cpp`) faz `dcbst; sync; icbi; isync` por linha de 128 bytes, a mesma
sequência que o kernel usa, provavelmente no `KeSweepIcacheRange` (ordinal 171). É boa prática e
não era a causa do travamento: as releituras depois do patch mostram o salto gravado
(`3C0081F1`).

### 8. Nada de disco numa thread nova durante o boot

A primeira versão do mapeador criava a sua thread no `DllMain` e, logo de cara, criava o apelido
`\System??\hidmap:` e procurava o `hiddriver.json`. Em três boots seguidos, a FreeStyle travou
logo depois da primeira notificação. O plugin continuava vivo (o batimento seguia), mas a
interface parava de ler os controles e depois girava em falso (`port/logs/teste_mapeador_trava*.txt`):

- com a thread desligada, não travou;
- com a thread fazendo as mesmas duas coisas depois de a FreeStyle subir, não travou.

Não se sabe qual das duas causa o problema: o apelido aparecendo enquanto a FreeStyle procura os
discos, ou o acesso ao arquivo naquele momento. A regra ficou: a thread do mapeador espera
30 s antes de tocar no disco (`MAPPER_BOOT_DELAY_MS`). O `\Device\Harddisk0\Partition1\` não é
aceito como caminho pelo XAPI, e o `hdd:` do DashLaunch não existe para o plugin, então o
apelido próprio continua necessário.

Para testar sem abrir a bandeja a cada travamento, o build de diagnóstico tem uma trava de boot:
cria `hiddriver_guarda.txt` ao iniciar e só apaga depois de a FreeStyle ler os controles num ritmo
normal por 60 s. Se o arquivo sobrar, o boot seguinte não inicia o plugin (e apaga o arquivo).

## Testes no console

- **Dispositivo plugado no boot é enumerado antes dos ganchos.** Para trazer o log sem travar,
  ligue o console com o pendrive já plugado.
- **FTP da FreeStyle:** ver [`ftp-no-xbox.md`](ftp-no-xbox.md).
- **Formato do `.xex`:** `<dvdxgd2/>` no `xex.xml` liga o bit `0x8` das image flags ("só disco
  XGD2") e o console recusa o arquivo. O `tools/build.sh` barra isso.
